#!/bin/sh
# One-command interactive installer for OpenWrt AI Live Agent
set -e

echo "=========================================="
echo "  OpenWrt AI Live Agent Installer"
echo "  Tested on JioRouter AX6000 (JIDU6811)"
echo "=========================================="
echo ""

for bin in curl jsonfilter ubus; do
    if ! command -v "$bin" >/dev/null 2>&1; then
        echo "[-] Missing required tool: $bin"
        echo "    Install it with: apk add $bin (or opkg install $bin)"
        exit 1
    fi
done

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

printf "Enter your Telegram Bot Token (from @BotFather): "
read -r TG_TOKEN
[ -n "$TG_TOKEN" ] || { echo "[-] Telegram Bot Token is required."; exit 1; }

printf "Enter your Telegram Chat ID (leave blank to auto-bind on first /start): "
read -r TG_CHAT_ID

printf "Enter your Google Gemini API Key (optional, press Enter to skip): "
read -r GEMINI_KEY

cp "${SCRIPT_DIR}/openwrt-ai-agent.sh" /usr/bin/openwrt-ai-agent.sh
chmod 755 /usr/bin/openwrt-ai-agent.sh

cp "${SCRIPT_DIR}/openwrt-ai-agent.init" /etc/init.d/openwrt-ai-agent
chmod 755 /etc/init.d/openwrt-ai-agent

cat > /etc/openwrt-ai-agent.conf <<EOF
TG_BOT_TOKEN="${TG_TOKEN}"
TG_ADMIN_CHAT_ID="${TG_CHAT_ID}"
GEMINI_API_KEY="${GEMINI_KEY}"
GEMINI_MODELS="gemini-2.5-flash gemini-2.5-flash-lite gemini-2.0-flash"
BRAND_FOOTER="⚡ Powered by DC"
ALERT_TEMP_C=80
SLOW_PING_MS=120
POLL_TIMEOUT=25
MONITOR_INTERVAL=30
EOF
chmod 600 /etc/openwrt-ai-agent.conf

/etc/init.d/openwrt-ai-agent enable
/etc/init.d/openwrt-ai-agent restart

echo ""
echo "[+] Installation complete!"
echo "[+] Open your bot in Telegram and send /start or /status"
