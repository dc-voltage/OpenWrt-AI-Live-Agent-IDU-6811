#!/bin/sh
# OpenWrt AI Live Agent (Pro) — Zero-dependency POSIX sh + curl + jsonfilter + ubus

CONF_FILE="${1:-/etc/openwrt-ai-agent.conf}"
[ -f "$CONF_FILE" ] || { echo "Missing config: $CONF_FILE" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF_FILE"

TG_API="https://api.telegram.org/bot${TG_BOT_TOKEN}"
STATE_DIR="/tmp/openwrt-ai-agent"
OFFSET_FILE="${STATE_DIR}/offset"
KNOWN_LEASES_FILE="${STATE_DIR}/known_macs"
LAST_NET_FILE="${STATE_DIR}/last_net"
LAST_TEMP_ALERT_FILE="${STATE_DIR}/last_temp_alert"
LAST_DIGEST_DAY_FILE="${STATE_DIR}/last_digest_day"
mkdir -p "$STATE_DIR"

BRAND_FOOTER="${BRAND_FOOTER:-⚡ Powered by DC}"
ALERT_TEMP_C="${ALERT_TEMP_C:-80}"
SLOW_PING_MS="${SLOW_PING_MS:-120}"
POLL_TIMEOUT="${POLL_TIMEOUT:-25}"
MONITOR_INTERVAL="${MONITOR_INTERVAL:-30}"
DAILY_DIGEST_HOUR="${DAILY_DIGEST_HOUR:-09}"
GEMINI_MODELS="${GEMINI_MODELS:-gemini-2.5-flash gemini-2.5-flash-lite gemini-2.0-flash}"

MAIN_MENU_KB='{"inline_keyboard":[[{"text":"📊 Status","callback_data":"cmd:/status"},{"text":"🌡️ Temp","callback_data":"cmd:/temp"},{"text":"📈 Traffic","callback_data":"cmd:/traffic"}],[{"text":"📡 Clients","callback_data":"cmd:/clients"},{"text":"🌐 Net","callback_data":"cmd:/net"},{"text":"📜 Logs","callback_data":"cmd:/logs"}],[{"text":"⚡ Turbo","callback_data":"cmd:/turbo"},{"text":"🍃 Eco","callback_data":"cmd:/eco"},{"text":"🔄 Reboot","callback_data":"cmd:/reboot"}]]}'

json_escape() {
    printf '%s' "$1" | awk '
    BEGIN { ORS=""; print "\"" }
    {
        gsub(/\\/, "\\\\")
        gsub(/"/, "\\\"")
        gsub(/\t/, "\\t")
        gsub(/\r/, "")
        if (NR > 1) printf "\\n"
        printf "%s", $0
    }
    END { print "\"" }'
}

tg_send() {
    local chat_id="$1"
    local text="$2"
    local kb="${3:-}"
    local full_text="${text}

${BRAND_FOOTER}"
    local payload
    if [ -n "$kb" ]; then
        payload=$(printf '{"chat_id":%s,"text":%s,"disable_web_page_preview":true,"reply_markup":%s}' \
            "$(json_escape "$chat_id")" "$(json_escape "$full_text")" "$kb")
    else
        payload=$(printf '{"chat_id":%s,"text":%s,"disable_web_page_preview":true}' \
            "$(json_escape "$chat_id")" "$(json_escape "$full_text")")
    fi
    curl -sS -m 15 -X POST "${TG_API}/sendMessage" \
        -H "Content-Type: application/json" \
        -d "$payload" >/dev/null 2>&1 || true
}

tg_answer_cb() {
    local cb_id="$1"
    local note="${2:-}"
    local payload
    if [ -n "$note" ]; then
        payload=$(printf '{"callback_query_id":%s,"text":%s}' "$(json_escape "$cb_id")" "$(json_escape "$note")")
    else
        payload=$(printf '{"callback_query_id":%s}' "$(json_escape "$cb_id")")
    fi
    curl -sS -m 10 -X POST "${TG_API}/answerCallbackQuery" \
        -H "Content-Type: application/json" \
        -d "$payload" >/dev/null 2>&1 || true
}

tg_register_commands() {
    local payload='{"commands":[{"command":"menu","description":"Interactive control buttons"},{"command":"status","description":"System, CPU, RAM, Temp, WAN & Flows"},{"command":"traffic","description":"Live Mbps speed, GB used & top IPs"},{"command":"clients","description":"Connected Wi-Fi & DHCP clients"},{"command":"temp","description":"All hardware thermal sensors"},{"command":"net","description":"WAN IPv4/IPv6, ODU & Ping latency"},{"command":"logs","description":"Last 20 system log lines"},{"command":"turbo","description":"CPU performance mode"},{"command":"eco","description":"CPU schedutil power-saving mode"},{"command":"kick","description":"Disconnect Wi-Fi client (/kick <mac>)"},{"command":"ban","description":"Ban Wi-Fi client (/ban <mac> <sec>)"},{"command":"bans","description":"Show banned Wi-Fi MACs"},{"command":"reboot","description":"Reboot router (with confirmation)"},{"command":"ask","description":"Ask AI anything about live router"}]}'
    curl -sS -m 10 -X POST "${TG_API}/setMyCommands" \
        -H "Content-Type: application/json" \
        -d "$payload" >/dev/null 2>&1 || true
}

get_model_info() {
    ubus call system board 2>/dev/null | jsonfilter -e '@.model' 2>/dev/null || uname -n
}

get_uptime_str() {
    uptime | sed 's/^ *//; s/, *load average.*//'
}

get_cpu_info() {
    local gov freq
    gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo "n/a")
    freq=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo "0")
    if [ "$freq" -gt 0 ] 2>/dev/null; then
        freq="$((freq / 1000)) MHz"
    else
        freq="n/a"
    fi
    printf '%s (%s)' "$freq" "$gov"
}

