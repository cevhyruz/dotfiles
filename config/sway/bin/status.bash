#!/usr/bin/env bash
# ~/.config/sway/status.bash
# Long-lived i3bar/swaybar JSON status script with a focused-window title.
# Requires: jq (for the title). Everything else is optional/coreutils.
#
# Title updates come straight from sway's event stream and only re-render
# the cached bar line, so switching windows never waits on slow stats
# (nmcli, wpctl, df, ...). Those refresh every INTERVAL seconds.

INTERVAL=2
TITLE_MAX=100

# Catppuccin Mocha
C_TEXT="#cdd6f4"
C_BLUE="#89b4fa"
C_GREEN="#a6e3a1"
C_YELLOW="#f9e2af"
C_RED="#f38ba8"
C_MUTED="#6c7086"

prev_total=0
prev_idle=0
STATS=""
WOKE=0
last_full=-999

# ---------- focused window title (event driven) ----------
TITLE_FILE=$(mktemp)
MAIN_PID=$$
MARK=$'\001'

# Slow path, only for events that carry no title (close, workspace switch)
update_title() {
    swaymsg -t get_tree 2>/dev/null | jq -r '
        [recurse(.nodes[]?, .floating_nodes[]?)
         | select(.focused == true and (.type == "con" or .type == "floating_con"))
         | .name // empty][0] // empty' > "$TITLE_FILE.tmp"
    mv -f "$TITLE_FILE.tmp" "$TITLE_FILE"
}

title_watcher() {
    command -v swaymsg >/dev/null && command -v jq >/dev/null || return
    update_title
    kill -USR1 "$MAIN_PID" 2>/dev/null
    # One persistent jq process: focus/title events already contain the title.
    swaymsg -r -t subscribe -m '["window","workspace"]' \
    | jq --unbuffered -r '
        if .container != null and (.change == "focus" or .change == "title") and .container.focused == true
        then (.container.name // "")
        else "\u0001" end' \
    | while IFS= read -r line; do
        if [[ $line == "$MARK" ]]; then
            update_title
        else
            printf '%s\n' "$line" > "$TITLE_FILE.tmp" && mv -f "$TITLE_FILE.tmp" "$TITLE_FILE"
        fi
        kill -USR1 "$MAIN_PID" 2>/dev/null
    done
}

title_watcher &
WATCHER=$!

cleanup() {
    pkill -P "$WATCHER" 2>/dev/null
    kill "$WATCHER" 2>/dev/null
    rm -f "$TITLE_FILE" "$TITLE_FILE.tmp"
}
trap cleanup EXIT
trap 'WOKE=1' USR1

# ---------- helpers ----------
# block <var> <name> <text> <color>   (no subshell)
block() {
    printf -v "$1" '{"name":"%s","full_text":"%s","color":"%s"}' "$2" "$3" "$4"
}

pct_color() {
    if   (( $1 >= 85 )); then PCT=$C_RED
    elif (( $1 >= 60 )); then PCT=$C_YELLOW
    else                      PCT=$C_GREEN
    fi
}

read_cpu() {
    local user nice system idle iowait irq softirq steal
    read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat
    local idle_all=$((idle + iowait))
    local total=$((user + nice + system + idle + iowait + irq + softirq + steal))
    local dt=$((total - prev_total))
    local di=$((idle_all - prev_idle))
    prev_total=$total
    prev_idle=$idle_all
    if (( dt > 0 )); then CPU=$(( 100 * (dt - di) / dt )); else CPU=0; fi
}

read_mem() {
    MEM=$(awk '/^MemTotal/ {t=$2} /^MemAvailable/ {a=$2} END {printf "%d", (t-a)*100/t}' /proc/meminfo)
}

read_disk() {
    DISK=$(df --output=pcent / | tail -1 | tr -dc '0-9')
}

read_net() {
    local iface ip ssid
    iface=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
    if [[ -z $iface ]]; then
        NET="offline"; NET_COLOR=$C_RED
        return
    fi
    ip=$(ip -4 -o addr show dev "$iface" | awk '{print $4; exit}' | cut -d/ -f1)
    if [[ -d /sys/class/net/$iface/wireless ]] && command -v nmcli >/dev/null; then
        ssid=$(nmcli -t -f active,ssid dev wifi 2>/dev/null | awk -F: '$1=="yes" {print $2; exit}')
        NET="${ssid:-$iface} $ip"
    else
        NET="$iface $ip"
    fi
    NET_COLOR=$C_BLUE
}

read_vol() {
    local out
    if command -v wpctl >/dev/null; then
        out=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null)
        if [[ $out == *MUTED* ]]; then VOL="muted"; VOL_COLOR=$C_MUTED; return; fi
        VOL=$(awk '{printf "%d%%", $2*100}' <<< "$out")
        VOL_COLOR=$C_TEXT
    elif command -v pactl >/dev/null; then
        if [[ $(pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null) == *yes* ]]; then
            VOL="muted"; VOL_COLOR=$C_MUTED; return
        fi
        VOL=$(pactl get-sink-volume @DEFAULT_SINK@ | grep -oE '[0-9]+%' | head -1)
        VOL_COLOR=$C_TEXT
    else
        VOL=""
    fi
}

read_bat() {
    local bat
    bat=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -1)
    if [[ -z $bat ]]; then BAT=""; return; fi
    local cap status
    cap=$(< "$bat/capacity")
    status=$(< "$bat/status")
    case $status in
        Charging) BAT="${cap}% +"; BAT_COLOR=$C_GREEN ;;
        Full)     BAT="${cap}%";   BAT_COLOR=$C_GREEN ;;
        *)        BAT="${cap}%"
                  if   (( cap <= 15 )); then BAT_COLOR=$C_RED
                  elif (( cap <= 35 )); then BAT_COLOR=$C_YELLOW
                  else                       BAT_COLOR=$C_TEXT
                  fi ;;
    esac
}

