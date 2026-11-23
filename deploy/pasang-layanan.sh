#!/usr/bin/env bash
# Memasang AI Asisten sebagai layanan systemd tingkat-pengguna (tanpa sudo), supaya
# llama-server dan/atau asisten menyala otomatis saat Raspberry Pi hidup.
# (install.sh memanggil skrip ini; boleh juga dijalankan sendiri.)
#
#   ./deploy/pasang-layanan.sh               pasang llama-server + asisten di perangkat ini
#   ./deploy/pasang-layanan.sh --web-saja    hanya asisten; llama-server ada di perangkat lain
#                                            (alamatnya: LLAMA_BASE_URL, atau diatur di web)
#   ./deploy/pasang-layanan.sh --llama-saja  hanya llama-server (pakai LLAMA_HOST=0.0.0.0 agar bisa
#                                            dipakai perangkat lain di jaringan)
#   ./deploy/pasang-layanan.sh --hapus       hentikan dan hapus layanan
#
# Pengaturan (opsional): LLAMA_BIN, ASISTEN_MODELS_DIR, LLAMA_PORT, LLAMA_HOST, ASISTEN_CTX,
# LLAMA_BASE_URL (sama seperti start.sh). LLAMA_API_KEY dan pengaturan lain ditaruh di
# ~/.config/ai_asisten.env (dibaca kedua layanan). Jalur tidak boleh mengandung spasi.

set -eu

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=deploy/umum.sh
. "$DIR/deploy/umum.sh"

SYSTEMCTL="${SYSTEMCTL:-systemctl}"
LOGINCTL="${LOGINCTL:-loginctl}"
UNIT_DIR="${SYSTEMD_USER_DIR:-$HOME/.config/systemd/user}"
LLAMA_BIN="${LLAMA_BIN:-$HOME/llama.cpp/build/bin/llama-server}"
MODELS_DIR="${ASISTEN_MODELS_DIR:-$HOME/models}"
PORT="${LLAMA_PORT:-8080}"
HOST="${LLAMA_HOST:-127.0.0.1}"
CTX="${ASISTEN_CTX:-8192}"
LLAMA_URL="${LLAMA_BASE_URL:-http://127.0.0.1:$PORT}"
ENV_FILE="$HOME/.config/ai_asisten.env"
PYTHON="$(command -v python3 || true)"
UNIT_LLAMA="llama-server.service"
UNIT_ASISTEN="ai-asisten.service"

MODE=lengkap
for arg in "$@"; do
    case "$arg" in
        --hapus) MODE=hapus ;;
        --web-saja) MODE=web ;;
        --llama-saja) MODE=llama ;;
        --lengkap) MODE=lengkap ;;
        *) galat "opsi tidak dikenal: $arg (yang ada: --web-saja, --llama-saja, --hapus)" ;;
    esac
done