get_mem_info() {
    awk '/MemTotal:/ {t=$2} /MemAvailable:/ {a=$2} /SwapTotal:/ {st=$2} /SwapFree:/ {sf=$2}
    END {
        used=int((t-a)/1024); tot=int(t/1024); avail=int(a/1024);
        swu=int((st-sf)/1024); swt=int(st/1024);
        printf "%d/%d MB used (%d MB avail, zram %d/%d MB)", used, tot, avail, swu, swt
    }' /proc/meminfo
}

get_max_temp_c() {
    local max=0 t
    for z in /sys/class/thermal/thermal_zone*/temp; do
        [ -r "$z" ] || continue
        t=$(cat "$z" 2>/dev/null || echo 0)
        t=$((t / 1000))
        [ "$t" -gt "$max" ] && max="$t"
    done
    echo "$max"
}

cmd_temp() {
    local out="🌡️ Thermal Sensors:"
    local name temp
    for d in /sys/class/thermal/thermal_zone*; do
        [ -d "$d" ] || continue
        name=$(cat "$d/type" 2>/dev/null || basename "$d")
        temp=$(cat "$d/temp" 2>/dev/null || echo 0)
        out="${out}
• ${name}: $((temp / 1000)).$(((temp % 1000) / 100))°C"
    done
    printf '%s' "$out"
}

cmd_net() {
    local wan_ip wan6_ip gw ping_out loss avg
    wan_ip=$(ubus call network.interface.wan status 2>/dev/null | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null || echo "down")
    gw=$(ubus call network.interface.wan status 2>/dev/null | jsonfilter -e '@.route[0].nexthop' 2>/dev/null || echo "n/a")
    wan6_ip=$(ubus call network.interface.wan6 status 2>/dev/null | jsonfilter -e '@["ipv6-address"][0].address' 2>/dev/null || echo "none")
    ping_out=$(ping -c 3 -W 2 1.1.1.1 2>/dev/null || echo "")
    loss=$(printf '%s\n' "$ping_out" | sed -n 's/.* \([0-9]*\)% packet loss.*/\1/p' | head -n 1)
    avg=$(printf '%s\n' "$ping_out" | sed -n 's/.*= [0-9.]*\/\([0-9.]*\)\/.*/\1/p' | head -n 1)
    [ -z "$loss" ] && loss="100"
    [ -z "$avg" ] && avg="timeout"
    printf "🌐 Network & ODU Status\n• WAN IPv4: %s\n• ODU/Gateway: %s\n• WAN IPv6: %s\n• Ping 1.1.1.1: %s ms (%s%% loss)\n• Active Flows: %s" \
        "$wan_ip" "$gw" "$wan6_ip" "$avg" "$loss" "$(wc -l < /proc/net/nf_conntrack 2>/dev/null || echo 0)"
}

