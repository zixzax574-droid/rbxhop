#!/data/data/com.termux/files/usr/bin/bash
# place_join.sh: menu, staggered open, tiling and the health supervisor

SELF="$(readlink -f "$0")"
DIR="$(dirname "$SELF")"
# shellcheck source=/dev/null
. "$DIR/place_core.sh"

# ===== terminal safety =====
# Save the terminal mode once and restore it on every exit,
# so a child process can never leave the screen in a broken state.
if [ -t 0 ]; then
	SAVED_TTY="$(stty -g 2>/dev/null)"
	restore_tty() { [ -n "$SAVED_TTY" ] && stty "$SAVED_TTY" 2>/dev/null; }
	trap restore_tty EXIT
	stty sane 2>/dev/null
fi

# Clear the screen with escape codes, not the clear command
cls() {
	printf '\033[H\033[2J'
}

# ===== runtime state =====
NEXT_JOIN_AT=0      # earliest time the next join may be sent
RETILE_NEEDED=0     # set when windows changed and the grid should be redrawn
read -ra PKGS <<< "$PKG"

# Per-slot state kept by the supervisor
# ST: NEED (waiting to join) | JOINING (join sent, verifying) | IN_GAME | GIVEUP
declare -A ST FAILS NEXT_TRY JOIN_TS FLAT CPU_PREV PID_PREV

pkg_count() {
	local a=($PKG)
	echo "${#a[@]}"
}

build_url() {
	local url="roblox://placeId=$PLACE_ID"
	[ -n "$LINK_CODE" ] && url="$url&linkCode=$LINK_CODE"
	echo "$url"
}

# Send the join deep link to one package using the chosen launch mode
join_place() {
	local pkg="$1" url ok=1
	[ -z "$PLACE_ID" ] && { log "ยังไม่ตั้ง Place ID"; return 1; }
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
			log "LAUNCH_MODE ไม่รู้จัก: $LAUNCH_MODE"; return 1 ;;
	esac
	if [ "$ok" -eq 0 ]; then
		log "ส่ง join ไป place $PLACE_ID ผ่าน $pkg ($LAUNCH_MODE)"
		return 0
	fi
	log "ส่ง join ไม่สำเร็จ $pkg ($LAUNCH_MODE)"
	return 1
}

# Redraw the grid for the given packages (skips windows that are not open)
retile_all() {
	bash "$DIR/open_resize.sh" --retile "$@" 2>&1 | grep -v "ไม่เจอ ข้าม"
}

# Seconds to wait before retrying a slot after its n-th failure
cooldown_for() {
	local n=$1 w
	w=$(( COOLDOWN_BASE << (n - 1) ))
	[ "$w" -gt "$COOLDOWN_MAX" ] && w=$COOLDOWN_MAX
	echo "$w"
}

# First state for a slot, based on whether its process is already running
init_pkg() {
	local p=$1 now pid
	now=$(date +%s)
	FAILS[$p]=0; FLAT[$p]=0; CPU_PREV[$p]=""; PID_PREV[$p]=""
	pid="$(pid_of "$p")"
	if [ -n "$pid" ]; then
		# already running: verify it, do not send a join over it
		ST[$p]=JOINING
		JOIN_TS[$p]=$(( now - JOIN_GRACE ))
		PID_PREV[$p]=$pid
		log "$p ทำงานอยู่แล้ว (PID $pid) ตรวจต่อ ไม่ส่ง join ซ้ำ"
	else
		ST[$p]=NEED
		NEXT_TRY[$p]=$now
		log "$p ยังไม่เปิด จะเข้าแมพตามคิว"
	fi
}

