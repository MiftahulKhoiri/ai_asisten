#!/usr/bin/env bash
# uninstall.sh - menghapus AI Asisten, bertahap (lawan dari install.sh).
#
# Pemakaian:  ./uninstall.sh [tingkat] [opsi]
#
# Tingkat:
#   (tanpa opsi)     hentikan aplikasi + hapus layanan nyala-otomatis (systemd / Termux:Boot).
#                    Data, model, dan llama.cpp tetap aman; bisa dipasang lagi dengan ./install.sh
#   --data           + hapus data aplikasi: token, pengaturan.json, riwayat chat, prompt, unggahan,
#                    log, ~/.config/ai_asisten.env. Dicadangkan dulu ke ~/ai_asisten-cadangan-WAKTU.tar.gz
#   --semua          + --data, lalu ditanya satu per satu: folder kerja Agent (~/agent_kerja),
#                    tempat sampah asisten (~/.sampah_asisten), llama.cpp dan model .gguf yang
#                    DIPASANG OLEH install.sh (yang kamu pasang sendiri tidak disentuh)
#
# Opsi:
#   --tanpa-cadangan jangan membuat arsip cadangan sebelum menghapus data
#   --ya             jawab "ya" untuk semua pertanyaan
#   --uji-kering     hanya menampilkan apa yang akan dilakukan
#   -h, --help       bantuan ini
#
# Tidak pernah dihapus: folder proyek ini (hapus sendiri bila perlu), paket sistem (apt/pkg),
# dan apa pun di luar folder home / folder proyek.

set -eu

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/umum.sh
. "$DIR/deploy/umum.sh"

TINGKAT=layanan
CADANGAN=1
UNIT_DIR="${SYSTEMD_USER_DIR:-$HOME/.config/systemd/user}"
SYSTEMCTL="${SYSTEMCTL:-systemctl}"
AGENT_DIR="${ASISTEN_AGENT_DIR:-$HOME/agent_kerja}"
SAMPAH="$HOME/.sampah_asisten"
ENV_FILE="$HOME/.config/ai_asisten.env"

bantuan() { sed -n '2,/^set -eu$/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --data) [ "$TINGKAT" = semua ] || TINGKAT=data ;;
        --semua) TINGKAT=semua ;;
        --tanpa-cadangan) CADANGAN=0 ;;
        --ya) SEMUA_YA=1 ;;
        --uji-kering) UJI_KERING=1 ;;
        -h | --help) bantuan; exit 0 ;;
        *) galat "opsi tidak dikenal: $1 (lihat ./uninstall.sh --help)" ;;
    esac
    shift
done

HOME_ASLI="$(cd "$HOME" && pwd -P)"
DIR_ASLI="$(cd "$DIR" && pwd -P)"

# jalur_asli JALUR -> jalur absolut tanpa symlink pada foldernya (berkas/folder boleh symlink)
jalur_asli() {
    local induk
    induk="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s\n' "$induk" "$(basename "$1")"
}