cmd_traffic() {
    local wan_dev rx1 tx1 rx2 tx2 dl_mbps ul_mbps rx_gb tx_gb top_ips
    wan_dev=$(ubus call network.interface.wan status 2>/dev/null | jsonfilter -e '@.l3_device' 2>/dev/null || echo "wan")
    read -r rx1 tx1 <<EOF
$(awk -v d="${wan_dev}:" '$1==d {print $2, $10}' /proc/net/dev 2>/dev/null || echo "0 0")
EOF
    sleep 1
    read -r rx2 tx2 <<EOF
$(awk -v d="${wan_dev}:" '$1==d {print $2, $10}' /proc/net/dev 2>/dev/null || echo "0 0")
EOF
    dl_mbps=$(awk -v a="${rx1:-0}" -v b="${rx2:-0}" 'BEGIN {printf "%.2f", ((b-a)*8)/1000000}')
    ul_mbps=$(awk -v a="${tx1:-0}" -v b="${tx2:-0}" 'BEGIN {printf "%.2f", ((b-a)*8)/1000000}')
    rx_gb=$(awk -v b="${rx2:-0}" 'BEGIN {printf "%.2f", b/1073741824}')
    tx_gb=$(awk -v b="${tx2:-0}" 'BEGIN {printf "%.2f", b/1073741824}')

    top_ips=$(awk '
        {
            for (i=1; i<=NF; i++) {
                if ($i ~ /^src=192\.168\./) {
                    sub(/^src=/, "", $i); c[$i]++; break
                }
            }
        }
        END { for (ip in c) printf "%d %s\n", c[ip], ip }
    ' /proc/net/nf_conntrack 2>/dev/null | sort -rn | head -n 5 | awk '{printf "• %s: %s flows\n", $2, $1}')
    [ -z "$top_ips" ] && top_ips="• (none)"

    printf "📈 Live WAN Traffic (%s)\n• Download: %s Mbps\n• Upload: %s Mbps\n• Total RX: %s GB | TX: %s GB\n\n🔥 Top Active LAN IPs:\n%s" \
        "$wan_dev" "$dl_mbps" "$ul_mbps" "$rx_gb" "$tx_gb" "$top_ips"
}

cmd_clients() {
    local out="📡 Connected Clients:"
    local iface ssid mac line host
    for iface in $(iwinfo 2>/dev/null | awk '/ESSID:/ {print $1}'); do
        ssid=$(iwinfo "$iface" info 2>/dev/null | sed -n 's/.*ESSID: "\(.*\)".*/\1/p')
        out="${out}

[${iface} | ${ssid}]"
        iw dev "$iface" station dump 2>/dev/null | awk '
            /^Station / {mac=$2}
            /signal:/ {sig=$2 " dBm"}
            /tx bitrate:/ {tx=$3 " " $4}
            /rx bitrate:/ {rx=$3 " " $4; printf "• %s | %s | TX:%s RX:%s\n", mac, sig, tx, rx}
        ' > "${STATE_DIR}/sta_tmp"
        if [ -s "${STATE_DIR}/sta_tmp" ]; then
            while IFS= read -r line; do
                mac=$(printf '%s' "$line" | awk '{print $2}')
                host=$(awk -v m="$mac" 'tolower($2)==tolower(m) {print $4 " (" $3 ")"}' /tmp/dhcp.leases 2>/dev/null | head -n 1)
                [ -z "$host" ] && host="unknown"
                out="${out}
${line} — ${host}"
            done < "${STATE_DIR}/sta_tmp"
        else
            out="${out}
• (none)"
        fi
    done
    if [ -s /tmp/dhcp.leases ]; then
        out="${out}

📋 DHCP Leases:"
        while read -r _ mac ip host _; do
            out="${out}
• ${host} | ${ip} | ${mac}"
        done < /tmp/dhcp.leases
    fi
    printf '%s' "$out"
}

cmd_status() {
    local max_t wifi_cnt
    max_t=$(get_max_temp_c)
    wifi_cnt=$(iwinfo 2>/dev/null | grep -c "ESSID:" || echo 0)
    printf "🤖 OpenWrt Live Status\n• Device: %s\n• Uptime: %s\n• CPU: %s\n• Max Temp: %s°C\n• RAM: %s\n• Flows: %s\n• Wi-Fi Radios UP: %s\n\n%s" \
        "$(get_model_info)" \
        "$(get_uptime_str)" \
        "$(get_cpu_info)" \
        "$max_t" \
        "$(get_mem_info)" \
        "$(wc -l < /proc/net/nf_conntrack 2>/dev/null || echo 0)" \
        "$wifi_cnt" \
        "$(cmd_net)"
}

cmd_logs() {
    local logs
    logs=$(logread -l 20 2>/dev/null || logread | tail -n 20)
    printf "📜 Recent System Logs:\n%s" "$logs"
}

cmd_governor() {
    local mode="$1"
    local f
    for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -w "$f" ] && echo "$mode" > "$f" 2>/dev/null || true
    done
    printf "⚙️ CPU Governor set to: %s\nNow: %s" "$mode" "$(get_cpu_info)"
}