if [ "$MODE" = hapus ]; then
    "$SYSTEMCTL" --user disable --now "$UNIT_ASISTEN" "$UNIT_LLAMA" 2>/dev/null || true
    rm -f "$UNIT_DIR/$UNIT_ASISTEN" "$UNIT_DIR/$UNIT_LLAMA"
    "$SYSTEMCTL" --user daemon-reload
    # Linger hanya dimatikan bila dulu dinyalakan oleh skrip ini DAN tidak ada layanan pengguna
    # lain yang masih aktif (mis. layanan proyek lain yang juga butuh menyala sebelum login).
    if [ "$(catatan_baca LINGER_DIAKTIFKAN)" = 1 ]; then
        if ls "$UNIT_DIR"/*.wants/* >/dev/null 2>&1; then
            info "linger dibiarkan aktif: masih ada layanan pengguna lain di $UNIT_DIR"
        else
            "$LOGINCTL" disable-linger "$(id -un)" 2>/dev/null \
                || warn "gagal mematikan linger. Coba: sudo loginctl disable-linger $(id -un)"
        fi
        catatan_hapus LINGER_DIAKTIFKAN
    fi
    catatan_hapus LAYANAN
    ok "layanan dihapus"
    exit 0
fi

cek_jalur "$DIR" "$MODELS_DIR" "$HOST" "$LLAMA_URL"
case "$PORT$CTX" in *[!0-9]* | "") galat "LLAMA_PORT dan ASISTEN_CTX harus berupa angka" ;; esac

case "$MODE" in
    lengkap) UNITS="$UNIT_LLAMA $UNIT_ASISTEN" ;;
    web) UNITS="$UNIT_ASISTEN" ;;
    llama) UNITS="$UNIT_LLAMA" ;;
esac
if [ "$MODE" != llama ]; then
    [ -n "$PYTHON" ] || galat "python3 tidak ditemukan"
    cek_jalur "$PYTHON"
fi
if [ "$MODE" != web ]; then
    cek_jalur "$LLAMA_BIN"
    [ -x "$LLAMA_BIN" ] || galat "llama-server tidak ditemukan di $LLAMA_BIN (isi LLAMA_BIN=/jalur/ke/llama-server)"
fi

mkdir -p "$UNIT_DIR"
# Ganti mode (mis. dulu lengkap, sekarang --web-saja): layanan yang tidak dipakai lagi dibersihkan.
for unit in "$UNIT_LLAMA" "$UNIT_ASISTEN"; do
    case " $UNITS " in *" $unit "*) continue ;; esac
    if [ -f "$UNIT_DIR/$unit" ]; then
        "$SYSTEMCTL" --user disable --now "$unit" 2>/dev/null || true
        rm -f "$UNIT_DIR/$unit"
        info "layanan lama $unit dihapus (tidak dipakai di mode ini)"
    fi
done
for unit in $UNITS; do
    sed -e "s|@DIR@|$DIR|g" -e "s|@PYTHON@|$PYTHON|g" -e "s|@LLAMA_BIN@|$LLAMA_BIN|g" \
        -e "s|@MODELS_DIR@|$MODELS_DIR|g" -e "s|@PORT@|$PORT|g" -e "s|@CTX@|$CTX|g" \
        -e "s|@HOST@|$HOST|g" -e "s|@LLAMA_URL@|$LLAMA_URL|g" \
        "$DIR/deploy/$unit.in" > "$UNIT_DIR/$unit"
done
if [ "$MODE" = web ]; then   # llama-server tidak ada di perangkat ini: jangan tunggu/tarik layanannya
    sed -i -e '/^After=llama-server\.service$/d' -e '/^Wants=llama-server\.service$/d' "$UNIT_DIR/$UNIT_ASISTEN"
fi

"$SYSTEMCTL" --user daemon-reload
# shellcheck disable=SC2086
"$SYSTEMCTL" --user enable --now $UNITS

pengguna="$(id -un)"
if [ "$("$LOGINCTL" show-user "$pengguna" -p Linger --value 2>/dev/null || true)" = yes ]; then
    :   # sudah aktif (mungkin oleh proyek lain); jangan dicatat supaya uninstall tidak mematikannya
elif "$LOGINCTL" enable-linger "$pengguna" 2>/dev/null; then
    catatan_tulis LINGER_DIAKTIFKAN 1
else
    warn "gagal mengaktifkan linger; layanan baru menyala setelah kamu login. Coba: sudo loginctl enable-linger $pengguna"
fi
catatan_tulis LAYANAN "$MODE"

if [ "$MODE" != web ] && [ "$HOST" != 127.0.0.1 ] && [ -z "${LLAMA_API_KEY:-}" ] \
    && ! grep -qs '^LLAMA_API_KEY=.' "$ENV_FILE"; then
    warn "llama-server terbuka di $HOST:$PORT tanpa API key. Sebaiknya tambahkan LLAMA_API_KEY=... ke $ENV_FILE"
fi

ok "layanan terpasang di $UNIT_DIR: $UNITS"
if [ "$MODE" != llama ]; then
    if [ "$MODE" = lengkap ]; then
        echo "INFO  status : systemctl --user status ai-asisten llama-server"
    else
        echo "INFO  status : systemctl --user status ai-asisten"
    fi
    echo "INFO  log    : journalctl --user -u ai-asisten -f"
    echo "INFO  token  : cat $DIR/.token"
else
    echo "INFO  status : systemctl --user status llama-server"
    echo "INFO  log    : journalctl --user -u llama-server -f"
fi
