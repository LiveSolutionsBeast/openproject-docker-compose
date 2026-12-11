# The base image is a build argument so the upstream OpenProject version can be
# pinned (or floated with ${TAG}) instead of being hardcoded here.
ARG BASE_IMAGE=openproject/openproject:17-slim
FROM ${BASE_IMAGE}

# --- Phase 1: Install system deps needed at build time ---
USER root
RUN apt-get update \
    && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*

# --- Phase 1b: Fail loudly if a required customisation is missing ---
# A partial clone or an accidental `git clean` would otherwise produce a
# container without SSO, premium unlock or user provisioning. The build
# context is bind-mounted read-only for the check only.
RUN --mount=type=bind,target=/ctx \
    set -e; \
    for f in \
        custom-plugin/openproject-livesolutions/openproject-livesolutions.gemspec \
        custom-plugin/openproject-request-portal/openproject-request-portal.gemspec \
        openproject-config/initializers/cloudflare_access_auth.rb \
        openproject-config/initializers/community_unlock.rb \
        openproject-config/initializers/ls_user_provisioning.rb \
        proxy/Caddyfile \
        smtp-relay/relay.py; do \
        if [ ! -f "/ctx/$f" ]; then echo "MISSING CUSTOMISATION: $f" >&2; exit 1; fi; \
    done

# --- Phase 2: Copy custom plugins into the plugins directory ---
COPY --chown=app:app custom-plugin/openproject-livesolutions  /app/plugins/openproject-livesolutions
COPY --chown=app:app custom-plugin/openproject-request-portal /app/plugins/openproject-request-portal

# --- Phase 3: Register plugins via Gemfile.plugins ---
RUN printf "gem 'openproject-livesolutions', path: 'plugins/openproject-livesolutions'\ngem 'openproject-request-portal', path: 'plugins/openproject-request-portal'\n" \
    > /app/Gemfile.plugins \
    && chown app:app /app/Gemfile.plugins

# --- Phase 4: Bundle install (unlock deployment mode so new gems resolve) ---
USER root
RUN cd /app \
    && sed -i 's/^BUNDLE_DEPLOYMENT:/#BUNDLE_DEPLOYMENT:/' .bundle/config \
    && chown app:app .bundle/config \
    && su app -c "bundle install" \
    && sed -i 's/^#BUNDLE_DEPLOYMENT:/BUNDLE_DEPLOYMENT:/' .bundle/config \
    && chown app:app .bundle/config

# --- Phase 5: Cleanup git (not needed at runtime) ---
USER root
RUN apt-get purge -y --auto-remove git \
    && rm -rf /var/lib/apt/lists/*

# --- Phase 6: Ensure correct ownership of all app files ---
RUN chown -R app:app /app

USER app