# Slow stats: rebuilt on the timer only, cached in $STATS
refresh_stats() {
    read_cpu; read_mem; read_disk; read_net; read_vol; read_bat
    local b out=""
    block b net "NET $NET" "$NET_COLOR";                         out+="$b"
    pct_color "$CPU";  block b cpu  "CPU ${CPU}%"  "$PCT";       out+=",$b"
    pct_color "$MEM";  block b mem  "MEM ${MEM}%"  "$PCT";       out+=",$b"
    pct_color "$DISK"; block b disk "DSK ${DISK}%" "$PCT";       out+=",$b"
    [[ -n $VOL ]] && { block b vol "VOL $VOL" "$VOL_COLOR";      out+=",$b"; }
    [[ -n $BAT ]] && { block b bat "BAT $BAT" "$BAT_COLOR";      out+=",$b"; }
    block b time "$(date '+%a %d %b  %H:%M')" "$C_BLUE";         out+=",$b"
    STATS=$out
}

# Cheap: reads one tiny file, no subprocesses
render() {
    local t="" b
    if [[ -s $TITLE_FILE ]]; then
        IFS= read -r t < "$TITLE_FILE"
        t=${t//[$'\t\r']/ }
        t=${t//\\/\\\\}
        t=${t//\"/\\\"}
        # truncate
        if (( ${#t} > TITLE_MAX )); then t="${t:0:TITLE_MAX}…"; fi
    fi
    if [[ -n $t ]]; then
        block b title "$t" "$C_TEXT"
        printf ',[%s,%s]\n' "$b" "$STATS"
    else
        printf ',[%s]\n' "$STATS"
    fi
}

# ---------- main ----------
printf '{"version":1}\n[\n[]\n'

while :; do
    WOKE=0
    if (( SECONDS - last_full >= INTERVAL )); then
        refresh_stats
        last_full=$SECONDS
    fi
    render

    sleep "$INTERVAL" &
    wait $!
    kill $! 2>/dev/null
done
