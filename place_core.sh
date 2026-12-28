#!/data/data/com.termux/files/usr/bin/bash
# place_core.sh: config, paths and helpers (sourced by place_join.sh)

CONF_DIR="$HOME/.config/placejoin"
CONF="$CONF_DIR/config"
PID_FILE="$CONF_DIR/watch.pid"
LOG_FILE="$CONF_DIR/watch.log"
mkdir -p "$CONF_DIR"

PLACE_ID=""
LINK_CODE=""
PKG="com.roblox.client"   # one or more packages, separated by spaces
POLL=5
DELAY=25
LAUNCH_MODE="direct"

# Read key=value pairs from the config file
load_config() {
	[ -f "$CONF" ] || return 0
	local k v
	while IFS='=' read -r k v; do
		case "$k" in
			PLACE_ID|LINK_CODE|PKG|POLL|DELAY|LAUNCH_MODE)
				printf -v "$k" '%s' "$v" ;;
		esac
	done < "$CONF"
}

# Write all settings back to the config file
save_config() {
	cat > "$CONF" <<EOF
PLACE_ID=$PLACE_ID
LINK_CODE=$LINK_CODE
PKG=$PKG
POLL=$POLL
DELAY=$DELAY
LAUNCH_MODE=$LAUNCH_MODE
EOF
}

# Print a timestamped line
log() {
	echo "[$(date '+%H:%M:%S')] $*"
}

# Check one package via root (Android hides other apps' processes)
is_running() {
	local pkg="$1"
	su -c "pidof $pkg >/dev/null 2>&1 || ps -A | grep -q $pkg" >/dev/null 2>&1
}

# Print the watcher PID if it is alive, otherwise return 1
watcher_pid() {
	[ -f "$PID_FILE" ] || return 1
	local p
	p="$(cat "$PID_FILE")"
	kill -0 "$p" 2>/dev/null || return 1
	echo "$p"
}
