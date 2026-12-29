#!/data/data/com.termux/files/usr/bin/bash
# place_core.sh: config, package discovery and shared helpers (sourced by place_join.sh)

CONF_DIR="$HOME/.config/placejoin"
CONF="$CONF_DIR/config"
PID_FILE="$CONF_DIR/watch.pid"
LOG_FILE="$CONF_DIR/watch.log"
STATUS_FILE="$CONF_DIR/status"
DEBUG_DIR="$CONF_DIR/debug"
mkdir -p "$CONF_DIR" "$DEBUG_DIR"
su() { command su "$@" </dev/null; }
export -f su
# user settings, saved to the config file
PLACE_ID=""
LINK_CODE=""
AUTO_PKG=1                # 1 = find Roblox packages automatically, 0 = use PKG as typed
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
MAX_PKGS=10               # maximum slots supported

# fixed: CPU ticks per check below this count as flat (1 tick = 10ms)
MIN_TICKS=20

# Find installed Roblox packages (needs root). Main client first, then the rest sorted.
scan_packages() {
	local list
	list="$(su -c "pm list packages" 2>/dev/null | sed -n 's/^package://p' | grep -E '^com\.roblox\.' | sort -u)"
	{
		printf '%s\n' "$list" | grep -x 'com.roblox.client'
		printf '%s\n' "$list" | grep -vx 'com.roblox.client'
	} | grep -v '^$' | head -n "$MAX_PKGS" | paste -sd ' ' -
}

# In auto mode, replace PKG with the scan result (keeps the old value if the scan finds nothing)
refresh_auto() {
	[ "$AUTO_PKG" = "1" ] || return 0
	local found
	found="$(scan_packages)"
	[ -n "$found" ] && PKG="$found"
}

# Read key=value pairs from the config file, ignoring bad values
load_config() {
	if [ -f "$CONF" ]; then
		local k v
		while IFS='=' read -r k v; do
			case "$k" in
				PLACE_ID|LINK_CODE|PKG|LAUNCH_MODE)
					printf -v "$k" '%s' "$v" ;;
				AUTO_PKG|DELAY|CHECK_INTERVAL|STUCK_CHECKS|JOIN_GRACE|JOIN_SPACING|JITTER|MAX_RETRY|COOLDOWN_BASE|COOLDOWN_MAX)
					[[ "$v" =~ ^[0-9]+$ ]] && printf -v "$k" '%s' "$v" ;;
			esac
		done < "$CONF"
	fi
	refresh_auto
}

# Write all settings back to the config file
save_config() {
	cat > "$CONF" <<EOF
PLACE_ID=$PLACE_ID
LINK_CODE=$LINK_CODE
AUTO_PKG=$AUTO_PKG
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