cmd_kick_ban() {
    local mac="$1"
    local ban_sec="${2:-0}"
    [ -n "$mac" ] || { printf "Usage: /kick <mac> or /ban <mac> <seconds>"; return; }
    local ok=0 obj
    for obj in hostapd.phy0-ap0 hostapd.phy1-ap0; do
        if [ "$ban_sec" -gt 0 ] 2>/dev/null; then
            ubus call "$obj" del_client "{\"addr\":\"$mac\",\"reason\":5,\"deauth\":true,\"ban_time\":$((ban_sec * 1000))}" 2>/dev/null && ok=1
        else
            ubus call "$obj" del_client "{\"addr\":\"$mac\",\"reason\":5,\"deauth\":true}" 2>/dev/null && ok=1
        fi
    done
    if [ "$ok" -eq 1 ]; then
        if [ "$ban_sec" -gt 0 ] 2>/dev/null; then
            printf "🚫 Banned %s for %ss" "$mac" "$ban_sec"
        else
            printf "👢 Kicked %s from Wi-Fi" "$mac"
        fi
    else
        printf "⚠️ Failed to kick/ban %s (check MAC format aa:bb:cc:dd:ee:ff)" "$mac"
    fi
}

cmd_bans() {
    local out="🚫 Active Wi-Fi Bans:"
    for obj in hostapd.phy0-ap0 hostapd.phy1-ap0; do
        out="${out}
[${obj}]
$(ubus call "$obj" list_bans 2>/dev/null || echo '{}')"
    done
    printf '%s' "$out"
}

gemini_ask() {
    local prompt="$1"
    if [ -z "$GEMINI_API_KEY" ] || [ "$GEMINI_API_KEY" = "YOUR_GEMINI_API_KEY" ]; then
        return 1
    fi
    local payload resp answer model
    payload=$(printf '{"contents":[{"parts":[{"text":%s}]}]}' "$(json_escape "$prompt")")
    for model in $GEMINI_MODELS; do
        resp=$(curl -sS -m 25 -X POST \
            "https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${GEMINI_API_KEY}" \
            -H "Content-Type: application/json" \
            -d "$payload" 2>/dev/null || true)
        answer=$(printf '%s' "$resp" | jsonfilter -e '@.candidates[0].content.parts[0].text' 2>/dev/null || true)
        if [ -n "$answer" ]; then
            printf '%s' "$answer"
            return 0
        fi
    done
    return 1
}

cmd_ai() {
    local chat_id="$1"
    local prompt="$2"
    if [ -z "$GEMINI_API_KEY" ] || [ "$GEMINI_API_KEY" = "YOUR_GEMINI_API_KEY" ]; then
        tg_send "$chat_id" "ℹ️ Gemini API key not configured. Use /menu for live controls." "$MAIN_MENU_KB"
        return
    fi
    local context full_prompt answer action target act_kb=""
    context=$(printf "%s\n\n%s\n\n%s\n\n%s" "$(cmd_status)" "$(cmd_temp)" "$(cmd_clients)" "$(cmd_logs)")
    full_prompt="You are an expert OpenWrt Router Live AI Agent on $(get_model_info).
Answer concisely using ONLY the live telemetry below.
If the user explicitly asks to perform one of these safe actions, include EXACTLY ONE action tag on the last line:
- [ACTION:TURBO] (switch CPU to performance)
- [ACTION:ECO] (switch CPU to schedutil)
- [ACTION:KICK:<mac>] (kick Wi-Fi client)
- [ACTION:BAN:<mac>] (ban Wi-Fi client 300s)
- [ACTION:REBOOT] (reboot router)
Otherwise do NOT include any [ACTION:...] tag.

LIVE TELEMETRY:
${context}

USER QUESTION:
${prompt}"

    if ! answer=$(gemini_ask "$full_prompt"); then
        tg_send "$chat_id" "⚠️ AI temporarily unavailable (model busy/error). Try /status or /menu."
        return
    fi

    action=$(printf '%s\n' "$answer" | sed -n 's/.*\[ACTION:\([A-Z0-9_:.-]*\)\].*/\1/p' | tail -n 1)
    answer=$(printf '%s\n' "$answer" | sed 's/\[ACTION:[^]]*\]//g')

    case "$action" in
        TURBO)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] && answer="${answer}

