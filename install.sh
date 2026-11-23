#!/usr/bin/env bash
# install.sh - memasang AI Asisten dari nol, otomatis.
# Bisa di Raspberry Pi OS / Debian / Ubuntu (apt + systemd) dan di Termux (Android).
#
# Pemakaian:  ./install.sh [mode] [opsi]
#
# Mode (pilih satu; bawaan --lengkap):
#   --lengkap        server web asisten + llama-server + model di perangkat ini (RAM 4 GB ke atas)
#   --web-saja       hanya server web asisten (mis. Pi 1 GB atau HP/Termux); otaknya llama-server
#                    di perangkat lain (isi --llama-url, atau atur nanti di web: Atur koneksi)
#   --llama-saja     hanya llama-server + model (mis. Pi 8 GB), terbuka untuk perangkat lain
#
# Opsi:
#   --llama-url URL  alamat llama-server untuk --web-saja, mis. http://192.168.1.20:8080
#   --host ALAMAT    alamat bind llama-server (bawaan 127.0.0.1; --llama-saja: 0.0.0.0)
#   --port N         port llama-server (bawaan 8080)
#   --model URL      unduh model .gguf ini (bawaan: Qwen3-1.7B Q4_K_M, hanya bila folder model kosong)
#   --tanpa-model    jangan mengunduh model
#   --tanpa-paket    jangan memasang paket sistem (apt / pkg)
#   --tanpa-layanan  jangan memasang layanan nyala-otomatis (systemd / Termux:Boot)
#   --ya             jawab "ya" untuk semua pertanyaan
#   --uji-kering     hanya menampilkan apa yang akan dilakukan, tanpa mengubah apa pun
#   -h, --help       bantuan ini
#
# Variabel lingkungan (opsional): LLAMA_BIN, LLAMA_SRC (bawaan ~/llama.cpp), ASISTEN_MODELS_DIR
# (bawaan ~/models), ASISTEN_CTX, LLAMA_API_KEY.
#
# Contoh:
#   ./install.sh                                              semua di satu Pi
#   ./install.sh --llama-saja                                 di Pi 8 GB (otak)
#   ./install.sh --web-saja --llama-url http://192.168.1.20:8080   di Pi 1 GB / Termux
#
# Aman diulang: langkah yang sudah beres dilewati. Menghapus lagi: ./uninstall.sh

set -eu

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/umum.sh
. "$DIR/deploy/umum.sh"

MODEL_BAWAAN="https://huggingface.co/bartowski/Qwen_Qwen3-1.7B-GGUF/resolve/main/Qwen_Qwen3-1.7B-Q4_K_M.gguf"
LLAMA_REPO="https://github.com/ggml-org/llama.cpp"

MODE=lengkap
LLAMA_URL="${LLAMA_BASE_URL:-}"
HOST="${LLAMA_HOST:-}"
PORT="${LLAMA_PORT:-8080}"
MODEL_URL="$MODEL_BAWAAN"
MODEL_DIPILIH=0
TANPA_MODEL=0
TANPA_PAKET=0
TANPA_LAYANAN=0
LLAMA_SRC="${LLAMA_SRC:-$HOME/llama.cpp}"
LLAMA_BIN="${LLAMA_BIN:-}"
MODELS_DIR="${ASISTEN_MODELS_DIR:-$HOME/models}"
SYSTEMCTL="${SYSTEMCTL:-systemctl}"

bantuan() { sed -n '2,/^set -eu$/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; }
nilai() { [ $# -ge 2 ] && [ -n "$2" ] || galat "$1 butuh nilai (lihat ./install.sh --help)"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --lengkap) MODE=lengkap ;;
        --web-saja) MODE=web ;;
        --llama-saja) MODE=llama ;;
        --llama-url) nilai "$@"; LLAMA_URL="$2"; shift ;;
        --host) nilai "$@"; HOST="$2"; shift ;;
        --port) nilai "$@"; PORT="$2"; shift ;;
        --model) nilai "$@"; MODEL_URL="$2"; MODEL_DIPILIH=1; shift ;;
        --tanpa-model) TANPA_MODEL=1 ;;
        --tanpa-paket) TANPA_PAKET=1 ;;
        --tanpa-layanan) TANPA_LAYANAN=1 ;;
        --ya) SEMUA_YA=1 ;;
        --uji-kering) UJI_KERING=1 ;;
        -h | --help) bantuan; exit 0 ;;
        *) galat "opsi tidak dikenal: $1 (lihat ./install.sh --help)" ;;
    esac
    shift
done

if [ -z "$HOST" ]; then
    if [ "$MODE" = llama ]; then HOST=0.0.0.0; else HOST=127.0.0.1; fi
