#!/usr/bin/env bash
# verify-noage.sh - da eseguire DENTRO la rootfs dell'immagine, dopo la sostituzione
# dei pacchetti e la rigenerazione dell'initramfs. Fallisce se birthDate e' ancora
# nei file di systemd o nell'initramfs.
set -euo pipefail

die() { printf 'ERRORE: %s\n' "$*" >&2; exit 1; }

# 1. Il pacchetto installato e' quello ricompilato.
rel="$(rpm -q --qf '%{RELEASE}' systemd)"
[[ "$rel" == *.noage ]] || die "systemd installato non e' la build noage (release: $rel)"

# 2. Nessun file dei pacchetti dell'SRPM systemd contiene birthDate.
mapfile -t pkgs < <(
  rpm -qa --qf '%{NAME} %{SOURCERPM}\n' | awk '$2 ~ /^systemd-[0-9]/ {print $1}' | sort -u
)
(( ${#pkgs[@]} > 0 )) || die "nessun pacchetto systemd trovato"
for p in "${pkgs[@]}"; do
  [[ "$(rpm -q --qf '%{RELEASE}' "$p")" == *.noage ]] || die "$p non e' la build noage"
done

hits="$(
  rpm -ql "${pkgs[@]}" | sort -u | while IFS= read -r f; do
    # NEWS e simili (documentazione) possono citare birthDate nelle note di rilascio.
    case "$f" in /usr/share/doc/*|/usr/share/licenses/*) continue ;; esac
    if [[ -f "$f" && ! -L "$f" ]]; then printf '%s\0' "$f"; fi
  done | xargs -0 -r grep -alF birthDate || true
)"
if [[ -n "$hits" ]]; then
  printf '%s\n' "$hits" >&2
  die "birthDate presente nei file sopra"
fi

# 3. Stessa cosa per la libreria condivisa dentro l'initramfs.
kver="$(ls -1 /usr/lib/modules | sort -V | tail -n1)"
initrd="/usr/lib/modules/${kver}/initramfs.img"
[[ -f "$initrd" ]] || die "initramfs mancante: $initrd"

shopt -s nullglob
libs=(/usr/lib/systemd/libsystemd-shared-*.so)
(( ${#libs[@]} == 1 )) || die "attesa una sola libsystemd-shared, trovate ${#libs[@]}"
lib="$(basename "${libs[0]}")"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
lsinitrd -f "usr/lib/systemd/${lib}" "$initrd" > "$tmp" 2>/dev/null || true
[[ -s "$tmp" ]] || die "usr/lib/systemd/${lib} non trovata nell'initramfs"
if grep -aqF birthDate "$tmp"; then
  die "birthDate presente nella ${lib} dentro l'initramfs: rigenerarlo dopo la sostituzione"
fi

echo "OK: nessuna traccia di birthDate (${#pkgs[@]} pacchetti, initramfs ${kver})"