$(cmd_governor performance)"
            ;;
        ECO)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] && answer="${answer}

$(cmd_governor schedutil)"
            ;;
        KICK:*)
            target="${action#KICK:}"
            act_kb=$(printf '{"inline_keyboard":[[{"text":"✅ Confirm Kick %s","callback_data":"cmd:/kick %s"},{"text":"❌ Cancel","callback_data":"cmd:/cancel"}]]}' "$target" "$target")
            ;;
        BAN:*)
            target="${action#BAN:}"
            act_kb=$(printf '{"inline_keyboard":[[{"text":"✅ Confirm Ban 5m %s","callback_data":"cmd:/ban %s 300"},{"text":"❌ Cancel","callback_data":"cmd:/cancel"}]]}' "$target" "$target")
            ;;
        REBOOT)
            act_kb='{"inline_keyboard":[[{"text":"✅ Confirm Reboot","callback_data":"cmd:/reboot_confirm"},{"text":"❌ Cancel","callback_data":"cmd:/cancel"}]]}'
            ;;
    esac

    tg_send "$chat_id" "$answer" "$act_kb"
}

cmd_help() {
    cat <<'EOF'
🤖 OpenWrt AI Live Agent (Pro):
Tap any button below or type a command / AI question:
/menu — Show control buttons
/status — System, CPU, RAM, Temp, WAN & Flows
/traffic — Live Mbps speed, GB used & top IPs
/clients — Connected Wi-Fi & DHCP clients
/temp — All 13 hardware thermal sensors
/net — WAN IPv4/IPv6, ODU & Ping latency
/logs — Last 20 system log lines
/turbo | /eco — CPU performance / power-saving
/kick <mac> | /ban <mac> <sec> — Wi-Fi access control
/reboot — Reboot router (with confirmation)
/ask <question> (or any text) — Live AI Agent
EOF
}

save_admin_chat_id() {
    local cid="$1"
    TG_ADMIN_CHAT_ID="$cid"
    if grep -q '^TG_ADMIN_CHAT_ID=' "$CONF_FILE" 2>/dev/null; then
        sed -i "s|^TG_ADMIN_CHAT_ID=.*|TG_ADMIN_CHAT_ID=\"${cid}\"|" "$CONF_FILE"
    else
        printf 'TG_ADMIN_CHAT_ID="%s"\n' "$cid" >> "$CONF_FILE"
    fi
}