fi
case "$PORT" in *[!0-9]* | "") galat "--port harus berupa angka" ;; esac
if [ -n "$LLAMA_URL" ]; then
    case "$LLAMA_URL" in http://* | https://*) ;; *) galat "--llama-url harus diawali http:// atau https://" ;; esac
fi
cek_jalur "$DIR" "$MODELS_DIR" "$LLAMA_SRC" "$HOST" "$LLAMA_URL" "$LLAMA_BIN"

# --- platform ---------------------------------------------------------------------------------
PLATFORM="${ASISTEN_PLATFORM:-}"
if [ -z "$PLATFORM" ]; then
    case "${PREFIX:-}" in
        *com.termux*) PLATFORM=termux ;;
        *) PLATFORM=linux ;;
    esac
fi
if [ "$PLATFORM" = linux ] && [ "$(id -u)" = 0 ]; then
    galat "jalankan tanpa sudo: ./install.sh (sudo dipanggil sendiri hanya untuk memasang paket)"
fi
case "$MODE" in
    lengkap) NAMA_MODE="lengkap (web + llama-server)" ;;
    web) NAMA_MODE="web saja" ;;
    llama) NAMA_MODE="llama-server saja" ;;
esac
info "AI Asisten  : $DIR"
info "mode        : $NAMA_MODE"
info "platform    : $PLATFORM"
[ "$UJI_KERING" = 1 ] && info "uji kering  : tidak ada yang diubah"

# --- 1. paket sistem --------------------------------------------------------------------------
judul "1/6 paket sistem"
if [ "$PLATFORM" = termux ]; then
    PAKET="python git"
    [ "$MODE" != web ] && PAKET="$PAKET llama-cpp wget"
else
    PAKET="git python3 bubblewrap ca-certificates"
    [ "$MODE" != web ] && PAKET="$PAKET build-essential cmake libcurl4-openssl-dev wget"
fi
if [ "$TANPA_PAKET" = 1 ]; then
    info "dilewati (--tanpa-paket). Dibutuhkan: $PAKET"
elif ! command -v dpkg >/dev/null 2>&1; then
    warn "dpkg tidak ada; pasang sendiri paket setara: $PAKET"
else
    KURANG=""
    for p in $PAKET; do
        dpkg -s "$p" >/dev/null 2>&1 || KURANG="$KURANG $p"
    done
    if [ -z "$KURANG" ]; then
        ok "semua paket sudah terpasang"
    elif [ "$PLATFORM" = termux ]; then
        # shellcheck disable=SC2086
        jalan pkg install -y $KURANG
        case " $KURANG " in *" llama-cpp "*) catatan_tulis LLAMA_PAKET llama-cpp ;; esac
    else
        command -v apt-get >/dev/null 2>&1 || galat "apt-get tidak ada; pasang sendiri:$KURANG"
        SUDO=""
        [ "$(id -u)" = 0 ] || SUDO=sudo
        jalan ${SUDO:+$SUDO} apt-get update
        # shellcheck disable=SC2086
        jalan ${SUDO:+$SUDO} apt-get install -y $KURANG
    fi
fi

# --- 2. python --------------------------------------------------------------------------------
judul "2/6 python"
if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' \
        || galat "butuh Python 3.9 atau lebih baru (sekarang: $(python3 -V 2>&1))"
    ok "$(python3 -V 2>&1) (tidak ada paket pip yang perlu dipasang)"
elif [ "$UJI_KERING" = 1 ]; then
    info "python3 belum ada (akan dipasang di langkah 1)"
else
    galat "python3 tidak ditemukan"
fi

# --- 3. llama-server --------------------------------------------------------------------------
judul "3/6 llama-server"
if [ "$MODE" = web ]; then
    info "dilewati (mode web saja)"
