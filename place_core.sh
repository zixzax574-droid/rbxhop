#!/data/data/com.termux/files/usr/bin/bash
# place_core.sh: config, paths and shared helpers (sourced by place_join.sh)

CONF_DIR="$HOME/.config/placejoin"
CONF="$CONF_DIR/config"
PID_FILE="$CONF_DIR/watch.pid"
LOG_FILE="$CONF_DIR/watch.log"
STATUS_FILE="$CONF_DIR/status"
DEBUG_DIR="$CONF_DIR/debug"
mkdir -p "$CONF_DIR" "$DEBUG_DIR"

# user settings, saved to the config file
PLACE_ID=""
LINK_CODE=""
PKG="com.roblox.client"   # slot order: first package = slot 1
LAUNCH_MODE="direct"      # direct | root | monkey | floating
DELAY=25                  # seconds after a window appears before its join is sent
CHECK_INTERVAL=60         # seconds between health checks
STUCK_CHECKS=4            # flat-CPU checks in a row before a window counts as stuck
JOIN_GRACE=180            # seconds after a join before stuck checks start
JOIN_SPACING=60           # minimum seconds between two joins
JITTER=10                 # random 0..JITTER seconds added to JOIN_SPACING
MAX_RETRY=5               # failed recoveries per slot before giving up
COOLDOWN_BASE=120         # first wait after a failure, doubles each time
COOLDOWN_MAX=900          # upper limit for that wait

# fixed: CPU ticks per check below this count as flat (1 tick = 10ms)
MIN_TICKS=20

# Read key=value pairs from the config file, ignoring bad numbers
load_config() {
	[ -f "$CONF" ] || return 0
	local k v
	while IFS='=' read -r k v; do
		case "$k" in
			PLACE_ID|LINK_CODE|PKG|LAUNCH_MODE)
				printf -v "$k" '%s' "$v" ;;
			DELAY|CHECK_INTERVAL|STUCK_CHECKS|JOIN_GRACE|JOIN_SPACING|JITTER|MAX_RETRY|COOLDOWN_BASE|COOLDOWN_MAX)
				[[ "$v" =~ ^[0-9]+$ ]] && printf -v "$k" '%s' "$v" ;;
		esac
	done < "$CONF"
}

# Write all settings back to the config file
save_config() {
	cat > "$CONF" <<EOF
PLACE_ID=$PLACE_ID
LINK_CODE=$LINK_CODE
PKG=$PKG
LAUNCH_MODE=$LAUNCH_MODE
DELAY=$DELAY
CHECK_INTERVAL=$CHECK_INTERVAL
STUCK_CHECKS=$STUCK_CHECKS
JOIN_GRACE=$JOIN_GRACE
JOIN_SPACING=$JOIN_SPACING
JITTER=$JITTER
MAX_RETRY=$MAX_RETRY
COOLDOWN_BASE=$COOLDOWN_BASE
COOLDOWN_MAX=$COOLDOWN_MAX
EOF
}

# Print a timestamped line
log() {
	echo "[$(date '+%H:%M:%S')] $*"
}

# PID of a package's main process, empty if not running (needs root)
pid_of() {
	su -c "pidof $1" 2>/dev/null | awk '{print $1}'
}

# Total CPU ticks (utime + stime) of a process, empty if unreadable
cpu_ticks() {
	su -c "cat /proc/$1/stat" 2>/dev/null | sed 's/.*) //' | awk '{print $12+$13}'
}

# Print the watcher PID if it is alive, otherwise return 1
watcher_pid() {
	[ -f "$PID_FILE" ] || return 1
	local p
	p="$(cat "$PID_FILE")"
	kill -0 "$p" 2>/dev/null || return 1
	echo "$p"
}
