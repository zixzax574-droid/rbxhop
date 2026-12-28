#!/data/data/com.termux/files/usr/bin/bash
# place_join.sh: join actions, staggered tiling, background watcher and menu

SELF="$(readlink -f "$0")"
DIR="$(dirname "$SELF")"
# shellcheck source=/dev/null
. "$DIR/place_core.sh"

JOIN_GAP=60     # default seconds to wait before opening the next window
MAX_PKGS=10     # maximum windows supported

# Count packages in PKG (space separated)
pkg_count() {
	local arr=($PKG)
	echo "${#arr[@]}"
}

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

# Re-tile every package that currently has a window (skips the rest quietly)
retile_all() {
	bash "$DIR/open_resize.sh" --retile "$@" 2>&1 | grep -v "ไม่เจอ ข้าม"
}

# Wait until a package's window exists, then let it settle
wait_for_window() {
	local p="$1" t
	for t in $(seq 1 30); do
		if su -c "dumpsys activity activities | grep 'Task{' | grep -qF ':$p '" >/dev/null 2>&1; then
			sleep 3
			return 0
		fi
		sleep 1
	done
	log "รอหน้าต่าง $p ไม่เจอ (30 วินาที) ข้าม"
	return 1
}

# Open one package at a time: join it, tile what is open, wait, then the next
join_all() {
	if [ -z "$PLACE_ID" ]; then
		echo "ตั้ง Place ID ก่อน (กด 1)"
		return 1
	fi
	local pkgs=($PKG)
	local count=${#pkgs[@]}
	if [ "$count" -eq 0 ]; then
		echo "ยังไม่มี package (กด 2)"
		return 1
	fi
	if [ "$count" -gt "$MAX_PKGS" ]; then
		echo "รองรับสูงสุด $MAX_PKGS จอ ตอนนี้ตั้งไว้ $count"
		return 1
	fi

	if watcher_pid >/dev/null; then
		echo "auto join ยังเปิดอยู่ กด 4 ปิดก่อน เพื่อไม่ให้เข้าแมพซ้ำ"
		return 1
	fi

	local gap
	read -rp "รอกี่วินาทีต่อจอ (Enter = $JOIN_GAP): " gap
	gap="${gap:-$JOIN_GAP}"
	if ! [[ "$gap" =~ ^[0-9]+$ ]]; then
		echo "ต้องเป็นตัวเลข"
		return 1
	fi

	local i=0 p
	for p in "${pkgs[@]}"; do
		i=$(( i + 1 ))
		log "[$i/$count] เปิดและเข้าแมพ $p"
		join_place "$p"
		if [ "$count" -ge 2 ]; then
			wait_for_window "$p"
			retile_all "$count" "${pkgs[@]}"
		fi
		if [ "$i" -lt "$count" ]; then
			log "รอ ${gap}s ก่อนเปิดจอถัดไป"
			sleep "$gap"
		fi
	done

	if [ "$count" -ge 2 ]; then
		sleep 5
		log "จัดตารางให้ครบทุกจอ"
		retile_all "$count" "${pkgs[@]}"
	fi
	log "เสร็จแล้ว ทุกจอเข้าแมพ"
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
	local p arr
	read -rp "Package (หลายตัวคั่นด้วยเว้นวรรค, เว้นว่าง = com.roblox.client): " p
	local new="${p:-com.roblox.client}"
	arr=($new)
	if [ "${#arr[@]}" -gt "$MAX_PKGS" ]; then
		echo "รองรับสูงสุด $MAX_PKGS ตัว ตั้งไว้ ${#arr[@]} ตัว ไม่ได้บันทึก"
		return 1
	fi
	PKG="$new"
	save_config
	echo "บันทึกแล้ว ($(pkg_count) ตัว)"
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
	echo "Count    : $(pkg_count) จอ"
	echo "Mode     : $LAUNCH_MODE"
	if p="$(watcher_pid)"; then
		echo "Auto join: เปิด (PID $p)"
	else
		echo "Auto join: ปิด"
	fi
	echo
	echo "1. ตั้ง Place ID / Link Code"
	echo "2. ตั้ง package ของ Roblox (หลายตัวได้ สูงสุด $MAX_PKGS)"
	echo "3. เปิดทีละจอ เข้าแมพ จัดตาราง (รอระหว่างจอได้)"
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
			3) join_all ;;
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