# Check one slot: is it alive, and is its CPU moving
check_pkg() {
	local p=$1 now=$2 pid ticks prev delta
	local active=0 measured=0
	pid="$(pid_of "$p")"

	if [ -z "$pid" ]; then
		FLAT[$p]=0; CPU_PREV[$p]=""; PID_PREV[$p]=""
		case "${ST[$p]}" in
			JOINING)
				# a freshly launched app may still be creating its process
				if (( now - ${JOIN_TS[$p]} < JOIN_GRACE )); then return 0; fi
				FAILS[$p]=$(( ${FAILS[$p]:-0} + 1 ))
				log "$p ปิดก่อนเข้าแมพสำเร็จ (ล้มเหลวครั้งที่ ${FAILS[$p]})"
				if [ "${FAILS[$p]}" -ge "$MAX_RETRY" ]; then
					ST[$p]=GIVEUP
					log "GIVEUP $p: ล้มเหลว $MAX_RETRY ครั้ง (กด 4 แล้วเปิดใหม่เพื่อเริ่มนับใหม่)"
				else
					ST[$p]=NEED
					NEXT_TRY[$p]=$(( now + $(cooldown_for "${FAILS[$p]}") ))
				fi ;;
			IN_GAME)
				log "$p ปิดไป จะเข้าแมพใหม่"
				ST[$p]=NEED; NEXT_TRY[$p]=$now ;;
		esac
		return 0
	fi
	
	# a new process appeared: reset counters, and if we were waiting, wait DELAY first
	if [ "${PID_PREV[$p]:-}" != "$pid" ]; then
		PID_PREV[$p]=$pid; CPU_PREV[$p]=""; FLAT[$p]=0
		if [ "${ST[$p]}" = NEED ]; then
			NEXT_TRY[$p]=$(( now + DELAY ))
			log "$p เปิดแล้ว (PID $pid) รอ ${DELAY}s ก่อนส่ง join"
		fi
	fi

	ticks="$(cpu_ticks "$pid")"
	prev="${CPU_PREV[$p]:-}"
	if [ -n "$ticks" ] && [ -n "$prev" ]; then
		measured=1
		delta=$(( ticks - prev ))
		[ "$delta" -ge "$MIN_TICKS" ] && active=1
	fi
	[ -n "$ticks" ] && CPU_PREV[$p]=$ticks

	# while a join is still loading, do not count flat CPU as stuck
	if [ "${ST[$p]}" = JOINING ] && (( now - ${JOIN_TS[$p]} < JOIN_GRACE )); then
		FLAT[$p]=0
		return 0
	fi

	if [ "$measured" -eq 1 ]; then
		if [ "$active" -eq 1 ]; then
			FLAT[$p]=0
		else
			FLAT[$p]=$(( ${FLAT[$p]:-0} + 1 ))
		fi
	fi

	if [ "${ST[$p]}" = JOINING ] && [ "$active" -eq 1 ]; then
		ST[$p]=IN_GAME; FAILS[$p]=0
		log "$p อยู่ในแมพแล้ว (CPU ขยับ)"
	fi

	if { [ "${ST[$p]}" = IN_GAME ] || [ "${ST[$p]}" = JOINING ]; } && [ "${FLAT[$p]:-0}" -ge "$STUCK_CHECKS" ]; then
		recover_stuck "$p" "$pid" "$now"
	fi
}

# Force-stop a stuck slot, schedule a rejoin after cooldown
recover_stuck() {
	local p=$1 pid=$2 now=$3 wait
	log "STUCK $p: CPU ไม่ขยับ ${FLAT[$p]} รอบ รีเซ็ตแอป"
	{
		echo "time $(date '+%H:%M:%S')  pkg $p  pid $pid"
		su -c "dumpsys activity activities | grep -i '$p' | head -40" 2>/dev/null
	} > "$DEBUG_DIR/$p.txt"
	su -c "am force-stop $p" >/dev/null 2>&1
	FLAT[$p]=0; CPU_PREV[$p]=""; PID_PREV[$p]=""
	FAILS[$p]=$(( ${FAILS[$p]:-0} + 1 ))
	if [ "${FAILS[$p]}" -ge "$MAX_RETRY" ]; then
		ST[$p]=GIVEUP
		log "GIVEUP $p: รีเซ็ตแล้วยังค้าง $MAX_RETRY ครั้ง"
		return 0
	fi
	wait=$(cooldown_for "${FAILS[$p]}")
	ST[$p]=NEED
	NEXT_TRY[$p]=$(( now + wait ))
	RETILE_NEEDED=1
	log "$p จะเข้าแมพใหม่ใน ${wait}s (ครั้งที่ ${FAILS[$p]})"
}

