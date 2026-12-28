#!/data/data/com.termux/files/usr/bin/bash
# open_resize.sh: open N Roblox packages as freeform and tile them to fill the screen
# usage:
#   bash open_resize.sh <count 2-10> <pkg...>        launch and tile
#   bash open_resize.sh --retile <count> <pkg...>    raise already-open windows and re-tile

RETILE=0
if [ "${1:-}" = "--retile" ]; then
	RETILE=1
	shift
fi

COUNT="${1:-}"
[ "$#" -gt 0 ] && shift

if ! [[ "$COUNT" =~ ^[0-9]+$ ]] || [ "$COUNT" -lt 2 ] || [ "$COUNT" -gt 10 ]; then
	echo "จำนวนจอต้องเป็นตัวเลข 2 ถึง 10"
	exit 1
fi

if [ "$#" -lt "$COUNT" ]; then
	echo "ใส่ package ให้ครบ $COUNT ตัว"
	exit 1
fi

# Read screen size from wm, e.g. "720x1280"
SIZE="$(su -c 'wm size' | grep -o '[0-9]*x[0-9]*' | tail -1)"
W="${SIZE%x*}"
H="${SIZE#*x}"

# Choose the column count whose cell shape is closest to the screen shape
SCREEN_RATIO=$(( W * 1000 / H ))
BEST_COLS=1
BEST_DIFF=-1
for cols in $(seq 1 "$COUNT"); do
	rows=$(( (COUNT + cols - 1) / cols ))
	cell_ratio=$(( (W / cols) * 1000 / (H / rows) ))
	diff=$(( cell_ratio - SCREEN_RATIO ))
	[ "$diff" -lt 0 ] && diff=$(( -diff ))
	if [ "$BEST_DIFF" -lt 0 ] || [ "$diff" -lt "$BEST_DIFF" ]; then
		BEST_DIFF=$diff
		BEST_COLS=$cols
	fi
done
COLS=$BEST_COLS
ROWS=$(( (COUNT + COLS - 1) / COLS ))

echo "จอ ${W}x${H} แบ่งเป็น ${COLS} คอลัมน์ x ${ROWS} แถว"

# Compute the rectangle for slot $1 (0-based). Partial last row stretches to full width.
cell_rect() {
	local i=$1 row col n_in_row
	row=$(( i / COLS ))
	col=$(( i % COLS ))
	if [ "$row" -eq $(( ROWS - 1 )) ]; then
		n_in_row=$(( COUNT - row * COLS ))
	else
		n_in_row=$COLS
	fi
	L=$(( col * W / n_in_row ))
	R=$(( (col + 1) * W / n_in_row ))
	T=$(( row * H / ROWS ))
	B=$(( (row + 1) * H / ROWS ))
}

# Print the task id of a package's window, empty if not found
find_task() {
	su -c "dumpsys activity activities | grep 'Task{' | grep -F ':$1 ' | grep -o '#[0-9]*' | head -1 | tr -d '#'"
}

# Bring a package's window to the front in freeform mode
raise_window() {
	su -c "am start --windowingMode 5 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p $1" >/dev/null 2>&1
}

i=0
for PKG in "$@"; do
	[ "$i" -ge "$COUNT" ] && break
	cell_rect "$i"
	TID="$(find_task "$PKG")"

	# Launch mode: open the app if its window is not there yet
	if [ -z "$TID" ] && [ "$RETILE" -eq 0 ]; then
		raise_window "$PKG"
		for t in $(seq 1 30); do
			TID="$(find_task "$PKG")"
			[ -n "$TID" ] && break
			sleep 1
		done
	fi

	if [ -z "$TID" ]; then
		echo "หา task ของ $PKG ไม่เจอ ข้าม"
	else
		# Retile mode: raise the window first so it is not hidden behind Termux
		if [ "$RETILE" -eq 1 ]; then
			raise_window "$PKG"
			sleep 1
		fi
		sleep 2
		su -c "am task resize $TID $L $T $R $B"
		echo "$PKG (task $TID) -> $L,$T,$R,$B"
	fi
	i=$(( i + 1 ))
done

echo "เสร็จแล้ว"