else
    if [ -n "$LLAMA_BIN" ]; then
        [ -x "$LLAMA_BIN" ] || galat "LLAMA_BIN=$LLAMA_BIN tidak ada atau tidak bisa dijalankan"
    elif [ -x "$LLAMA_SRC/build/bin/llama-server" ]; then
        LLAMA_BIN="$LLAMA_SRC/build/bin/llama-server"
    elif command -v llama-server >/dev/null 2>&1; then
        LLAMA_BIN="$(command -v llama-server)"
    fi
    if [ -n "$LLAMA_BIN" ]; then
        ok "llama-server: $LLAMA_BIN"
    elif [ "$PLATFORM" = termux ]; then
        if [ "$UJI_KERING" = 1 ]; then
            LLAMA_BIN="$PREFIX/bin/llama-server"
            info "llama-server dari paket llama-cpp (langkah 1)"
        else
            galat "llama-server belum ada. Pasang: pkg install llama-cpp (atau isi LLAMA_BIN=...)"
        fi
    else
        info "llama-server belum ada; akan di-build dari $LLAMA_REPO ke $LLAMA_SRC"
        info "di Raspberry Pi proses ini bisa belasan menit"
        tanya "Build llama.cpp sekarang?" y || galat "dibatalkan. Isi LLAMA_BIN=/jalur/ke/llama-server lalu ulangi"
        if [ ! -d "$LLAMA_SRC" ]; then
            jalan git clone --depth 1 "$LLAMA_REPO" "$LLAMA_SRC"
            catatan_tulis LLAMA_DIBANGUN "$LLAMA_SRC"
        fi
        RAM_MB="$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null || echo 0)"
        JOBS="$(nproc 2>/dev/null || echo 1)"
        if [ "${RAM_MB:-0}" -gt 0 ] && [ "$RAM_MB" -lt 2048 ]; then
            JOBS=1
            warn "RAM ${RAM_MB} MB: build memakai 1 job supaya tidak kehabisan memori"
        fi
        jalan cmake -S "$LLAMA_SRC" -B "$LLAMA_SRC/build" -DCMAKE_BUILD_TYPE=Release
        jalan cmake --build "$LLAMA_SRC/build" --config Release -j "$JOBS" --target llama-server
        LLAMA_BIN="$LLAMA_SRC/build/bin/llama-server"
        [ "$UJI_KERING" = 1 ] || [ -x "$LLAMA_BIN" ] || galat "build selesai tetapi $LLAMA_BIN tidak ada"
        ok "llama-server: $LLAMA_BIN"
    fi
fi

# --- 4. model ---------------------------------------------------------------------------------
judul "4/6 model .gguf"
if [ "$MODE" = web ]; then
    info "dilewati (model ada di perangkat llama-server)"
else
    [ -d "$MODELS_DIR" ] || jalan mkdir -p "$MODELS_DIR"
    ADA="$(find "$MODELS_DIR" -maxdepth 1 -name '*.gguf' 2>/dev/null | head -n 1)"
    if [ "$TANPA_MODEL" = 1 ]; then
        info "dilewati (--tanpa-model). Taruh file .gguf di $MODELS_DIR"
    elif [ -n "$ADA" ] && [ "$MODEL_DIPILIH" = 0 ]; then
        ok "sudah ada model di $MODELS_DIR ($(find "$MODELS_DIR" -maxdepth 1 -name '*.gguf' | wc -l) file)"
    else
        NAMA="$(basename "${MODEL_URL%%\?*}")"
        case "$NAMA" in
            *[!A-Za-z0-9._-]* | "" | .*) galat "nama file model tidak wajar: $NAMA" ;;
            *.gguf) ;;
            *) galat "--model harus menunjuk file .gguf: $MODEL_URL" ;;
        esac
        TUJUAN="$MODELS_DIR/$NAMA"
        if [ -f "$TUJUAN" ]; then
            ok "model sudah ada: $TUJUAN"
        elif tanya "Unduh model $NAMA ke $MODELS_DIR? (model bawaan ~1,1 GB)" y; then
            if command -v wget >/dev/null 2>&1; then
                jalan wget -c -O "$TUJUAN.part" "$MODEL_URL"
            else
                jalan curl -fL -C - -o "$TUJUAN.part" "$MODEL_URL"
            fi
            jalan mv "$TUJUAN.part" "$TUJUAN"
            LAMA="$(catatan_baca MODEL_DIUNDUH)"
            case " $LAMA " in *" $TUJUAN "*) ;; *) catatan_tulis MODEL_DIUNDUH "${LAMA:+$LAMA }$TUJUAN" ;; esac
            ok "model: $TUJUAN"
        else
            warn "tanpa model; taruh file .gguf di $MODELS_DIR sebelum memakai asisten"
        fi
    fi
fi

# --- 5. berkas proyek -------------------------------------------------------------------------
judul "5/6 berkas proyek"
jalan chmod +x "$DIR/start.sh" "$DIR/llama_server.sh" "$DIR/install.sh" "$DIR/uninstall.sh" \
    "$DIR/deploy/pasang-layanan.sh"
ok "skrip siap dijalankan"

