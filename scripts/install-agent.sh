#!/usr/bin/env bash
# Installer Hybrid Agent untuk server parkir lokal (Ubuntu 24.04).
#   sudo bash install-agent.sh                 pasang, atau perbarui tanpa mengubah pairing
#   sudo bash install-agent.sh --code KODE     pasang tanpa pertanyaan; bila sudah terhubung, menambahkan akun pembuat kode
#   sudo bash install-agent.sh --app-url http://127.0.0.1:3005   bila Hybrid Parking tidak memakai port 3000-3003
#   sudo bash install-agent.sh --uninstall     hapus agent (data pairing tetap disimpan; tambah --purge untuk menghapusnya)
# Hanya memakai /opt/hybrid-agent, /etc/hybrid-agent, /var/lib/hybrid-agent, /usr/local/bin/hybrid-agent dan service hybrid-agent.
# Hybrid Parking, database, PM2 dan Node.js yang sudah ada tidak diubah.
set -euo pipefail
CENTRAL_URL="https://command.hybridsys.id"
RELEASE_KEY="MCowBQYDK2VwAyEAq9UBjGqmuwlFu2R0171fEmfEm59kNsM0DAXCSA/no7k="

HOME_DIR=/opt/hybrid-agent; CONF_DIR=/etc/hybrid-agent; STATE_DIR=/var/lib/hybrid-agent
BIN=/usr/local/bin/hybrid-agent; UNIT=/etc/systemd/system/hybrid-agent.service; SVC=hybrid-agent; NODE_MIN=24
CODE="${HYBRID_AGENT_CODE:-}"; APP_URL=""; UNINSTALL=0; PURGE=0
say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '    \033[32mOK\033[0m %s\n' "$*"; }
die()  { printf '\n\033[1;31mGAGAL:\033[0m %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --code) [ $# -ge 2 ] || die "--code butuh nilai"; CODE="$2"; shift 2 ;;
    --app-url) [[ "${2:-}" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?$ ]] || die "--app-url harus seperti http://127.0.0.1:3000"; APP_URL="$2"; shift 2 ;;
    --uninstall) UNINSTALL=1; shift ;;
    --purge) PURGE=1; shift ;;
    *) die "Pilihan tidak dikenal: $1" ;;
  esac
done
[ "$(id -u)" -eq 0 ] || die "Jalankan dengan sudo."

if [ "$UNINSTALL" -eq 1 ]; then
  say "Menghapus Hybrid Agent"
  systemctl disable --now "$SVC" >/dev/null 2>&1 || true
  rm -f "$UNIT" "$BIN"; systemctl daemon-reload
  [ -f "$HOME_DIR/.hybrid-agent" ] && rm -rf "$HOME_DIR"
  if [ "$PURGE" -eq 1 ]; then rm -rf "$STATE_DIR" "$CONF_DIR"; ok "Agent dan data pairing dihapus. Cabut juga server ini di HYBRID COMMAND."
  else ok "Agent dihapus. Data pairing tetap ada di $STATE_DIR"; fi
  exit 0
fi

say "Memeriksa sistem"
[ -r /etc/os-release ] || die "Sistem operasi tidak dikenal."
OS_ID="$(. /etc/os-release; echo "${ID:-}")"; OS_VER="$(. /etc/os-release; echo "${VERSION_ID:-0}")"
[ "$OS_ID" = ubuntu ] && [ "${OS_VER%%.*}" -ge 22 ] || die "Butuh Ubuntu 22.04 atau lebih baru (disarankan 24.04). Ditemukan: $OS_ID $OS_VER"
for tool in systemctl curl tar runuser useradd; do command -v "$tool" >/dev/null || die "Perintah $tool tidak ada."; done
ok "Ubuntu $OS_VER"
[ ! -e "$HOME_DIR" ] || [ -f "$HOME_DIR/.hybrid-agent" ] || die "$HOME_DIR sudah ada dan bukan milik Hybrid Agent. Tidak ditimpa."