# Send one join and start verifying that slot
try_join() {
	local p=$1 now=$2
	if join_place "$p"; then
		ST[$p]=JOINING; JOIN_TS[$p]=$now
		FLAT[$p]=0; CPU_PREV[$p]=""; PID_PREV[$p]=""
	else
		FAILS[$p]=$(( ${FAILS[$p]:-0} + 1 ))
		if [ "${FAILS[$p]}" -ge "$MAX_RETRY" ]; then
			ST[$p]=GIVEUP
			log "GIVEUP $p: ส่ง join ล้มเหลว $MAX_RETRY ครั้ง"
		else
			NEXT_TRY[$p]=$(( now + $(cooldown_for "${FAILS[$p]}") ))
		fi
	fi
	NEXT_JOIN_AT=$(( now + JOIN_SPACING + RANDOM % (JITTER + 1) ))
	RETILE_NEEDED=1
}

# One health pass over all slots, then at most one join
supervise_tick() {
	local now p
	now=$(date +%s)
	for p in "${PKGS[@]}"; do
		if [ -z "${ST[$p]:-}" ]; then init_pkg "$p"; fi
		if [ "${ST[$p]}" = GIVEUP ]; then continue; fi
		check_pkg "$p" "$now"
	done
	if [ "$now" -lt "$NEXT_JOIN_AT" ]; then return 0; fi
	for p in "${PKGS[@]}"; do
		if [ "${ST[$p]}" = NEED ] && [ "$now" -ge "${NEXT_TRY[$p]:-0}" ]; then
			try_join "$p" "$now"
			return 0
		fi
	done
}

# Write the per-slot status file for menu 7
write_status() {
	local i=0 p n t
	{
		echo "อัปเดต $(date '+%H:%M:%S')"
		for p in "${PKGS[@]}"; do
			i=$(( i + 1 ))
			n=${NEXT_TRY[$p]:-0}
			t="-"
			if [ "$n" -gt 0 ]; then t="$(date -d "@$n" '+%H:%M:%S' 2>/dev/null)"; fi
			echo "ช่อง $i  $p  ${ST[$p]:-?}  ล้มเหลว ${FAILS[$p]:-0}  ถึงคิว $t"
		done
	} > "$STATUS_FILE"
}

# ===== background supervisor (menu 4 starts it with --watch) =====
supervisor_main() {
	if ! su -c id 2>/dev/null | grep -q 'uid=0'; then
		log "ไม่ได้สิทธิ์ root (su) auto join ปิดตัวเอง"
		exit 1
	fi
	log "supervisor เริ่ม ช่อง=[$PKG] ตรวจทุก ${CHECK_INTERVAL}s MODE=$LAUNCH_MODE"
	local p
	for p in "${PKGS[@]}"; do init_pkg "$p"; done
	while true; do
		local before="$PKG"
		load_config   # reloads settings and re-scans packages in auto mode
		if [ "$before" != "$PKG" ]; then
			log "รายการจอเปลี่ยนเป็น: $PKG"
			RETILE_NEEDED=1
		fi
		read -ra PKGS <<< "$PKG"
		for p in "${PKGS[@]}"; do
			if [ -z "${ST[$p]:-}" ]; then init_pkg "$p"; fi
		done
		supervise_tick
		write_status
		if [ "$RETILE_NEEDED" -eq 1 ]; then
			RETILE_NEEDED=0
			if [ "${#PKGS[@]}" -ge 2 ]; then
				sleep 20
				retile_all "${#PKGS[@]}" "${PKGS[@]}"
			fi
		fi
		sleep "$CHECK_INTERVAL"
	done
}

# Start the watcher detached from the terminal: no stdin, output to log only
start_watch() {
	if [ -z "$PLACE_ID" ]; then echo "ตั้ง Place ID ก่อน (กด 1)"; return 1; fi
	if watcher_pid >/dev/null; then echo "auto join รันอยู่แล้ว"; return 0; fi
	command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock
	nohup bash "$SELF" --watch </dev/null >>"$LOG_FILE" 2>&1 &
	echo $! > "$PID_FILE"
	echo "เปิด auto join แล้ว PID $!"
}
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
	if watcher_pid >/dev/null; then stop_watch; else start_watch; fi
}

