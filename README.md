# OpenWrt AI Live Agent (JioRouter AX6000 / `JIDU6811`)

A **zero-dependency (~1.5 MB RAM)** **Telegram + Google Gemini AI Live Router Assistant** built for OpenWrt (tested on **JioRouter AX6000 `JIDU6811` / Qualcomm IPQ9574, OpenWrt SNAPSHOT `aarch64`**).

> **Privacy & Bring-Your-Own-Key (BYOK):**  
> This repository contains **zero hardcoded API keys, tokens, serial numbers, MAC addresses, or personal IPs**. Every user supplies their own Telegram Bot Token and Gemini API Key on their own router.

---

## ✨ What This Agent Can Do

### 1. Live Hardware & Network Telemetry
- **`/status`** — Device model, uptime, CPU frequency & governor, max temperature across **13 hardware thermal sensors**, RAM + zram usage, active NAT conntrack flows, WAN IPv4/IPv6, gateway ping, and Wi-Fi radio count.
- **`/temp`** — Detailed °C reading from all 13 thermal zones (`cpu0`–`cpu3`, `nss-top-thermal`, `wcss-phyb-thermal`, `ubi-0`–`3`, etc.).
- **`/net`** — WAN IPv4, IPv6, gateway reachability, `1.1.1.1` latency & packet loss, active flows.
- **`/clients`** — Connected 2.4 GHz / 5 GHz Wi-Fi stations (MAC, signal dBm, TX/RX rates) + DHCP hostnames & IPs.
- **`/logs`** — Last 20 lines of `logread`.

### 2. Active Router Controls (`ubus` + `sysfs`, Admin-Only)
- **`/turbo`** — Switch CPU governor to `performance`.
- **`/eco`** — Switch CPU governor to `schedutil` (power saving).
- **`/kick <mac>`** — Disconnect a Wi-Fi client immediately via `hostapd`.
- **`/ban <mac> <seconds>`** — Kick and temporarily ban a Wi-Fi client (default `300s`).
- **`/bans`** — List active Wi-Fi bans.

### 3. Proactive Auto-Alerts (Background Monitor)
- 🆕 **New Device Alert:** Notifies you when a new MAC address gets a DHCP lease.
- 🔥 **Thermal Alert:** Warns if any sensor reaches `>= 80°C` (configurable).
- 🔴/🔵/🟢 **Internet State Alerts:** Notifies on Internet DOWN (`100%` loss), SLOW (`>= 120 ms` or packet loss), and RECOVERED.

### 4. Natural-Language AI Diagnosis (Google Gemini)
- Send `/ask <question>` or **just type any normal message** (e.g., *"Why is my ping high?"*, *"Which device has weak Wi-Fi signal?"*, *"Check CPU temp and logs"*).
- The agent automatically attaches a **live snapshot** of your router's telemetry and recent logs and sends it to Gemini (`gemini-2.5-flash` with automatic fallback to `gemini-2.5-flash-lite` / `gemini-2.0-flash`).

---

## 📸 Screenshots

| Commands & 13 Thermal Sensors | Turbo Mode & AI Chat | Instant New Device Alert |
| :---: | :---: | :---: |
| ![Commands & Thermal Sensors](screenshots/01-commands-temp.png) | ![Turbo Mode & AI](screenshots/02-turbo-ai.png) | ![New Device Alert](screenshots/03-new-device-alert.png) |

---

## 🛠️ A-to-Z Beginner Setup Guide

### Step 1: Create Your Own Telegram Bot (2 minutes)
1. Open Telegram and search for **`@BotFather`**.
2. Send `/newbot` and follow the prompts to choose a name and username (ending in `bot`).
3. Copy the **Bot Token** that `@BotFather` gives you (looks like `123456789:ABCdef...`).

### Step 2: Get a Free Google Gemini API Key (Optional, for AI Chat)
1. Go to [Google AI Studio](https://aistudio.google.com/) and sign in.
2. Click **Create API Key** and copy your key.
3. *(If you skip this step, all `/status`, `/clients`, `/temp`, `/kick`, `/ban`, and auto-alerts still work 100% locally!)*

### Step 3: Install on Your OpenWrt Router
1. Connect to your OpenWrt router over SSH (usually `192.168.1.1` on LAN):
   ```sh
   ssh root@192.168.1.1
   ```
2. Download this repository onto your PC (or directly to `/tmp` on the router) and copy the `openwrt-ai-agent` folder to the router, or run:
   ```sh
   mkdir -p /tmp/openwrt-ai-agent && cd /tmp/openwrt-ai-agent
   curl -fLO https://raw.githubusercontent.com/dc-voltage/OpenWrt-AI-Live-Agent-IDU-6811/main/openwrt-ai-agent.sh
   curl -fLO https://raw.githubusercontent.com/dc-voltage/OpenWrt-AI-Live-Agent-IDU-6811/main/openwrt-ai-agent.init
   curl -fLO https://raw.githubusercontent.com/dc-voltage/OpenWrt-AI-Live-Agent-IDU-6811/main/install.sh
   chmod +x install.sh
   ./install.sh
   ```
3. Paste your **Telegram Bot Token** and optional **Gemini API Key** when prompted.
   - Leave **Chat ID** blank if you want the bot to **auto-bind** to the first person who sends `/start`!

### Step 4: Start Using Your Bot
1. Open your bot in Telegram and tap **Start** (`/start`).
2. Try `/status`, `/temp`, `/clients`, `/net`, or ask a question like:
   > *"Summarize my router health and connected devices"*

---

## 📁 Repository Files
- `openwrt-ai-agent.sh` — Main POSIX `sh` agent (Telegram long-polling + background monitor + `ubus` + Gemini API)
- `openwrt-ai-agent.init` — OpenWrt `procd` service (`/etc/init.d/openwrt-ai-agent`)
- `install.sh` — Interactive one-command installer
- `config.example.env` — Configuration template (`/etc/openwrt-ai-agent.conf`)
- `.gitignore` — Excludes `*.env` / `*.key` / `*.secret` so private credentials are never committed

---

## 🔒 Security Best Practices
- **Never share or commit `/etc/openwrt-ai-agent.conf`** — keep its permissions `chmod 600`.
- Always set `TG_ADMIN_CHAT_ID` so only your Telegram account can run `/kick`, `/ban`, `/turbo`, and `/eco`.
- Set a strong `root` password on OpenWrt (`passwd` or LuCI → *System → Administration*).

---

⚡ Powered by DC
