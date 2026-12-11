FROM python:3.12-slim

WORKDIR /app

RUN apt-get update -qq \
    && apt-get install -y --no-install-recommends gcc \
    && pip install --no-cache-dir aiosmtpd \
    && apt-get purge -y --auto-remove gcc \
    && rm -rf /var/lib/apt/lists/*

COPY relay.py /app/relay.py

EXPOSE 587

USER nobody

CMD ["python3", "-u", "/app/relay.py"]
