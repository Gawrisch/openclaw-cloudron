#!/bin/bash
set -eu

# ── Load .env file from persistent storage ────────────────────
if [ -f /app/data/.env ]; then
    echo "==> Loading environment from /app/data/.env"
    set -a
    source /app/data/.env
    set +a
fi

# ── First-run initialization ──────────────────────────────────
if [ ! -f /app/data/.initialized ]; then
    echo "==> First run: initializing /app/data"
    cp -a /tmp/data/* /app/data/ 2>/dev/null || true

    GENERATED_PASSWORD=$(openssl rand -hex 32)
    echo "$GENERATED_PASSWORD" > /app/data/secrets/OPENCLAW_GATEWAY_PASSWORD
    chmod 600 /app/data/secrets/OPENCLAW_GATEWAY_PASSWORD

    GENERATED_TOKEN=$(openssl rand -hex 32)
    echo "$GENERATED_TOKEN" > /app/data/secrets/OPENCLAW_GATEWAY_TOKEN
    chmod 600 /app/data/secrets/OPENCLAW_GATEWAY_TOKEN

    cp /app/code/.env.example /app/data/.env 2>/dev/null || true

    touch /app/data/.initialized
    echo "==> Gateway password generated and saved to /app/data/secrets/OPENCLAW_GATEWAY_PASSWORD"
    echo "==> Environment file ready at /app/data/.env — edit to add your API keys"
fi

# ── Migrate secrets from old /app/data/env/ to /app/data/secrets/ ──
if [ -f /app/data/env/OPENCLAW_GATEWAY_PASSWORD ] && [ ! -f /app/data/secrets/OPENCLAW_GATEWAY_PASSWORD ]; then
    mkdir -p /app/data/secrets
    mv /app/data/env/OPENCLAW_GATEWAY_PASSWORD /app/data/secrets/OPENCLAW_GATEWAY_PASSWORD 2>/dev/null || true
    mv /app/data/env/OPENCLAW_GATEWAY_TOKEN /app/data/secrets/OPENCLAW_GATEWAY_TOKEN 2>/dev/null || true
    rmdir /app/data/env 2>/dev/null || true
    echo "==> Migrated secrets from /app/data/env/ to /app/data/secrets/"
fi

# ── Install additional ClawHub skills from env ────────────────
if [ -n "${OPENCLAW_CLAWHUB_SKILLS:-}" ]; then
    echo "==> Installing additional ClawHub skills: $OPENCLAW_CLAWHUB_SKILLS"
    mkdir -p /app/data/skills
    IFS=',' read -ra SKILLS <<< "$OPENCLAW_CLAWHUB_SKILLS"
    for skill in "${SKILLS[@]}"; do
        skill=$(echo "$skill" | xargs)
        owner=$(echo "$skill" | cut -d/ -f1)
        name=$(echo "$skill" | cut -d/ -f2)
        if [ -d "/app/data/skills/$name" ]; then
            echo "    Skill $name already installed, skipping"
        else
            echo "    Downloading $skill..."
            curl -fsSL "https://github.com/$owner/$name/archive/refs/heads/main.tar.gz" -o "/tmp/$name.tar.gz" && \
            mkdir -p "/app/data/skills/$name" && \
            tar xzf "/tmp/$name.tar.gz" --strip-components=1 -C "/app/data/skills/$name" && \
            rm -f "/tmp/$name.tar.gz" && \
            echo "    Installed $skill" || \
            echo "    Failed to download $skill (non-fatal)"
        fi
    done
fi

# ── Auto-provision Anthropic auth from CLAUDE_SETUP_TOKEN ─────
if [ -n "${CLAUDE_SETUP_TOKEN:-}" ]; then
    AUTH_DIR="/app/data/agents/main/agent"
    AUTH_FILE="$AUTH_DIR/auth-profiles.json"
    if [ ! -f "$AUTH_FILE" ]; then
        echo "==> Auto-provisioning Anthropic auth from CLAUDE_SETUP_TOKEN"
        mkdir -p "$AUTH_DIR"
        python3 -c "
import json,os
t=os.environ['CLAUDE_SETUP_TOKEN']
d={'profiles':{'default':{'provider':'anthropic','type':'token','token':t}},'default':'default'}
with open('$AUTH_FILE','w') as f:
    json.dump(d,f,indent=2)
print('    Auth profile created, token length:',len(t))
"
    fi
fi

# ── Auto-provision Anthropic auth from ANTHROPIC_API_KEY ──────
if [ -n "${ANTHROPIC_API_KEY:-}" ] && [ -z "${CLAUDE_SETUP_TOKEN:-}" ]; then
    AUTH_DIR="/app/data/agents/main/agent"
    AUTH_FILE="$AUTH_DIR/auth-profiles.json"
    if [ ! -f "$AUTH_FILE" ]; then
        echo "==> Auto-provisioning Anthropic auth from ANTHROPIC_API_KEY"
        mkdir -p "$AUTH_DIR"
        python3 -c "
import json,os
t=os.environ['ANTHROPIC_API_KEY']
d={'profiles':{'default':{'provider':'anthropic','type':'api_key','key':t}},'default':'default'}
with open('$AUTH_FILE','w') as f:
    json.dump(d,f,indent=2)
print('    Auth profile created, key length:',len(t))
"
    fi
fi

# ── Auto-setup Bitwarden CLI ──────────────────────────────────
if [ -n "${BW_CLIENTID:-}" ] && [ -n "${BW_CLIENTSECRET:-}" ] && [ -n "${BW_PASSWORD:-}" ]; then
    echo "==> Setting up Bitwarden CLI"
    if [ -n "${BW_URL:-}" ]; then
        bw config server "$BW_URL" --nointeraction 2>/dev/null || true
    fi
    BW_STATUS=$(bw status --raw 2>/dev/null | python3 -c "import sys,json;print(json.load(sys.stdin).get('status','unauthenticated'))" 2>/dev/null || echo "unauthenticated")
    if [ "$BW_STATUS" = "unauthenticated" ]; then
        echo "    Logging in with API key..."
        bw login --apikey --nointeraction 2>/dev/null || true
    fi
    echo "    Unlocking vault..."
    BW_SESSION_KEY=$(bw unlock --passwordenv BW_PASSWORD --raw 2>/dev/null || echo "")
    if [ -n "$BW_SESSION_KEY" ]; then
        export BW_SESSION="$BW_SESSION_KEY"
        echo "    Vault unlocked successfully"
    else
        echo "    Failed to unlock vault (check BW_PASSWORD)"
    fi
fi

# ── Tailscale ─────────────────────────────────────────────────
TS_KEY="${TS_AUTHKEY:-}"
if [ -n "$TS_KEY" ] || [ -f /app/data/tailscale/tailscaled.state ]; then
    echo "==> Starting Tailscale daemon"
    mkdir -p /app/data/tailscale
    tailscaled --state=/app/data/tailscale/tailscaled.state --socket=/tmp/tailscale.sock --tun=userspace-networking &
    sleep 2
    TS_STATUS=$(tailscale --socket=/tmp/tailscale.sock status --json 2>/dev/null | python3 -c "import sys,json;print(json.load(sys.stdin).get('BackendState',''))" 2>/dev/null || echo "")
    if [ "$TS_STATUS" = "Running" ]; then
        echo "    Tailscale already connected"
    elif [ -n "$TS_KEY" ]; then
        TS_ARGS="--authkey=$TS_KEY --socket=/tmp/tailscale.sock"
        if [ -n "${TS_HOSTNAME:-}" ]; then
            TS_ARGS="$TS_ARGS --hostname=$TS_HOSTNAME"
        fi
        tailscale up $TS_ARGS 2>&1 && echo "    Tailscale connected" || echo "    Tailscale failed to connect"
    else
        tailscale up --socket=/tmp/tailscale.sock 2>&1 && echo "    Tailscale reconnected" || echo "    Tailscale failed (auth key may be needed)"
    fi
fi

# ── Ollama auth proxy ─────────────────────────────────────────
if [ -n "${OLLAMA_API_KEY:-}" ] && [ -n "${OLLAMA_BASE_URL:-}" ]; then
    echo "==> Starting Ollama auth proxy (localhost:11434 -> $OLLAMA_BASE_URL)"
    cat > /tmp/ollama-proxy.js << PROXYEOF
const http = require("http");
const https = require("https");
const url = require("url");
const TARGET = process.env.OLLAMA_BASE_URL;
const KEY = process.env.OLLAMA_API_KEY;
http.createServer((req, res) => {
  const target = new URL(req.url, TARGET);
  const mod = target.protocol === "https:" ? https : http;
  const opts = { hostname: target.hostname, port: target.port, path: target.pathname + target.search, method: req.method, headers: { ...req.headers, host: target.hostname, authorization: "Bearer " + KEY } };
  const proxy = mod.request(opts, (pRes) => { res.writeHead(pRes.statusCode, pRes.headers); pRes.pipe(res); });
  proxy.on("error", (e) => { res.writeHead(502); res.end("Proxy error: " + e.message); });
  req.pipe(proxy);
}).listen(11434, "127.0.0.1", () => console.log("    Ollama proxy listening on 127.0.0.1:11434"));
PROXYEOF
    node /tmp/ollama-proxy.js &
    export OLLAMA_BASE_URL="http://127.0.0.1:11434"
fi

# ── Permissions ───────────────────────────────────────────────
chown -R cloudron:cloudron /app/data

# ── Load secrets ──────────────────────────────────────────────
export OPENCLAW_GATEWAY_PASSWORD=$(cat /app/data/secrets/OPENCLAW_GATEWAY_PASSWORD)
export OPENCLAW_GATEWAY_TOKEN=$(cat /app/data/secrets/OPENCLAW_GATEWAY_TOKEN)

# ── Environment configuration ─────────────────────────────────
export OPENCLAW_STATE_DIR=/app/data
export OPENCLAW_CONFIG_PATH=/app/data/config/openclaw.json
export HOME=/app/data
export NODE_ENV=production
export PLAYWRIGHT_BROWSERS_PATH=/app/code/.playwright

# Ensure config file exists
mkdir -p /app/data/config
if [ ! -f "$OPENCLAW_CONFIG_PATH" ]; then
    cat > "$OPENCLAW_CONFIG_PATH" << 'CONFIGEOF'
{
  "gateway": {
    "mode": "local",
    "trustedProxies": ["172.18.0.0/16"],
    "controlUi": {
      "dangerouslyAllowHostHeaderOriginFallback": true,
      "dangerouslyDisableDeviceAuth": true
    }
  }
}
CONFIGEOF
    chown cloudron:cloudron "$OPENCLAW_CONFIG_PATH"
fi

# ── Collect env vars to pass through ──────────────────────────
ENV_EXPORTS=""
add_env() {
    local var="$1"
    local val="${!var:-}"
    if [ -n "$val" ]; then
        ENV_EXPORTS="${ENV_EXPORTS}export ${var}='${val}' && "
    fi
}

# Core OpenClaw
add_env OPENCLAW_GATEWAY_PASSWORD
add_env OPENCLAW_GATEWAY_TOKEN
add_env OPENCLAW_CLAWHUB_SKILLS

# AI Provider API keys
add_env OPENAI_API_KEY
add_env ANTHROPIC_API_KEY
add_env CLAUDE_SETUP_TOKEN
add_env GEMINI_API_KEY
add_env GOOGLE_API_KEY
add_env OPENROUTER_API_KEY
add_env GOOGLE_MAPS_API_KEY
add_env GOOGLE_PLACES_API_KEY
add_env GOOGLE_ROUTES_API_KEY
add_env ZAI_API_KEY
add_env GROQ_API_KEY
add_env MISTRAL_API_KEY
add_env CEREBRAS_API_KEY
add_env VENICE_API_KEY
add_env MOONSHOT_API_KEY
add_env KIMI_API_KEY
add_env MINIMAX_API_KEY
add_env AI_GATEWAY_API_KEY
add_env OPENCODE_API_KEY
add_env SYNTHETIC_API_KEY
add_env XIAOMI_API_KEY
add_env COPILOT_GITHUB_TOKEN

# OpenClaw model config
add_env OPENCLAW_PRIMARY_MODEL

# Ollama
add_env OLLAMA_BASE_URL
add_env OLLAMA_API_KEY

# Tailscale
add_env TS_AUTHKEY
add_env TS_HOSTNAME

# Browser automation
add_env BROWSER_CDP_URL
add_env BROWSER_DEFAULT_PROFILE
add_env BROWSER_EVALUATE_ENABLED
add_env BROWSER_SNAPSHOT_MODE
add_env BROWSER_REMOTE_TIMEOUT_MS
add_env BROWSER_REMOTE_HANDSHAKE_TIMEOUT_MS

# Hooks
add_env HOOKS_ENABLED
add_env HOOKS_PATH

# Search & tools
add_env BRAVE_API_KEY
add_env PERPLEXITY_API_KEY
add_env FIRECRAWL_API_KEY
add_env SEARXNG_URL

# Voice/media
add_env ELEVENLABS_API_KEY
add_env DEEPGRAM_API_KEY

# Messaging channels
add_env TELEGRAM_BOT_TOKEN
add_env DISCORD_BOT_TOKEN
add_env DISCORD_CLIENT_ID
add_env SLACK_BOT_TOKEN
add_env SLACK_APP_TOKEN
add_env SLACK_SIGNING_SECRET
add_env WHATSAPP_ENABLED
add_env MATTERMOST_BOT_TOKEN
add_env MATTERMOST_URL
add_env ZALO_BOT_TOKEN
add_env OPENCLAW_TWITCH_ACCESS_TOKEN
add_env LINE_CHANNEL_SECRET
add_env LINE_CHANNEL_ACCESS_TOKEN
add_env TEAMS_APP_ID
add_env TEAMS_APP_PASSWORD

# Bitwarden
add_env BW_SESSION
add_env BW_CLIENTID
add_env BW_CLIENTSECRET
add_env BW_URL
add_env BW_PASSWORD

# Nextcloud instances
add_env NEXTCLOUD_URL
add_env NEXTCLOUD_USERNAME
add_env NEXTCLOUD_PASSWORD
for i in $(seq 1 5); do
    add_env "NEXTCLOUD_${i}_URL"
    add_env "NEXTCLOUD_${i}_USERNAME"
    add_env "NEXTCLOUD_${i}_PASSWORD"
    add_env "NEXTCLOUD_${i}_NAME"
done

# CalDAV/CardDAV
add_env CALDAV_URL
add_env CALDAV_USERNAME
add_env CALDAV_PASSWORD
add_env CARDDAV_URL
add_env CARDDAV_USERNAME
add_env CARDDAV_PASSWORD
for i in $(seq 1 5); do
    add_env "CALDAV_${i}_URL"
    add_env "CALDAV_${i}_USERNAME"
    add_env "CALDAV_${i}_PASSWORD"
    add_env "CARDDAV_${i}_URL"
    add_env "CARDDAV_${i}_USERNAME"
    add_env "CARDDAV_${i}_PASSWORD"
done

# Email (IMAP/SMTP)
add_env IMAP_HOST
add_env IMAP_PORT
add_env IMAP_USERNAME
add_env IMAP_PASSWORD
add_env IMAP_TLS
add_env SMTP_HOST
add_env SMTP_PORT
add_env SMTP_USERNAME
add_env SMTP_PASSWORD
add_env SMTP_TLS
add_env SMTP_FROM
for i in $(seq 1 5); do
    add_env "IMAP_${i}_HOST"
    add_env "IMAP_${i}_PORT"
    add_env "IMAP_${i}_USERNAME"
    add_env "IMAP_${i}_PASSWORD"
    add_env "IMAP_${i}_TLS"
    add_env "IMAP_${i}_NAME"
    add_env "SMTP_${i}_HOST"
    add_env "SMTP_${i}_PORT"
    add_env "SMTP_${i}_USERNAME"
    add_env "SMTP_${i}_PASSWORD"
    add_env "SMTP_${i}_TLS"
    add_env "SMTP_${i}_FROM"
done

# Obsidian
add_env OBSIDIAN_VAULT_PATH

# HashiCorp Vault
add_env VAULT_ADDR
add_env VAULT_TOKEN
add_env VAULT_NAMESPACE

# CI/CD
add_env GITHUB_TOKEN
add_env GITLAB_TOKEN
add_env GITLAB_URL

# Flight/package tracking
add_env FLIGHTAWARE_API_KEY
add_env AVIATIONSTACK_API_KEY
add_env SHIP24_API_KEY
add_env TRACKING_API_KEY
add_env AFTERSHIP_API_KEY

# ── Start OpenClaw gateway on port 8000 ───────────────────────
echo "==> Starting OpenClaw gateway on port 8000"
exec /usr/bin/su - cloudron -s /bin/bash -c "\
    export OPENCLAW_STATE_DIR=/app/data && \
    export OPENCLAW_CONFIG_PATH=/app/data/config/openclaw.json && \
    export HOME=/app/data && \
    export NODE_ENV=production && \
    export PLAYWRIGHT_BROWSERS_PATH=/app/code/.playwright && \
    ${ENV_EXPORTS} \
    cd /app/code && \
    node openclaw.mjs gateway --bind lan --port 8000 --allow-unconfigured"
