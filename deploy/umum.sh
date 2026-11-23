# deploy/umum.sh - fungsi bersama untuk install.sh, uninstall.sh dan deploy/pasang-layanan.sh.
# Berkas ini di-source, bukan dijalankan sendiri.
#
# Catatan pemasangan (ASISTEN_CATATAN, bawaan ~/.config/ai_asisten.pasang) menyimpan apa saja yang
# DIPASANG oleh skrip ini (llama.cpp yang di-clone, model yang diunduh, linger, skrip Termux:Boot),
# supaya uninstall.sh hanya menghapus yang memang dipasang olehnya. Formatnya KUNCI=nilai per baris
# dan TIDAK pernah di-source (dibaca baris demi baris).

CATATAN="${ASISTEN_CATATAN:-$HOME/.config/ai_asisten.pasang}"
# Lewat SSH/cron/skrip, XDG_RUNTIME_DIR kadang kosong sehingga `systemctl --user` gagal walau
# systemd pengguna jalan; isi dengan lokasi bawaannya bila foldernya ada.
if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi
UJI_KERING="${UJI_KERING:-0}"   # 1 = hanya tampilkan perintah, tidak mengubah apa pun
SEMUA_YA="${SEMUA_YA:-0}"       # 1 = jawab "ya" untuk semua pertanyaan

info() { printf 'INFO  %s\n' "$*"; }
ok() { printf 'OK    %s\n' "$*"; }
warn() { printf 'WARN  %s\n' "$*" >&2; }
galat() { printf 'ERR   %s\n' "$*" >&2; exit 1; }
judul() { printf '\n== %s\n' "$*"; }

# jalan PERINTAH...  - tampilkan lalu jalankan (pada uji kering hanya ditampilkan)
jalan() {
    printf '+ %s\n' "$*"
    [ "$UJI_KERING" = 1 ] && return 0
    "$@"
}

# tanya "Pertanyaan?" y|n  - 0 = ya. Tanpa terminal (mis. dari skrip) dipakai jawaban bawaan.
tanya() {
    local bawaan="${2:-n}" jawab=""
    [ "$SEMUA_YA" = 1 ] && return 0
    if [ ! -t 0 ]; then
        [ "$bawaan" = y ]
        return
    fi
    if [ "$bawaan" = y ]; then printf '%s [Y/n] ' "$1"; else printf '%s [y/N] ' "$1"; fi
    read -r jawab || jawab=""
    case "${jawab:-$bawaan}" in
        [yY] | [yY][aA] | [yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

# cek_jalur NILAI...  - jalur/alamat dipakai di berkas unit systemd dan sed: tolak spasi & tanda khusus
cek_jalur() {
    local nilai
    for nilai in "$@"; do
        case "$nilai" in
            *[[:space:]\|\&\\\"\']*) galat "jalur/alamat tidak boleh mengandung spasi atau tanda kutip: $nilai" ;;
        esac
    done
}

catatan_baca() {   # catatan_baca KUNCI  -> cetak nilainya (kosong bila belum ada)
    [ -f "$CATATAN" ] || return 0
    local k v
    while IFS='=' read -r k v; do
        if [ "$k" = "$1" ]; then
            printf '%s\n' "$v"
            return 0
        fi
    done < "$CATATAN"
}

catatan_tulis() {  # catatan_tulis KUNCI NILAI
    [ "$UJI_KERING" = 1 ] && return 0
    mkdir -p "$(dirname "$CATATAN")"
    {
        if [ -f "$CATATAN" ]; then grep -v "^$1=" "$CATATAN" || true; fi
        printf '%s=%s\n' "$1" "$2"
    } > "$CATATAN.tmp"
    mv "$CATATAN.tmp" "$CATATAN"
}

catatan_hapus() {  # catatan_hapus KUNCI
    [ "$UJI_KERING" = 1 ] && return 0
    [ -f "$CATATAN" ] || return 0
    { grep -v "^$1=" "$CATATAN" || true; } > "$CATATAN.tmp"
    mv "$CATATAN.tmp" "$CATATAN"
}

alamat_ip() {      # IP perangkat di jaringan lokal (untuk ditampilkan saja)
    local ip=""
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')" || true
    if [ -z "$ip" ] && command -v ip >/dev/null 2>&1; then
        ip="$(ip -4 -o addr show scope global 2>/dev/null | awk '{sub(/\/.*/, "", $4); print $4; exit}')" || true
    fi
    printf '%s\n' "${ip:-IP-PERANGKAT}"
}
