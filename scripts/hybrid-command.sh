#!/usr/bin/env bash
# Menghubungkan server ini ke HYBRID COMMAND (menu profil → HYBRID COMMAND, khusus Owner).
#
# setup.sh memasang salinan skrip ini ke /usr/local/sbin/<nama>-hybrid-command (milik root) dengan nilai di bawah sudah
# terisi, plus aturan sudoers yang hanya mengizinkan file itu tanpa argumen. Aplikasi memanggilnya lewat `sudo -n` dan
# mengirim kode pairing lewat stdin, jadi kode tidak terlihat di daftar proses dan tidak tercatat di log sudo.
# Skrip pemasang (scripts/install-agent.sh) juga disalin ke folder milik root: user aplikasi tidak bisa mengganti kode yang
# berjalan sebagai root maupun alamat pusatnya. Program Hybrid Agent yang diunduh wajib bertanda tangan sah.
#
# Status untuk aplikasi: /var/lib/<nama>-hybrid-command/status.json · log: /var/log/<nama>/hybrid-command.log
# Koneksi setelah terhubung dibaca aplikasi dari /run/hybrid-agent/status.json (ditulis Hybrid Agent, tanpa kredensial).
set -uo pipefail

NAMA='@@NAMA@@'
ALAMAT='@@ALAMAT@@'
NODE='@@NODE@@'
PEMASANG='@@PEMASANG@@'

# Seluruh isi di dalam fungsi: file ini aman ditimpa setup.sh saat sedang berjalan.
main() {
  [ "$(id -u)" -eq 0 ] || { echo "Butuh hak administrator."; return 1; }
  [[ "$NAMA" =~ ^[a-z0-9-]{1,40}$ ]] && [ -f "$PEMASANG" ] || { echo "Belum dipasang dengan benar. Jalankan: sudo bash setup.sh --yes"; return 1; }
  local self; self="$(readlink -f "${BASH_SOURCE[0]}")"
  STATE="/var/lib/$NAMA-hybrid-command"; RAHASIA="$STATE/rahasia"; LOGDIR="/var/log/$NAMA"; LOG="$LOGDIR/hybrid-command.log"
  install -d -m 755 "$STATE"; install -d -m 700 "$RAHASIA"; [ -d "$LOGDIR" ] || install -d -m 750 "$LOGDIR"

  case "$#:${1:-}" in
    0:)
      # Tahap 1 (dipanggil aplikasi lewat sudo): simpan kode, jalankan di unit systemd tersendiri, langsung kembali.
      local kode=""
      IFS= read -r -t 10 -n 40 kode || [ -n "$kode" ] || { echo "Kode pairing kosong."; return 2; }
      kode="$(printf '%s' "$kode" | tr -d '[:space:]-' | tr '[:lower:]' '[:upper:]')"
      [[ "$kode" =~ ^[A-Z0-9]{12}$ ]] || { echo "Format kode pairing salah."; return 2; }
      exec 9>"$STATE/kunci"
      flock -n 9 || { echo "Penghubungan sedang berjalan."; return 3; }
      (umask 077; printf '%s' "${kode:0:4}-${kode:4:4}-${kode:8:4}" >"$RAHASIA/kode")
      status antre "Menyiapkan..."
      exec 9>&-
      if command -v systemd-run >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemd-run --quiet --collect --unit="$NAMA-hybrid-command-$(date +%s)" /bin/bash "$self" --jalan \
          || { rm -f "$RAHASIA/kode"; status gagal "Proses di server tidak bisa dijalankan."; return 1; }
      else setsid -f /bin/bash "$self" --jalan </dev/null >/dev/null 2>&1; fi
      return 0 ;;
    1:--jalan) jalan ;;
    *) echo "Tanpa argumen. Kode pairing dibaca dari stdin."; return 1 ;;
  esac
}

# Tahap 2: memasang atau memperbarui Hybrid Agent lalu pairing. Server yang sudah terhubung: menambahkan akun pembuat kode.
jalan() {
  exec 9>"$STATE/kunci"
  flock -n 9 || return 3
  local kode; kode="$(cat "$RAHASIA/kode" 2>/dev/null)"; rm -f "$RAHASIA/kode"
  [ -n "$kode" ] || return 1
  [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 1048576 ] && mv -f "$LOG" "$LOG.1"
  touch "$LOG"; chmod 640 "$LOG"
  printf '===== %s Hubungkan ke HYBRID COMMAND =====\n' "$(date '+%F %T')" >>"$LOG"
  status pasang "Memasang Hybrid Agent..."

  local hasil baris rc
  hasil="$(mktemp "$RAHASIA/hasil.XXXXXX")"
  # Kode lewat environment, bukan argumen. Warna dibuang agar pesan bisa dibaca aplikasi.
  HYBRID_AGENT_CODE="$kode" HYBRID_AGENT_NODE="$NODE" timeout 600 bash "$PEMASANG" ${ALAMAT:+--app-url "$ALAMAT"} </dev/null 2>&1 9>&- \
    | sed -u 's/\x1b\[[0-9;]*m//g' | while IFS= read -r baris; do
        printf '%s\n' "$baris" | tee -a "$hasil" >>"$LOG"
        case "$baris" in "==> Pairing") status pairing "Memeriksa kode pairing..." ;; "==> Menjalankan service") status layanan "Menyalakan penghubung..." ;; "==> Menambahkan akun") status pairing "Memeriksa kode pairing..." ;; esac
      done
  rc=${PIPESTATUS[0]}
  local pesan
  if [ "$rc" = 0 ]; then
    if grep -q '^Akun ditambahkan: ' "$hasil"; then status selesai "Akun $(sed -n 's/^Akun ditambahkan: //p' "$hasil" | tail -n1) sudah terhubung ke server ini."
    elif grep -q 'Pairing lama dipakai' "$hasil"; then status selesai "Server ini sudah terhubung sebelumnya. Kode tadi tidak dipakai."
    else status selesai "Server terhubung ke HYBRID COMMAND."; fi
  else
    # Alasan dari pusat (mis. kode salah) lebih berguna daripada pesan umum pemasang.
    pesan="$(sed -n 's/^.*Pairing gagal: //p' "$hasil" | tail -n1)"
    [ -n "$pesan" ] || pesan="$(sed -n 's/^GAGAL: //p' "$hasil" | tail -n1)"
    [ "$rc" != 124 ] || pesan="Pemasangan terlalu lama dan dihentikan. Periksa koneksi internet server, lalu coba lagi."
    status gagal "${pesan:-Gagal (kode $rc). Lihat $LOG}"
  fi
  rm -f "$hasil"
  [ "$rc" = 0 ]
}

json_str() {
  local s; s="$(printf '%s' "$1" | tr -d '\000-\037')"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  printf '"%s"' "$s"
}
# Tulis status.json secara atomik; dibaca aplikasi (user biasa), jadi tidak pernah memuat kode pairing.
status() {
  local tmp; tmp="$(mktemp "$STATE/.status.XXXXXX")"
  printf '{"tahap":"%s","pesan":%s,"waktu":"%s"}\n' "$1" "$(json_str "$2")" "$(date -Iseconds)" >"$tmp"
  chmod 644 "$tmp"; mv -f "$tmp" "$STATE/status.json"
  [ "$1" = antre ] || printf '[%s] %s: %s\n' "$(date '+%T')" "$1" "$2" >>"$LOG"
}

main "$@"; exit $?