node_ok() { [ -x "$1" ] && [ "$("$1" -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)" -ge "$NODE_MIN" ]; }
NODE=""
# Node.js milik pengguna yang menjalankan sudo (nvm) ikut dicari.
for candidate in "${HYBRID_AGENT_NODE:-}" "$(command -v node || true)" /usr/bin/node /usr/local/bin/node "$HOME_DIR/node" ${SUDO_USER:+$(ls -1d "$(getent passwd "$SUDO_USER" | cut -d: -f6)"/.nvm/versions/node/*/bin/node 2>/dev/null | sort -rV || true)}; do
  [ -n "$candidate" ] && node_ok "$candidate" && { NODE="$(readlink -f "$candidate")"; break; }
done
[ -n "$NODE" ] || die "Node.js $NODE_MIN atau lebih baru tidak ditemukan. Pasang dulu, atau tunjuk lokasinya: sudo HYBRID_AGENT_NODE=/path/ke/node bash install-agent.sh"
ok "Node.js $("$NODE" -v) di $NODE"

say "Mengunduh Hybrid Agent dari $CENTRAL_URL"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fetch() { curl -fsS --max-time 120 --proto '=https,http' --max-redirs 0 -o "$2" "$CENTRAL_URL/downloads/agent/$1" || die "Tidak bisa mengunduh $1. Periksa koneksi internet server ini."; }
fetch manifest.json "$TMP/manifest.json"
VERSION="$(RELEASE_KEY="$RELEASE_KEY" "$NODE" - "$TMP/manifest.json" <<'JS'
const { createPublicKey, verify } = require('node:crypto');
const manifest = JSON.parse(require('node:fs').readFileSync(process.argv[2], 'utf8'));
const key = createPublicKey({ key: Buffer.from(process.env.RELEASE_KEY, 'base64'), format: 'der', type: 'spki' });
if (!/^\d+\.\d+\.\d+$/.test(manifest.version) || !/^[0-9a-f]{64}$/.test(manifest.sha256)) process.exit(1);
if (!verify(null, Buffer.from(`hybrid-agent\n${manifest.version}\n${manifest.sha256}\n`), key, Buffer.from(manifest.signature, 'base64'))) process.exit(1);
console.log(`${manifest.version} ${manifest.sha256}`);
JS
)" || die "Tanda tangan rilis tidak sah. Instalasi dihentikan."
SHA="${VERSION#* }"; VERSION="${VERSION% *}"
fetch "hybrid-agent-$VERSION.tar.gz" "$TMP/agent.tar.gz"
echo "$SHA  $TMP/agent.tar.gz" | sha256sum -c --status || die "Checksum rilis tidak cocok. Instalasi dihentikan."
ok "Versi $VERSION, tanda tangan dan checksum sah"

say "Memasang"
id -u "$SVC" >/dev/null 2>&1 || useradd --system --home-dir "$STATE_DIR" --no-create-home --shell /usr/sbin/nologin "$SVC"
install -d -m 755 -o "$SVC" -g "$SVC" "$HOME_DIR" "$HOME_DIR/releases"
install -d -m 755 "$CONF_DIR"
install -d -m 700 -o "$SVC" -g "$SVC" "$STATE_DIR"
touch "$HOME_DIR/.hybrid-agent"
# Node.js di folder home tidak bisa dibaca service, jadi binernya disalin khusus untuk agent.
if ! runuser -u "$SVC" -- "$NODE" -e '' >/dev/null 2>&1; then
  [ "$NODE" = "$HOME_DIR/node" ] || install -m 755 "$NODE" "$HOME_DIR/node.baru"
  [ ! -f "$HOME_DIR/node.baru" ] || mv -f "$HOME_DIR/node.baru" "$HOME_DIR/node"
  NODE="$HOME_DIR/node"; ok "Node.js disalin ke $NODE"
fi
NEW="$HOME_DIR/releases/.$VERSION.tmp"; rm -rf "$NEW"; mkdir -p "$NEW"
tar -xzf "$TMP/agent.tar.gz" -C "$NEW" --no-same-owner
[ "$("$NODE" "$NEW/bin/hybrid-agent.js" self-test)" = "hybrid-agent $VERSION siap" ] || die "Uji mandiri agent gagal."
rm -rf "${HOME_DIR:?}/releases/$VERSION"; mv "$NEW" "$HOME_DIR/releases/$VERSION"
ln -sfn "releases/$VERSION" "$HOME_DIR/current.baru"; mv -Tf "$HOME_DIR/current.baru" "$HOME_DIR/current"
chown -R "$SVC:$SVC" "$HOME_DIR/releases"; chown -h "$SVC:$SVC" "$HOME_DIR/current"
# Alamat aplikasi parkir dari pemasangan sebelumnya dipertahankan.
[ -n "$APP_URL" ] || [ ! -f "$CONF_DIR/config.json" ] || APP_URL="$(sed -n 's/.*"appUrl": *"\([^"]*\)".*/\1/p' "$CONF_DIR/config.json")"
printf '{ "centralUrl": "%s"%s }\n' "$CENTRAL_URL" "${APP_URL:+, \"appUrl\": \"$APP_URL\"}" > "$CONF_DIR/config.json"; chmod 644 "$CONF_DIR/config.json"
cat > "$BIN" <<WRAP
#!/usr/bin/env bash
[ "\$(id -u)" -eq 0 ] || { echo "Jalankan dengan sudo." >&2; exit 1; }
[ "\${1:-}" = logs ] && exec journalctl -u $SVC -n 100 -f
cd / && exec runuser -u $SVC -- "$NODE" "$HOME_DIR/current/bin/hybrid-agent.js" "\$@"
WRAP
chmod 755 "$BIN"
cat > "$UNIT" <<UNITFILE
[Unit]
Description=Hybrid Agent (penghubung server parkir dengan HYBRID COMMAND)
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0

[Service]
User=$SVC
Group=$SVC
ExecStart="$NODE" $HOME_DIR/current/bin/hybrid-agent.js run
Environment=NODE_ENV=production
Restart=always
RestartSec=5
TimeoutStopSec=15
# Aplikasi parkir selalu didahulukan.
Nice=10
CPUWeight=20
IOSchedulingClass=idle
MemoryMax=300M
NoNewPrivileges=yes
ProtectSystem=strict
# Hanya baca: ukuran disk /home perlu terlihat. Isi folder pengguna tetap dijaga izin file biasa.
ProtectHome=read-only
PrivateTmp=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
ReadWritePaths=$HOME_DIR $STATE_DIR
# Status koneksi untuk dibaca aplikasi Hybrid Parking, tanpa kredensial.
RuntimeDirectory=hybrid-agent

[Install]
WantedBy=multi-user.target
UNITFILE
systemctl daemon-reload
ok "Agent $VERSION terpasang"

if [ -f "$STATE_DIR/credential.json" ] && ! grep -q '"revoked": *true' "$STATE_DIR/credential.json"; then
  ok "Pairing lama dipakai"; ADD_ACCOUNT="$CODE"
else
  say "Pairing"
  if [ -z "$CODE" ]; then
    [ -r /dev/tty ] || die "Tidak ada terminal untuk memasukkan kode. Pakai: --code KODE"
    read -r -p "    Kode pairing dari HYBRID COMMAND: " CODE < /dev/tty
  fi
  "$BIN" pair --code "$CODE" || die "Agent sudah terpasang tetapi belum dipasangkan. Buat kode baru, lalu jalankan installer ini lagi."
fi

ADD_ACCOUNT="${ADD_ACCOUNT:-}"
say "Menjalankan service"
systemctl enable "$SVC" >/dev/null 2>&1
systemctl restart "$SVC"
for _ in $(seq 1 10); do
  if systemctl is-active --quiet "$SVC" && "$BIN" status >"$TMP/status" 2>&1; then
    sed 's/^/    /' "$TMP/status"
    if [ -n "$ADD_ACCOUNT" ]; then say "Menambahkan akun"; "$BIN" link --code "$ADD_ACCOUNT" || die "Akun belum ditambahkan. Server tetap terhubung seperti sebelumnya."; fi
    printf '\n\033[1;32mSelesai.\033[0m Server ini terhubung ke HYBRID COMMAND dan menyala otomatis saat boot.\n'
    echo "Perintah: sudo hybrid-agent status | sudo hybrid-agent logs"; exit 0
  fi
  sleep 2
done
cat "$TMP/status" >&2 || true
die "Service belum sehat. Lihat: sudo hybrid-agent logs"
