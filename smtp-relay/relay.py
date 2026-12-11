#!/usr/bin/env python3
"""
SMTP-to-Microsoft-Graph relay for OpenProject.

Accepts standard SMTP (AUTH LOGIN with any credentials), parses the message,
acquires a Microsoft Graph app-only token, and forwards via
POST /users/{sender}/sendMail.

Env:
  RELAY_LISTEN_HOST       default 0.0.0.0
  RELAY_LISTEN_PORT       default 587
  GRAPH_TENANT_ID
  GRAPH_CLIENT_ID
  GRAPH_CLIENT_SECRET
  DEFAULT_SENDER_UPN      fallback From address if SMTP envelope MAIL FROM is empty/missing
  ALLOWED_SENDERS         comma-separated UPNs we are permitted to send as (default = DEFAULT_SENDER_UPN)
"""

import asyncio
import email.message
import email.policy
import json
import os
import ssl
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from email.utils import parseaddr

from aiosmtpd.controller import Controller
from aiosmtpd.smtp import Envelope, Session, SMTP

TOKEN_URL = "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token"
SEND_URL = "https://graph.microsoft.com/v1.0/users/{upn}/sendMail"

DEFAULT_SENDER_UPN = os.environ.get("DEFAULT_SENDER_UPN", "general@livesolutionsnow.com")
ALLOWED_SENDERS = set(
    s.strip().lower()
    for s in os.environ.get("ALLOWED_SENDERS", DEFAULT_SENDER_UPN).split(",")
    if s.strip()
)
GRAPH_TENANT_ID = os.environ["GRAPH_TENANT_ID"]
GRAPH_CLIENT_ID = os.environ["GRAPH_CLIENT_ID"]
GRAPH_CLIENT_SECRET = os.environ["GRAPH_CLIENT_SECRET"]


class GraphTokenCache:
    def __init__(self):
        self.token: str | None = None
        self.expires_at: datetime | None = None
        self.lock = asyncio.Lock()

    async def get_token(self) -> str:
        now = datetime.now(timezone.utc)
        if self.token and self.expires_at and now < self.expires_at - timedelta(minutes=5):
            return self.token

        async with self.lock:
            # double-check after acquiring lock
            now = datetime.now(timezone.utc)
            if self.token and self.expires_at and now < self.expires_at - timedelta(minutes=5):
                return self.token

            data = urllib.parse.urlencode({
                "client_id": GRAPH_CLIENT_ID,
                "client_secret": GRAPH_CLIENT_SECRET,
                "scope": "https://graph.microsoft.com/.default",
                "grant_type": "client_credentials",
            }).encode()
            req = urllib.request.Request(
                TOKEN_URL.format(tenant=GRAPH_TENANT_ID),
                data=data,
                headers={"Content-Type": "application/x-www-form-urlencoded"},
                method="POST",
            )
            ctx = ssl.create_default_context()
            try:
                with urllib.request.urlopen(req, context=ctx, timeout=20) as resp:
                    body = json.loads(resp.read().decode())
            except urllib.error.HTTPError as e:
                err = e.read().decode()[:500]
                raise RuntimeError(f"Graph token request failed: {e.code} {err}")

            self.token = body["access_token"]
            self.expires_at = now + timedelta(seconds=body.get("expires_in", 3599))
            return self.token


token_cache = GraphTokenCache()


def extract_body(msg: email.message.EmailMessage) -> tuple[str | None, str | None]:
    text_body: str | None = None
    html_body: str | None = None

    if msg.is_multipart():
        for part in msg.walk():
            ctype = part.get_content_type()
            if ctype == "text/plain" and not part.get_content_disposition():
                text_body = part.get_content()
            elif ctype == "text/html" and not part.get_content_disposition():
                html_body = part.get_content()
    else:
        ctype = msg.get_content_type()
        body = msg.get_content()
        if ctype == "text/html":
            html_body = body
        else:
            text_body = body

    return text_body, html_body