handle_message() {
    local chat_id="$1"
    local text="$2"
    [ -n "$text" ] || return

    if [ -z "$TG_ADMIN_CHAT_ID" ]; then
        save_admin_chat_id "$chat_id"
        tg_send "$chat_id" "✅ Admin Chat ID bound to ${chat_id}.
$(cmd_help)" "$MAIN_MENU_KB"
        return
    fi

    local cmd arg1 arg2
    cmd=$(printf '%s' "$text" | awk '{print $1}')
    arg1=$(printf '%s' "$text" | awk '{print $2}')
    arg2=$(printf '%s' "$text" | awk '{print $3}')

    case "$cmd" in
        /start|/help|/menu)
            tg_send "$chat_id" "$(cmd_help)" "$MAIN_MENU_KB"
            ;;
        /cancel)
            tg_send "$chat_id" "❌ Cancelled."
            ;;
        /status)
            tg_send "$chat_id" "$(cmd_status)" "$MAIN_MENU_KB"
            ;;
        /traffic)
            tg_send "$chat_id" "$(cmd_traffic)"
            ;;
        /net)
            tg_send "$chat_id" "$(cmd_net)"
            ;;
        /clients)
            tg_send "$chat_id" "$(cmd_clients)"
            ;;
        /temp)
            tg_send "$chat_id" "$(cmd_temp)"
            ;;
        /logs)
            tg_send "$chat_id" "$(cmd_logs)"
            ;;
        /bans)
            tg_send "$chat_id" "$(cmd_bans)"
            ;;
        /turbo)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] || { tg_send "$chat_id" "⛔ Admin only."; return; }
            tg_send "$chat_id" "$(cmd_governor performance)"
            ;;
        /eco)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] || { tg_send "$chat_id" "⛔ Admin only."; return; }
            tg_send "$chat_id" "$(cmd_governor schedutil)"
            ;;
        /kick)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] || { tg_send "$chat_id" "⛔ Admin only."; return; }
            tg_send "$chat_id" "$(cmd_kick_ban "$arg1" 0)"
            ;;
        /ban)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] || { tg_send "$chat_id" "⛔ Admin only."; return; }
            tg_send "$chat_id" "$(cmd_kick_ban "$arg1" "${arg2:-300}")"
            ;;
        /reboot)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] || { tg_send "$chat_id" "⛔ Admin only."; return; }
            tg_send "$chat_id" "⚠️ Are you sure you want to reboot the router?" '{"inline_keyboard":[[{"text":"✅ Confirm Reboot","callback_data":"cmd:/reboot_confirm"},{"text":"❌ Cancel","callback_data":"cmd:/cancel"}]]}'
            ;;
        /reboot_confirm)
            [ "$chat_id" = "$TG_ADMIN_CHAT_ID" ] || { tg_send "$chat_id" "⛔ Admin only."; return; }
            tg_send "$chat_id" "🔄 Rebooting router now..."
            sleep 1
            reboot
            ;;
        /ask)
            local q
            q=$(printf '%s' "$text" | sed 's|^/ask *||')
            cmd_ai "$chat_id" "$q"
            ;;
        *)
            cmd_ai "$chat_id" "$text"
            ;;
    esac
}

run_monitor_loop() {
    [ -f "$KNOWN_LEASES_FILE" ] || awk '{print $2}' /tmp/dhcp.leases 2>/dev/null | sort -u > "$KNOWN_LEASES_FILE"

    while true; do
        if [ -n "$TG_ADMIN_CHAT_ID" ]; then
            # 1. New device detection with quick Kick/Ban buttons
            if [ -s /tmp/dhcp.leases ]; then
                while read -r _ mac ip host _; do
                    if ! grep -qi "^${mac}$" "$KNOWN_LEASES_FILE" 2>/dev/null; then
                        echo "$mac" >> "$KNOWN_LEASES_FILE"
                        local kb
                        kb=$(printf '{"inline_keyboard":[[{"text":"👢 Kick","callback_data":"cmd:/kick %s"},{"text":"🚫 Ban 5m","callback_data":"cmd:/ban %s 300"}]]}' "$mac" "$mac")
                        tg_send "$TG_ADMIN_CHAT_ID" "🆕 New Device Connected!
• Host: ${host}
• IP: ${ip}
• MAC: ${mac}" "$kb"
                    fi
                done < /tmp/dhcp.leases
            fi

            # 2. High temperature alert (max once per 10 mins)
            local max_t now last_ta
            max_t=$(get_max_temp_c)
            if [ "$max_t" -ge "$ALERT_TEMP_C" ] 2>/dev/null; then
                now=$(date +%s)
                last_ta=$(cat "$LAST_TEMP_ALERT_FILE" 2>/dev/null || echo 0)
                if [ $((now - last_ta)) -ge 600 ]; then
                    echo "$now" > "$LAST_TEMP_ALERT_FILE"
                    tg_send "$TG_ADMIN_CHAT_ID" "🔥 High Temperature Alert: ${max_t}°C!"
                fi
            fi

            # 3. Network state transition alert + AI root-cause summary on drop
            local pout loss avg cur_net prev_net
            pout=$(ping -c 2 -W 2 1.1.1.1 2>/dev/null || echo "")
            loss=$(printf '%s\n' "$pout" | sed -n 's/.* \([0-9]*\)% packet loss.*/\1/p' | head -n 1)
            avg=$(printf '%s\n' "$pout" | sed -n 's/.*= [0-9.]*\/\([0-9.]*\)\/.*/\1/p' | cut -d. -f1 | head -n 1)
            if [ -z "$loss" ] || [ "$loss" = "100" ]; then
                cur_net="down"
            elif [ "$loss" -gt 0 ] || [ -z "$avg" ] || [ "$avg" -ge "$SLOW_PING_MS" ]; then
                cur_net="slow"
            else
                cur_net="good"
            fi
            prev_net=$(cat "$LAST_NET_FILE" 2>/dev/null || echo "")
            if [ -n "$prev_net" ] && [ "$cur_net" != "$prev_net" ]; then
                case "$cur_net" in
                    down) tg_send "$TG_ADMIN_CHAT_ID" "🔴 Internet DOWN (100% loss)" ;;
                    slow) tg_send "$TG_ADMIN_CHAT_ID" "🔵 Internet SLOW (${avg:-?} ms, ${loss}% loss)" ;;
                    good)
                        local diag=""
                        if [ "$prev_net" = "down" ] && [ -n "$GEMINI_API_KEY" ] && [ "$GEMINI_API_KEY" != "YOUR_GEMINI_API_KEY" ]; then
                            diag=$(gemini_ask "Internet just recovered after a drop. Briefly explain any WAN/DHCP/link clue in these logs in 2 lines: $(cmd_logs)" || true)
                            [ -n "$diag" ] && diag="