wait_for_window() {
	local p="$1" t
	for t in $(seq 1 30); do
		if su -c "dumpsys activity activities | grep 'Task{' | grep -qF ':$p '" >/dev/null 2>&1; then
			sleep 3
			return 0
		fi
		sleep 1
	done
	log "รอหน้าต่าง $p ไม่เจอ ข้าม"
	return 1
}

# One-time staggered open (menu 3). Refuses while auto join is running.
join_all() {
	if watcher_pid >/dev/null; then echo "auto join ยังเปิดอยู่ กด 4 ปิดก่อน"; return 1; fi
	if [ -z "$PLACE_ID" ]; then echo "ตั้ง Place ID ก่อน (กด 1)"; return 1; fi
	local count=${#PKGS[@]}
	if [ "$count" -eq 0 ]; then echo "ไม่พบ package (กด 2 หรือเช็ค root)"; return 1; fi
	local gap i=0 p
	read -r -p "รอกี่วินาทีต่อจอ (Enter = 60): " gap
	gap="${gap:-60}"
	if ! [[ "$gap" =~ ^[0-9]+$ ]]; then echo "ต้องเป็นตัวเลข"; return 1; fi
	for p in "${PKGS[@]}"; do
		i=$(( i + 1 ))
		log "[$i/$count] เข้าแมพ $p"
		join_place "$p"
		if [ "$count" -ge 2 ]; then
			wait_for_window "$p"
			retile_all "$count" "${PKGS[@]}"
		fi
		if [ "$i" -lt "$count" ]; then
			log "รอ ${gap}s ก่อนจอถัดไป"
			sleep "$gap"
		fi
	done
	if [ "$count" -ge 2 ]; then
		sleep 5
		retile_all "$count" "${PKGS[@]}"
	fi
	log "เสร็จแล้ว"
}

# ===== settings =====
set_place() {
	local id lc
	read -r -p "Place ID (ตัวเลข): " id
	if ! [[ "$id" =~ ^[0-9]+$ ]]; then echo "Place ID ต้องเป็นตัวเลขล้วน"; return 1; fi
	read -r -p "Link Code (เว้นว่างถ้าเป็นแมพสาธารณะ): " lc
	lc="${lc//[ &]/}"
	PLACE_ID="$id"
	LINK_CODE="$lc"
	save_config
	echo "บันทึกแล้ว"
}

# Enter = scan automatically. Or type packages in slot order to use manual mode.
set_pkg() {
	local new arr p found
	read -r -p "Package (Enter = ค้นหาอัตโนมัติ, หรือพิมพ์เองคั่นด้วยเว้นวรรค): " new
	if [ -z "$new" ]; then
		found="$(scan_packages)"
		if [ -z "$found" ]; then
			echo "ค้นหาไม่เจอ ตรวจว่ามี root และติดตั้ง Roblox แล้ว"
			return 1
		fi
		AUTO_PKG=1
		PKG="$found"
	else
		arr=($new)
		if [ "${#arr[@]}" -gt "$MAX_PKGS" ]; then
			echo "รองรับสูงสุด $MAX_PKGS ช่อง ไม่ได้บันทึก"; return 1
		fi
		for p in "${arr[@]}"; do
			if ! [[ "$p" =~ ^[a-zA-Z0-9._]+$ ]]; then
				echo "ชื่อไม่ถูกต้อง: $p ไม่ได้บันทึก"; return 1
			fi
		done
		AUTO_PKG=0
		PKG="${arr[*]}"
	fi
	read -ra PKGS <<< "$PKG"
	save_config
	if [ "$AUTO_PKG" = 1 ]; then
		echo "ค้นหาอัตโนมัติ พบ $(pkg_count) ช่อง: $PKG"
	else
		echo "กำหนดเอง บันทึกแล้ว ($(pkg_count) ช่อง)"
	fi
}

set_mode() {
	echo "1) direct    ปกติ"
	echo "2) root      su ตรง"
	echo "3) monkey    เปิดแอพก่อนแล้วค่อย join"
	echo "4) floating  หน้าต่างลอย (freeform)"
	local m
	read -r -p "เลือกโหมด: " m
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

# Ask for a number in a range, Enter keeps the current value
ask_num() {
	local label="$1" cur="$2" min="$3" max="$4" v
	read -r -p "$label [$cur] (ช่วง $min-$max, Enter = เดิม): " v >&2
	v="${v:-$cur}"
	if [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge "$min" ] && [ "$v" -le "$max" ]; then
		echo "$v"
	else
		echo "$cur"
	fi
}

set_settings() {
	DELAY=$(ask_num "รอหลังหน้าต่างขึ้น (วินาที)" "$DELAY" 0 300)
	CHECK_INTERVAL=$(ask_num "ความถี่ตรวจ (วินาที)" "$CHECK_INTERVAL" 15 600)
	STUCK_CHECKS=$(ask_num "จำนวนรอบ CPU นิ่งก่อนรีเซ็ต" "$STUCK_CHECKS" 2 20)
	JOIN_SPACING=$(ask_num "ระยะห่างระหว่าง join (วินาที)" "$JOIN_SPACING" 10 900)
	JITTER=$(ask_num "สุ่มเพิ่มสูงสุด (วินาที)" "$JITTER" 0 120)
	MAX_RETRY=$(ask_num "ล้มเหลวสูงสุดต่อช่องก่อนหยุด" "$MAX_RETRY" 1 10)
	save_config
	echo "บันทึกแล้ว (มีผลในรอบตรวจถัดไป)"
}

set_mode_placeholder() { :; }

# ===== menu =====
show_log() {
	if [ -s "$LOG_FILE" ]; then tail -n 40 "$LOG_FILE"; else echo "ยังไม่มี log"; fi
}

show_status() {
	if [ -s "$STATUS_FILE" ]; then cat "$STATUS_FILE"; else echo "ยังไม่มีข้อมูล (เปิด auto join ก่อน รอ 1 รอบ)"; fi
}

show_menu() {
	cls
	local mode_txt="กำหนดเอง"
	[ "$AUTO_PKG" = "1" ] && mode_txt="อัตโนมัติ"
	echo "=== rbxhop ==="
	echo "Place ID : ${PLACE_ID:-ยังไม่ตั้ง}"
	echo "Link Code: ${LINK_CODE:-ไม่มี (สาธารณะ)}"
	echo "Mode     : $LAUNCH_MODE"
	echo "รายการ   : $mode_txt ($(pkg_count) จอ)"
	local i=0 p
	for p in $PKG; do
		i=$(( i + 1 ))
		echo "  $i. $p"
	done
	if watcher_pid >/dev/null; then
		echo "Auto join: เปิด (ตรวจทุก ${CHECK_INTERVAL}s)"
	else
		echo "Auto join: ปิด"
	fi
	echo
	echo "1. ตั้ง Place ID / Link Code"
	echo "2. ค้นหา/ตั้งรายการ package (Enter = อัตโนมัติ)"
	echo "3. เปิดทีละจอ + จัดช่อง (ทำตอน auto ปิด)"
	echo "4. เปิด/ปิด auto join"
	echo "5. ดู log"
	echo "6. เลือกโหมดเปิดแอพ"
	echo "7. ดูสถานะแต่ละช่อง"
	echo "8. ตั้งค่า auto join"
	echo "0. ออก"
}


main() {
	while true; do
		show_menu
		local c
		read -r -p "เลือก: " c
		case "$c" in
			1) set_place ;;
			2) set_pkg ;;
			3) join_all ;;
			4) toggle_watch ;;
			5) show_log ;;
			6) set_mode ;;
			7) show_status ;;
			8) set_settings ;;
			0) exit 0 ;;
			*) echo "ไม่รู้จักตัวเลือกนี้" ;;
		esac
		read -r -p "กด Enter..." _
	done
}

# ===== entry =====
load_config
read -ra PKGS <<< "$PKG"
if [ "${1:-}" = "--watch" ]; then
	supervisor_main
else
	main
fi
