#!/data/data/com.termux/files/usr/bin/bash
# install.sh: download rbxhop files and create the rbxhop command

BASE_URL="https://raw.githubusercontent.com/zixzax574-droid/rbxhop/main"
INSTALL_DIR="$HOME/place_join"
BIN_DIR="$HOME/bin"
FILES="place_core.sh place_join.sh open_resize.sh"

# Refuse to run outside Termux
if [ ! -d /data/data/com.termux ]; then
	echo "ติดตั้งได้เฉพาะใน Termux"
	exit 1
fi

# Install curl only if missing
if ! command -v curl >/dev/null 2>&1; then
	pkg install -y curl || { echo "ติดตั้ง curl ไม่สำเร็จ"; exit 1; }
fi

mkdir -p "$INSTALL_DIR" "$BIN_DIR"

# Download each file to a temp name first, so a failed download never leaves a broken file
for f in $FILES; do
	echo "ดาวน์โหลด $f"
	if ! curl -fsSL "$BASE_URL/$f" -o "$INSTALL_DIR/$f.tmp"; then
		rm -f "$INSTALL_DIR/$f.tmp"
		echo "โหลด $f ไม่สำเร็จ ตรวจ username และการเชื่อมต่อ"
		exit 1
	fi
	mv "$INSTALL_DIR/$f.tmp" "$INSTALL_DIR/$f"
done

chmod +x "$INSTALL_DIR/place_join.sh"

# Create the rbxhop command
cat > "$BIN_DIR/rbxhop" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
exec bash "$HOME/place_join/place_join.sh" "$@"
EOF
chmod +x "$BIN_DIR/rbxhop"

# Add ~/bin to PATH once
grep -q 'HOME/bin' "$HOME/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/bin:$PATH"' >> "$HOME/.bashrc"

echo ""
echo "ติดตั้งเสร็จแล้ว"
echo "ปิดแล้วเปิด Termux ใหม่ แล้วพิมพ์ rbxhop เพื่อเปิดเมนู"