# boleh_dihapus JALUR -> 0 bila jalur berada DI DALAM home atau folder proyek (bukan home/proyek itu sendiri)
boleh_dihapus() {
    local r
    r="$(jalur_asli "$1")" || return 1
    case "$r" in
        "$HOME_ASLI" | "$DIR_ASLI" | "$HOME_ASLI/" | "$DIR_ASLI/") return 1 ;;
        "$HOME_ASLI"/* | "$DIR_ASLI"/*) return 0 ;;
        *) return 1 ;;
    esac
}

hapus() {          # hapus JALUR...  (yang tidak ada dilewati, yang di luar home/proyek ditolak)
    local p
    for p in "$@"; do
        [ -e "$p" ] || [ -L "$p" ] || continue
        if ! boleh_dihapus "$p"; then
            warn "dilewati (di luar folder home/proyek): $p"
            continue
        fi
        jalan rm -rf -- "$p"
    done
}

ukuran() { du -sh "$1" 2>/dev/null | cut -f1; }

# --- rencana ----------------------------------------------------------------------------------
DATA=()
if [ "$TINGKAT" != layanan ]; then
    for nama in .token pengaturan.json pengaturan.json.tmp prompt.json prompt riwayat unggahan \
        aksi.log llama-server.log asisten-boot.log; do
        [ -e "$DIR/$nama" ] && DATA+=("$DIR/$nama")
    done
    for p in "$DIR"/aksi.log.* "$DIR"/*.migrasi; do
        [ -e "$p" ] && DATA+=("$p")
    done
    [ -e "$ENV_FILE" ] && DATA+=("$ENV_FILE")
fi

info "AI Asisten : $DIR"
case "$TINGKAT" in
    layanan) info "tingkat    : hentikan aplikasi + hapus layanan (data aman)" ;;
    data) info "tingkat    : layanan + data aplikasi" ;;
    semua) info "tingkat    : layanan + data + (ditanya) Agent, sampah, llama.cpp, model" ;;
esac
[ "$UJI_KERING" = 1 ] && info "uji kering : tidak ada yang diubah"
if [ "${#DATA[@]}" -gt 0 ]; then
    info "data yang dihapus:"
    for p in "${DATA[@]}"; do printf '        %s (%s)\n' "$p" "$(ukuran "$p")"; done
fi
tanya "Lanjutkan uninstall?" n || { info "dibatalkan, tidak ada yang diubah"; exit 0; }

# --- 1. layanan -------------------------------------------------------------------------------
judul "1/4 layanan nyala-otomatis"
if [ -f "$UNIT_DIR/ai-asisten.service" ] || [ -f "$UNIT_DIR/llama-server.service" ]; then
    jalan bash "$DIR/deploy/pasang-layanan.sh" --hapus
else
    info "tidak ada layanan systemd AI Asisten"
fi
BOOT="$(catatan_baca TERMUX_BOOT)"
BOOT="${BOOT:-$HOME/.termux/boot/ai_asisten.sh}"
if [ -f "$BOOT" ]; then
    if grep -q 'dibuat oleh ai_asisten install.sh' "$BOOT"; then
        hapus "$BOOT"
        ok "skrip Termux:Boot dihapus"
    else
        warn "$BOOT bukan buatan install.sh, dibiarkan"
    fi
fi
catatan_hapus TERMUX_BOOT

# --- 2. proses yang masih jalan ---------------------------------------------------------------
judul "2/4 proses yang masih jalan"
# Proses milik folder ini: baris perintahnya memuat jalur folder, atau dijalankan dari folder ini
# (cwd/PWD; asisten.py sendiri pindah ke home setelah menyala, jadi PWD-nya yang dicek).
proses_milik_proyek() {
    local pid cmd
    for pid in $(pgrep -u "$(id -u)" -f 'asisten\.py|llama_server\.sh|start\.sh' 2>/dev/null || true); do
        [ "$pid" = "$$" ] && continue
        cmd="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)" || continue
        case "$cmd" in
            *"$DIR/"*) ;;
            *)
                [ "$(readlink "/proc/$pid/cwd" 2>/dev/null)" = "$DIR_ASLI" ] \
                    || tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep -qxF "PWD=$DIR" \
                    || continue
                ;;
        esac
        printf '%s\n' "$pid"
    done
}
masih_hidup() {   # proses zombie (sudah keluar, belum dipungut induknya) dianggap mati
    kill -0 "$1" 2>/dev/null || return 1
    case "$(awk '{print $3}' "/proc/$1/stat" 2>/dev/null)" in Z | X) return 1 ;; esac
    return 0
}
PIDS="$(proses_milik_proyek | tr '\n' ' ')"
if [ -z "${PIDS// /}" ]; then
    info "tidak ada proses AI Asisten yang jalan"
else
    # shellcheck disable=SC2086
    ps -o pid=,args= -p $PIDS 2>/dev/null | sed 's/^/        /' || true
    # shellcheck disable=SC2086
    jalan kill -TERM $PIDS 2>/dev/null || true
    if [ "$UJI_KERING" != 1 ]; then
        for _ in $(seq 1 30); do   # beri waktu model dibongkar dan llama-server ditutup rapi
            sisa=""
            for pid in $PIDS; do masih_hidup "$pid" && sisa="$sisa $pid"; done
            [ -z "$sisa" ] && break
            sleep 0.5
        done
        if [ -n "$sisa" ]; then
            warn "masih jalan:$sisa (hentikan sendiri: kill$sisa)"
        else
            ok "proses dihentikan"
        fi
    fi
fi

# --- 3. data ----------------------------------------------------------------------------------
judul "3/4 data aplikasi"
LAIN=()   # data tambahan (--semua) yang ikut dicadangkan
if [ "$TINGKAT" = semua ]; then
    if [ -e "$AGENT_DIR" ] && tanya "Hapus folder kerja Agent $AGENT_DIR ($(ukuran "$AGENT_DIR"))? Berisi hasil kerja Agent" n; then
        LAIN+=("$AGENT_DIR")
    fi
    if [ -e "$SAMPAH" ] && tanya "Kosongkan tempat sampah asisten $SAMPAH ($(ukuran "$SAMPAH"))?" n; then
        LAIN+=("$SAMPAH")
    fi
fi
SEMUA_DATA=(${DATA[@]+"${DATA[@]}"} ${LAIN[@]+"${LAIN[@]}"})
if [ "$TINGKAT" = layanan ]; then
    info "data dibiarkan (pakai --data atau --semua untuk menghapusnya)"
elif [ "${#SEMUA_DATA[@]}" -eq 0 ]; then
    info "tidak ada data aplikasi"
else
    if [ "$CADANGAN" = 1 ]; then
        ARSIP="$HOME/ai_asisten-cadangan-$(date +%Y%m%d-%H%M%S).tar.gz"
        REL=()
        for p in "${SEMUA_DATA[@]}"; do
            r="$(jalur_asli "$p")"
            REL+=("${r#/}")
        done
        jalan tar -czf "$ARSIP" -C / "${REL[@]}"
        ok "cadangan: $ARSIP"
    fi
    hapus "${SEMUA_DATA[@]}"
    for p in "$DIR" "$DIR/agen" "$DIR/server" "$DIR/src" "$DIR/tim" "$DIR/tests"; do
        hapus "$p/__pycache__"
    done
    ok "data aplikasi dihapus"
fi

# --- 4. llama.cpp dan model -------------------------------------------------------------------
judul "4/4 llama.cpp dan model"
if [ "$TINGKAT" != semua ]; then
    info "dibiarkan (pakai --semua untuk menghapus yang dipasang install.sh)"
else
    LLAMA_SRC="$(catatan_baca LLAMA_DIBANGUN)"
    if [ -n "$LLAMA_SRC" ] && [ -d "$LLAMA_SRC" ]; then
        if tanya "Hapus llama.cpp hasil install.sh di $LLAMA_SRC ($(ukuran "$LLAMA_SRC"))?" n; then
            hapus "$LLAMA_SRC"
            catatan_hapus LLAMA_DIBANGUN
        fi
    else
        info "llama.cpp tidak dipasang oleh install.sh, dibiarkan"
    fi
    if [ "$(catatan_baca LLAMA_PAKET)" = llama-cpp ] && command -v pkg >/dev/null 2>&1; then
        if tanya "Hapus paket Termux llama-cpp (dipasang install.sh)?" n; then
            jalan pkg uninstall -y llama-cpp
            catatan_hapus LLAMA_PAKET
        fi
    fi
    MODEL=()
    for m in $(catatan_baca MODEL_DIUNDUH); do
        [ -e "$m" ] && MODEL+=("$m")
    done
    if [ "${#MODEL[@]}" -eq 0 ]; then
        info "tidak ada model yang diunduh install.sh (model lain di folder model dibiarkan)"
    else
        for m in "${MODEL[@]}"; do printf '        %s (%s)\n' "$m" "$(ukuran "$m")"; done
        if tanya "Hapus model di atas (diunduh install.sh)?" n; then
            hapus "${MODEL[@]}"
            catatan_hapus MODEL_DIUNDUH
        fi
    fi
    # Catatan dihapus hanya bila semua yang dicatat sudah tidak ada (mis. model sengaja dibiarkan).
    if [ -z "$(catatan_baca LLAMA_DIBANGUN)$(catatan_baca MODEL_DIUNDUH)$(catatan_baca LLAMA_PAKET)$(catatan_baca LINGER_DIAKTIFKAN)" ]; then
        [ -f "$CATATAN" ] && hapus "$CATATAN"
    fi
fi

judul "selesai"
if [ "$UJI_KERING" = 1 ]; then
    ok "uji kering selesai; jalankan tanpa --uji-kering untuk benar-benar menghapus"
    exit 0
fi
ok "uninstall selesai"
info "folder proyek tidak dihapus. Bila sudah tidak dipakai: rm -rf $DIR"
info "paket sistem (python3, git, bubblewrap, cmake, ...) tidak dihapus karena mungkin dipakai program lain"
[ "$TINGKAT" = layanan ] && info "pasang lagi: ./install.sh"
exit 0