# --- 6. nyala otomatis ------------------------------------------------------------------------
judul "6/6 nyala otomatis"
LAYANAN=tidak
pasang_termux_boot() {
    local boot="$HOME/.termux/boot/ai_asisten.sh" perintah shell="${PREFIX:-/data/data/com.termux/files/usr}/bin/sh"
    case "$MODE" in
        lengkap) perintah="./start.sh --tanpa-warna" ;;
        web) perintah="./start.sh --tanpa-llama --tanpa-warna" ;;
        llama) perintah="./llama_server.sh --host $HOST --port $PORT" ;;
    esac
    info "skrip Termux:Boot: $boot"
    if [ "$UJI_KERING" = 1 ]; then
        info "akan menjalankan: cd $DIR && $perintah"
        return 0
    fi
    mkdir -p "$(dirname "$boot")"
    {
        printf '#!%s\n' "$shell"
        printf '# dibuat oleh ai_asisten install.sh; dihapus oleh uninstall.sh\n'
        printf 'termux-wake-lock 2>/dev/null\n'
        [ -n "$LLAMA_BIN" ] && printf 'export LLAMA_BIN=%s\n' "$LLAMA_BIN"
        printf 'export ASISTEN_MODELS_DIR=%s LLAMA_PORT=%s\n' "$MODELS_DIR" "$PORT"
        [ -n "$LLAMA_URL" ] && printf 'export LLAMA_BASE_URL=%s\n' "$LLAMA_URL"
        printf 'cd %s || exit 1\n' "$DIR"
        printf 'exec %s >> %s/asisten-boot.log 2>&1\n' "$perintah" "$DIR"
    } > "$boot"
    chmod +x "$boot"
    catatan_tulis TERMUX_BOOT "$boot"
    LAYANAN=termux
    ok "terpasang. Pasang aplikasi Termux:Boot (F-Droid) lalu buka sekali supaya aktif"
}

if [ "$TANPA_LAYANAN" = 1 ]; then
    info "dilewati (--tanpa-layanan)"
elif [ "$PLATFORM" = termux ]; then
    if tanya "Nyalakan otomatis saat HP menyala (Termux:Boot)?" y; then pasang_termux_boot; fi
elif command -v "$SYSTEMCTL" >/dev/null 2>&1 && "$SYSTEMCTL" --user show-environment >/dev/null 2>&1; then
    if tanya "Pasang layanan systemd supaya menyala otomatis saat perangkat hidup?" y; then
        OPSI=""
        [ "$MODE" = web ] && OPSI=--web-saja
        [ "$MODE" = llama ] && OPSI=--llama-saja
        # shellcheck disable=SC2086
        jalan env LLAMA_BIN="$LLAMA_BIN" LLAMA_HOST="$HOST" LLAMA_PORT="$PORT" ASISTEN_MODELS_DIR="$MODELS_DIR" \
            LLAMA_BASE_URL="${LLAMA_URL:-http://127.0.0.1:$PORT}" bash "$DIR/deploy/pasang-layanan.sh" $OPSI
        LAYANAN=systemd
    fi
else
    warn "systemd tingkat-pengguna tidak tersedia; jalankan manual dengan ./start.sh"
fi

catatan_tulis DIR "$DIR"
catatan_tulis MODE "$MODE"
catatan_tulis PLATFORM "$PLATFORM"

# --- ringkasan --------------------------------------------------------------------------------
IP="$(alamat_ip)"
judul "selesai"
if [ "$UJI_KERING" = 1 ]; then
    ok "uji kering selesai; jalankan tanpa --uji-kering untuk memasang"
    exit 0
fi
ok "AI Asisten terpasang (mode: $NAMA_MODE)"
case "$MODE" in
    llama)
        info "llama-server : http://$IP:$PORT"
        info "di perangkat server web, isi alamat itu di web (Atur koneksi) atau:"
        info "  ./install.sh --web-saja --llama-url http://$IP:$PORT"
        [ "$LAYANAN" = tidak ] && info "jalankan: ./llama_server.sh --host $HOST --port $PORT"
        ;;
    *)
        if [ "$LAYANAN" = tidak ]; then
            if [ "$MODE" = web ]; then
                info "jalankan: ${LLAMA_URL:+LLAMA_BASE_URL=$LLAMA_URL }./start.sh --tanpa-llama"
            else
                info "jalankan: ./start.sh"
            fi
        elif [ "$LAYANAN" = termux ]; then
            info "menyala otomatis setelah HP dinyalakan ulang; sekarang jalankan: ./start.sh${LLAMA_URL:+ --tanpa-llama}"
        fi
        info "buka di HP  : http://$IP:8090/?token=TOKEN"
        info "token       : cat $DIR/.token   (dibuat saat asisten pertama kali jalan)"
        [ "$MODE" = web ] && [ -z "$LLAMA_URL" ] && info "alamat llama-server diisi di web: Atur koneksi"
        ;;
esac
info "menghapus lagi: ./uninstall.sh   (lihat ./uninstall.sh --help)"
