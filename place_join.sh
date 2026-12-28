#!/data/data/com.termux/files/usr/bin/bash
# place_join.sh: join actions, background watcher and menu

SELF="$(readlink -f "$0")"
DIR="$(dirname "$SELF")"
# shellcheck source=/dev/null
. "$DIR/place_core.sh"

# Build the deep link from PLACE_ID and LINK_CODE
build_url() {
	local url="roblox://placeId=$PLACE_ID"
	[ -n "$LINK_CODE" ] && url="$url&linkCode=$LINK_CODE"
	echo "$url"
}

# Send the join request to one package (default: first in PKG)
join_place() {
	[ -z "$PLACE_ID" ] && { echo "ยังไม่ตั้ง Place ID"; return 1; }
	local pkg="${1:-${PKG%% *}}"
	local url ok=1
	url="$(build_url)"

	case "$LAUNCH_MODE" in
		direct)
			am start -a android.intent.action.VIEW -d "$url" -p "$pkg" >/dev/null 2>&1 && ok=0 ;;
		root)
			su -c "am start -a android.intent.action.VIEW -d '$url' -p $pkg" >/dev/null 2>&1 && ok=0 ;;
		monkey)
			su -c "monkey -p $pkg -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1
			sleep 5
			su -c "am start -a android.intent.action.VIEW -d '$url' -p $pkg" >/dev/null 2>&1 && ok=0 ;;
		floating)
			su -c "am start --windowingMode 5 -a android.intent.action.VIEW -d '$url' -p $pkg" >/dev/null 2>&1 && ok=0 ;;
		*)
			echo "LAUNCH_MODE ไม่รู้จัก: $LAUNCH_MODE"; return 1 ;;
	esac

	if [ "$ok" -eq 0 ]; then
		log "ส่ง join ไป place $PLACE_ID ผ่าน $pkg ($LAUNCH_MODE)"
		return 0
	fi
	log "ส่ง join ไม่สำเร็จ $pkg ($LAUNCH_MODE)"
	return 1
}

# Watch every package in PKG and join each one when it starts fresh
watch_loop() {
	log "watcher เริ่ม PKG=[$PKG] POLL=${POLL}s DELAY=${DELAY}s MODE=$LAUNCH_MODE"
	local p
	declare -A seen
	for p in $PKG; do
		seen[$p]=0
		is_running "$p" && seen[$p]=1
	done

	while true; do
		load_config   # pick up config changes made in the menu
		for p in $PKG; do
			if is_running "$p"; then
				if [ "${seen[$p]:-0}" -eq 0 ]; then
					log "พบ $p เปิดใหม่ รอ ${DELAY}s ให้โหลด"
					sleep "$DELAY"
					is_running "$p" && join_place "$p"
					seen[$p]=1
				fi
			else
				seen[$p]=0
			fi
		done
		sleep "$POLL"
	done
}

# Start the background watcher with nohup
start_watch() {
	[ -z "$PLACE_ID" ] && { echo "ตั้ง Place ID ก่อน"; return 1; }
	if watcher_pid >/dev/null; then
		echo "auto join รันอยู่แล้ว"
		return 0
	fi
	command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock
	nohup bash "$SELF" --watch >> "$LOG_FILE" 2>&1 &
	echo $! > "$PID_FILE"
	echo "เปิด auto join แล้ว PID $!"
}

# Stop the background watcher
stop_watch() {
	local p
	if p="$(watcher_pid)"; then
		kill "$p" && echo "หยุด auto join PID $p"
	else
		echo "auto join ไม่ได้รันอยู่"
	fi
	rm -f "$PID_FILE"
	command -v termux-wake-unlock >/dev/null 2>&1 && termux-wake-unlock
}

toggle_watch() {
	if watcher_pid >/dev/null; then
		stop_watch
	else
		start_watch
	fi
}

set_place() {
	local id lc
	read -rp "Place ID (ตัวเลข): " id
	if ! [[ "$id" =~ ^[0-9]+$ ]]; then
		echo "Place ID ต้องเป็นตัวเลขล้วน"
		return 1
	fi
	read -rp "Link Code (เว้นว่างถ้าเป็นแมพสาธารณะ): " lc
	lc="${lc//[ &]/}"
	PLACE_ID="$id"
	LINK_CODE="$lc"
	save_config
	echo "บันทึกแล้ว"
}
set_pkg() {
	local p
	read -rp "Package (หลายตัวคั่นด้วยเว้นวรรค, เว้นว่าง = com.roblox.client): " p
	PKG="${p:-com.roblox.client}"
	save_config
	echo "บันทึกแล้ว"
}

set_mode() {
	echo "1) direct    ปกติ"
	echo "2) root      su ตรง"
	echo "3) monkey    เปิดแอพก่อนแล้วค่อย join"
	echo "4) floating  หน้าต่างลอย (freeform)"
	local m
	read -rp "เลือกโหมด: " m
	case "$m" in
		1) LAUNCH_MODE="direct" ;;
		2) LAUNCH_MODE="root" ;;
		3) LAUNCH_MODE="monkey" ;;
		4) LAUNCH_MODE="floating" ;;
		*) echo "ไม่รู้จักโหมดนี้"; return 1 ;;
	esac
	save_config
	echo "ตั้งโหมดเป็น $LAUNCH_MODE แล้ว"
}

show_log() {
	if [ -s "$LOG_FILE" ]; then
		tail -n 40 "$LOG_FILE"
	else
		echo "ยังไม่มี log"
	fi
}

show_menu() {
	clear
	echo "=== Place Join ==="
	echo "Place ID : ${PLACE_ID:-ยังไม่ตั้ง}"
	echo "Link Code: ${LINK_CODE:-ไม่มี (สาธารณะ)}"
	echo "Package  : $PKG"
	echo "Mode     : $LAUNCH_MODE"
	if p="$(watcher_pid)"; then
		echo "Auto join: เปิด (PID $p)"
	else
		echo "Auto join: ปิด"
	fi
	echo
	echo "1. ตั้ง Place ID / Link Code"
	echo "2. ตั้ง package ของ Roblox (หลายตัวได้)"
	echo "3. เข้าแมพตอนนี้ (ตัวแรกในรายการ)"
	echo "4. เปิด/ปิด auto join"
	echo "5. ดู log"
	echo "6. เลือกโหมดเปิดแอพ"
	echo "0. ออก"
}

main() {
	while true; do
		show_menu
		local c
		read -rp "เลือก: " c
		case "$c" in
			1) set_place ;;
			2) set_pkg ;;
			3) join_place ;;
			4) toggle_watch ;;
			5) show_log ;;
			6) set_mode ;;
			0) exit 0 ;;
			*) echo "ไม่รู้จักตัวเลือกนี้" ;;
		esac
		read -rp "กด Enter..." _
	done
}

# ===== entry =====
load_config
if [ "${1:-}" = "--watch" ]; then
	watch_loop
else
	main
fi