def build_graph_payload(msg: email.message.EmailMessage) -> dict:
    to_addrs = [parseaddr(addr)[1] for addr in msg.get_all("To", [])]
    cc_addrs = [parseaddr(addr)[1] for addr in msg.get_all("Cc", [])]
    bcc_addrs = [parseaddr(addr)[1] for addr in msg.get_all("Bcc", [])]

    text_body, html_body = extract_body(msg)
    body = {}
    if html_body:
        body["contentType"] = "HTML"
        body["content"] = html_body
    elif text_body:
        body["contentType"] = "text"
        body["content"] = text_body
    else:
        body["contentType"] = "text"
        body["content"] = ""

    payload = {
        "message": {
            "subject": msg.get("Subject", "") or "(no subject)",
            "body": body,
            "toRecipients": [{"emailAddress": {"address": addr}} for addr in to_addrs if addr],
        },
        "saveToSentItems": "true",
    }
    if cc_addrs:
        payload["message"]["ccRecipients"] = [{"emailAddress": {"address": addr}} for addr in cc_addrs if addr]
    if bcc_addrs:
        payload["message"]["bccRecipients"] = [{"emailAddress": {"address": addr}} for addr in bcc_addrs if addr]

    return payload


class GraphRelayHandler:
    async def handle_DATA(self, server: SMTP, session: Session, envelope: Envelope) -> str:
        raw = envelope.content
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", errors="replace")

        try:
            msg = email.message_from_string(raw, policy=email.policy.default)  # type: ignore[arg-type]
        except Exception as e:
            return f"500 Failed to parse message: {e}"

        # Determine sender: envelope MAIL FROM first, then From header, then default
        from_addr = ""
        if envelope.mail_from:
            from_addr = parseaddr(envelope.mail_from)[1].lower()
        if not from_addr:
            from_header = msg.get("From", "")
            from_addr = parseaddr(from_header)[1].lower()
        if not from_addr:
            from_addr = DEFAULT_SENDER_UPN

        if from_addr not in ALLOWED_SENDERS:
            return f"550 Sending as {from_addr} is not permitted"

        payload = build_graph_payload(msg)
        if not payload["message"]["toRecipients"]:
            return "554 No valid recipients"

        token = await token_cache.get_token()
        url = SEND_URL.format(upn=from_addr)
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode(),
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
            },
            method="POST",
        )
        ctx = ssl.create_default_context()
        try:
            with urllib.request.urlopen(req, context=ctx, timeout=30) as resp:
                _ = resp.read()
        except urllib.error.HTTPError as e:
            err_body = e.read().decode()[:800]
            return f"554 Graph send failed ({e.code}): {err_body}"
        except Exception as e:
            return f"451 Graph send error: {e}"

        return "250 OK message accepted for delivery"

    async def handle_MAIL(self, server: SMTP, session: Session, envelope: Envelope, address: str, mail_options: list) -> str:
        envelope.mail_from = address
        return "250 OK"

    async def handle_RCPT(self, server: SMTP, session: Session, envelope: Envelope, address: str, rcpt_options: list) -> str:
        envelope.rcpt_tos.append(address)
        return "250 OK"


async def amain():
    host = os.environ.get("RELAY_LISTEN_HOST", "0.0.0.0")
    port = int(os.environ.get("RELAY_LISTEN_PORT", "587"))

    handler = GraphRelayHandler()
    controller = Controller(
        handler,
        hostname=host,
        port=port,
        ident="ls-smtp-relay",
    )
    controller.start()
    print(f"[{datetime.now(timezone.utc).isoformat()}] SMTP-to-Graph relay listening on {host}:{port}", flush=True)

    try:
        while True:
            await asyncio.sleep(3600)
    finally:
        controller.stop()


if __name__ == "__main__":
    try:
        asyncio.run(amain())
    except KeyboardInterrupt:
        sys.exit(0)
