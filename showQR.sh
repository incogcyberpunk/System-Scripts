#!/usr/bin/env bash
# Show a QR code in a floating ghostty popup (class: qr.popup).
#
#   showQR.sh <text...>   encode the given text/url
#   showQR.sh -           read text from stdin
#   showQR.sh -c          clipboard text (wl-paste)
#   showQR.sh -p          prompt for text (rofi)
#   showQR.sh -w          currently connected Wi-Fi (NetworkManager)
#   showQR.sh             piped stdin if any, else clipboard
#   showQR.sh -- <text>   encode text that starts with "-"
set -euo pipefail

caption=""

usage() {
    sed -n '2,10s/^# \{0,1\}//p' "$0" >&2
    exit 1
}

die() {
    echo "Error: $*" >&2
    notify-send -a showQR "QR code" "$*" 2>/dev/null || true
    exit 1
}

need() { command -v "$1" &>/dev/null || die "$1 not installed"; }

clipboard() {
    need wl-paste
    wl-paste -n -t text 2>/dev/null || die "Clipboard has no text"
}

prompt() {
    need rofi
    rofi -dmenu -p "QR text" -l 0 </dev/null # Esc -> non-zero -> silent exit
}

# Escape \ ; , : " as required by the WIFI: QR format
wifi_escape() { sed 's/[\\;,:"]/\\&/g' <<<"$1"; }

# One setting of a connection, unescaped (-g alone turns ":" into "\:")
nm_get() { nmcli -e no "${@:3}" -g "$2" connection show uuid "$1"; }

wifi() {
    need nmcli
    local uuid type mode con="" ssid sec pass hidden

    # Active Wi-Fi client connection; skips AP-mode profiles such as the hotspot
    while IFS=: read -r uuid type; do
        [[ $type == 802-11-wireless ]] || continue
        mode=$(nm_get "$uuid" 802-11-wireless.mode)
        [[ -z $mode || $mode == infrastructure ]] && { con=$uuid; break; }
    done < <(nmcli -t -f UUID,TYPE connection show --active)
    [[ -n $con ]] || die "Not connected to Wi-Fi"

    ssid=$(nm_get "$con" 802-11-wireless.ssid)
    sec=$(nm_get "$con" 802-11-wireless-security.key-mgmt)
    [[ -n $ssid ]] || die "Could not read the connected network name"

    case $sec in
        "")
            content="WIFI:T:nopass;S:$(wifi_escape "$ssid");;"
            ;;
        wpa-psk | sae)
            pass=$(nm_get "$con" 802-11-wireless-security.psk --show-secrets)
            [[ -n $pass ]] || die "NetworkManager has no saved password for $ssid"
            [[ $(nm_get "$con" 802-11-wireless.hidden) == yes ]] && hidden=true || hidden=false
            # T:WPA covers WPA2 and WPA2/3 transition networks on all common scanners
            content="WIFI:T:WPA;S:$(wifi_escape "$ssid");P:$(wifi_escape "$pass");H:$hidden;;"
            ;;
        *)
            die "Unsupported Wi-Fi security: $sec"
            ;;
    esac
    caption="Wi-Fi: $ssid"
}

# Display width in characters, independent of the caller's locale
width() {
    local LC_ALL=C.UTF-8
    echo "${#1}"
}

need qrencode
need ghostty

case ${1-} in
    -h | --help) usage ;;
    -c | --clip) content=$(clipboard) ;;
    -p | --prompt) content=$(prompt) ;;
    -w | --wifi) wifi ;;
    -) content=$(cat) ;;
    --) shift; content="$*" ;;
    -?*) usage ;;
    "") if [[ ! -t 0 ]]; then content=$(cat); else content=$(clipboard); fi ;;
    *) content="$*" ;;
esac

[[ -n ${content//[[:space:]]/} ]] || die "No content to encode"

# UTF8 (not UTF8i) draws light modules as foreground blocks, which gives the
# normal dark-on-light QR on a dark terminal theme. -m 2 keeps a light quiet
# zone that scanners can find.
art=$(printf '%s' "$content" | qrencode -m 2 -t UTF8) || die "Content too long for a QR code"
mapfile -t qr <<<"$art"

lines=("" "${qr[@]}" "")
[[ -n $caption ]] && lines+=("$caption" "")
lines+=("Press any key to close...")

# Size the window to the content (2 spare columns per side) so no line wraps
# and nothing scrolls off, and center every line in it.
cols=0
for line in "${lines[@]}"; do
    w=$(width "$line")
    ((w > cols)) && cols=$w
done
cols=$((cols + 4))
text=""
for i in "${!lines[@]}"; do
    w=$(width "${lines[i]}")
    ((i > 0)) && text+=$'\n'
    [[ -n ${lines[i]} ]] && text+="$(printf '%*s' $(((cols - w) / 2)) '')${lines[i]}"
done

# Pass data via the environment (not argv or the command string): no shell
# injection, and the Wi-Fi password is not visible in /proc/*/cmdline.
# shellcheck disable=SC2016 # expanded by the popup's bash, not here
QR_TEXT=$text ghostty --class=qr.popup --window-padding-y=0 \
    --window-width="$cols" --window-height="${#lines[@]}" \
    -e bash -c 'printf "%s" "$QR_TEXT"; read -rsn 1'
