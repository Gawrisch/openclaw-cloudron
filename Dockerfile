# ============================================================
# OpenClaw Cloudron Package — Dockerfile
# Based on reverse-engineered build from andreasdueren/openclaw-cloudron
# ============================================================

FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]

# ── System packages ───────────────────────────────────────────
RUN apt-get update && apt-get -y install \
    curl wget git build-essential python3 python3-pip \
    ca-certificates gnupg lsb-release sudo \
    libatk1.0-0 libatk-bridge2.0-0 libcups2 libdrm2 \
    libxkbcommon0 libxcomposite1 libxdamage1 libxrandr2 \
    libgbm1 libpango-1.0-0 libcairo2 libasound2t64 \
    libnspr4 libnss3 libx11-xcb1 libxss1 fonts-liberation \
    xdg-utils openssl jq \
    && rm -rf /var/lib/apt/lists/*

# ── Node.js 22 ────────────────────────────────────────────────
ARG NODE_VERSION=22.14.0
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y nodejs \
    && rm -rf /var/lib/apt/lists/*

# ── pnpm ──────────────────────────────────────────────────────
RUN npm install -g corepack@0.34.6 && corepack enable && corepack prepare pnpm@latest --activate

# ── yt-dlp ────────────────────────────────────────────────────
RUN curl -L https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp \
    && chmod a+rx /usr/local/bin/yt-dlp

# ── Tailscale ─────────────────────────────────────────────────
RUN curl -fsSL https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg | tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null \
    && curl -fsSL https://pkgs.tailscale.com/stable/ubuntu/noble.tailscale-keyring.list | tee /etc/apt/sources.list.d/tailscale.list \
    && apt-get update && apt-get install -y tailscale \
    && rm -rf /var/lib/apt/lists/*

# ── uv (Python package manager) ──────────────────────────────
RUN curl -LsSf https://astral.sh/uv/install.sh | sh

# ── Bitwarden CLI ─────────────────────────────────────────────
RUN npm install -g @bitwarden/cli

# ── Cloudron addons ───────────────────────────────────────────
RUN mkdir -p /usr/local/cloudron_addons

# ── Build OpenClaw ────────────────────────────────────────────
ARG OPENCLAW_VERSION=v2026.4.12
WORKDIR /tmp/build

RUN git clone https://github.com/openclaw/openclaw.git . \
    && git checkout ${OPENCLAW_VERSION}

RUN NODE_OPTIONS=--max-old-space-size=4096 pnpm install --frozen-lockfile || pnpm install

RUN pnpm canvas:a2ui:bundle || echo "canvas:a2ui:bundle skipped (non-fatal)"

ENV OPENCLAW_PREFER_PNP=false
RUN pnpm build:docker

RUN pnpm ui:build

RUN CI=true pnpm prune --prod && \
    rm -rf /tmp/build/.git

# ── Copy build to /app/code ───────────────────────────────────
RUN mkdir -p /app/code && \
    cp -a /tmp/build/* /tmp/build/.* /app/code/ 2>/dev/null || true

# ── Node symlink ──────────────────────────────────────────────
RUN ln -sf /usr/bin/node /usr/local/bin/node

# ── Playwright browsers ──────────────────────────────────────
RUN mkdir -p /app/code/.playwright && \
    PLAYWRIGHT_BROWSERS_PATH=/app/code/.playwright npx playwright install chromium --with-deps

# ── Skills directory ──────────────────────────────────────────
RUN mkdir -p /app/code/skills/.clawhub

# ── Bashrc ────────────────────────────────────────────────────
RUN echo 'export HOME=/app/data' >> /etc/bash.bashrc

# ── Copy start script and config ──────────────────────────────
COPY start.sh /app/code/start.sh
RUN chmod +x /app/code/start.sh

COPY CloudronManifest.json /app/code/CloudronManifest.json
COPY .env.example /app/code/.env.example
COPY logo.png /app/code/logo.png

# ── Init data template ────────────────────────────────────────
RUN mkdir -p /tmp/data/secrets /tmp/data/config

# ── Cleanup ───────────────────────────────────────────────────
RUN rm -rf /tmp/build

CMD ["/app/code/start.sh"]