🤖 AI Diagnosis: ${diag}"
                        fi
                        tg_send "$TG_ADMIN_CHAT_ID" "🟢 Internet RECOVERED (${avg} ms)${diag}"
                        ;;
                esac
            fi
            echo "$cur_net" > "$LAST_NET_FILE"

            # 4. Daily Health Digest
            local today cur_hr last_day
            today=$(date +%Y-%m-%d)
            cur_hr=$(date +%H)
            last_day=$(cat "$LAST_DIGEST_DAY_FILE" 2>/dev/null || echo "")
            if [ "$cur_hr" = "$DAILY_DIGEST_HOUR" ] && [ "$last_day" != "$today" ]; then
                echo "$today" > "$LAST_DIGEST_DAY_FILE"
                tg_send "$TG_ADMIN_CHAT_ID" "☀️ Daily Router Health Digest

$(cmd_status)" "$MAIN_MENU_KB"
            fi
        fi
        sleep "$MONITOR_INTERVAL"
    done
}

# Register Telegram / command menu on startup
tg_register_commands &

# Start background monitor
run_monitor_loop &
MON_PID=$!
trap 'kill "$MON_PID" 2>/dev/null || true' EXIT INT TERM

# Main Telegram long-polling loop (messages + inline button callbacks)
OFFSET=$(cat "$OFFSET_FILE" 2>/dev/null || echo 0)
while true; do
    RESP=$(curl -sS -m $((POLL_TIMEOUT + 10)) \
        "${TG_API}/getUpdates?timeout=${POLL_TIMEOUT}&offset=${OFFSET}" 2>/dev/null || true)
    [ -n "$RESP" ] || { sleep 3; continue; }

    IDX=0
    while true; do
        UID=$(printf '%s' "$RESP" | jsonfilter -e "@.result[${IDX}].update_id" 2>/dev/null || true)
        [ -n "$UID" ] || break

        CB_ID=$(printf '%s' "$RESP" | jsonfilter -e "@.result[${IDX}].callback_query.id" 2>/dev/null || true)
        if [ -n "$CB_ID" ]; then
            CID=$(printf '%s' "$RESP" | jsonfilter -e "@.result[${IDX}].callback_query.message.chat.id" 2>/dev/null || true)
            CBDATA=$(printf '%s' "$RESP" | jsonfilter -e "@.result[${IDX}].callback_query.data" 2>/dev/null || true)
            tg_answer_cb "$CB_ID" &
            case "$CBDATA" in
                cmd:*)
                    handle_message "$CID" "${CBDATA#cmd:}" &
                    ;;
            esac
        else
            CID=$(printf '%s' "$RESP" | jsonfilter -e "@.result[${IDX}].message.chat.id" 2>/dev/null || true)
            TXT=$(printf '%s' "$RESP" | jsonfilter -e "@.result[${IDX}].message.text" 2>/dev/null || true)
            if [ -n "$CID" ] && [ -n "$TXT" ]; then
                handle_message "$CID" "$TXT" &
            fi
        fi

        OFFSET=$((UID + 1))
        echo "$OFFSET" > "$OFFSET_FILE"
        IDX=$((IDX + 1))
    done
done
