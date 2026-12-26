#!/usr/bin/env bash
set -euo pipefail

#sed -i "s/grep -q runc/grep -q 'name: runc'/" /usr/bin/distrobox-create
#if ! grep -q "grep -q 'name: runc'" /usr/bin/distrobox-create; then
#  echo "::warning::patch distrobox-create non applicata (script cambiato a monte?)"
#  grep -n runc /usr/bin/distrobox-create || true
#fi

# Aggiornamento MANUALE: cambia versione E sha256 insieme (sha dal file .sha256
# della release o calcolato con sha256sum sul tarball scaricato).
STARSHIP_VER="1.28.1"
STARSHIP_SHA256="e37c84a07c3ed34da273934c2474380ddac1f1c67a6593051e8a938b04e3e168"

#ZED_VER="1.33.0"
#ZED_SHA256="6faf1458d6b77315b9db8d1e5d2ce8d38bf0b0ed31b70d546abc040760da3eba"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Scarica via HTTPS/TLS 1.3 e verifica lo SHA256: fetch_verify <url> <sha256> <file>
fetch_verify() {
  local url="$1" sha="$2" out="$3"
  curl -fsSL \
    --proto '=https' --proto-redir '=https' --tlsv1.3 \
    --retry 3 --retry-delay 2 --retry-connrefused \
    --connect-timeout 15 --max-time 300 \
    "$url" -o "$out"
  printf '%s  %s\n' "$sha" "$out" | sha256sum -c -
}

# ---------- Starship ----------
fetch_verify \
  "https://github.com/starship/starship/releases/download/v${STARSHIP_VER}/starship-x86_64-unknown-linux-musl.tar.gz" \
  "$STARSHIP_SHA256" "$tmp/starship.tar.gz"
tar -xzf "$tmp/starship.tar.gz" -C "$tmp" --no-same-owner starship
install -m 0755 "$tmp/starship" /usr/bin/starship
[[ "$(/usr/bin/starship --version)" == *"$STARSHIP_VER"* ]]

# ---------- Ghostty terminfo ----------
#if command -v infocmp >/dev/null 2>&1 && command -v tic >/dev/null 2>&1; then
#  if infocmp -x xterm-ghostty >/dev/null 2>&1; then
#    infocmp -x xterm-ghostty | tic -x -o /usr/share/terminfo -
#  else
#    echo "::warning::terminfo xterm-ghostty non trovato in build"
#  fi
#else
#  echo "::warning::infocmp o tic assenti: salto la compilazione del terminfo di Ghostty"
#fi

# ---------- RediWM ----------
# Release precompilata, senza install.sh (compila da sorgente se mancano gli asset
# e rifiuta di girare come root senza sudo). Aggiorna versione E sha256 insieme.
#REDIWM_VER="0.4.1"
#REDIWM_SHA256="4e61bb5ee0c8e71ec674bb3e623235dfc0b460d175922ca3e83217bd10815199"
#fetch_verify \
#  "https://github.com/oxydizer/rediwm/releases/download/v${REDIWM_VER}/rediwm-fedora-x86_64.tar.gz" \
#  "$REDIWM_SHA256" "$tmp/rediwm.tar.gz"
#mkdir "$tmp/rediwm"
#tar -xzf "$tmp/rediwm.tar.gz" -C "$tmp/rediwm" --strip-components=1 --no-same-owner
# solo dipendenze di runtime, niente compilazione
#mapfile -t rediwm_deps < <(grep -Ev '^(#|$)' "$tmp/rediwm/DEPENDS")
#dnf install -y "${rediwm_deps[@]}"
#sh "$tmp/rediwm/scripts/install-session-root.sh" \
#  "$tmp/rediwm" "$tmp/rediwm/zig-out/release-safe" no
# librerie dinamiche mancanti: in un'immagine immutabile e' un errore
#missing="$(ldd /usr/local/bin/rediwm* 2>&1 | grep 'not found' || true)"
#if [[ -n "$missing" ]]; then
#  echo "::error::librerie mancanti per RediWM:"
#  echo "$missing"
#  exit 1
#fi
#if [[ -L /usr/local ]]; then
#  echo "::warning::/usr/local punta a $(readlink -f /usr/local): controlla che RediWM si aggiorni con bootc"
#fi

# ---------- Zed ----------
#fetch_verify \
#  "https://github.com/zed-industries/zed/releases/download/v${ZED_VER}/zed-linux-x86_64.tar.gz" \
#  "$ZED_SHA256" "$tmp/zed.tar.gz"
#
#tar -xzf "$tmp/zed.tar.gz" -C "$tmp" --no-same-owner
#[[ -x "$tmp/zed.app/libexec/zed-editor" ]] \
#  || { echo "::error::zed.app/libexec/zed-editor mancante nel tarball"; exit 1; }
#
# /usr/lib e non /opt: su immagini ostree/bootc /opt e' un link a /var/opt
#rm -rf /usr/lib/zed.app
#cp -a "$tmp/zed.app" /usr/lib/zed.app
#
# Wrapper al posto del symlink: disattiva l'updater interno (/usr e' in sola lettura)
#cat > /usr/bin/zed <<'WRAP'
#!/bin/sh
#export ZED_UPDATE_EXPLANATION="Gestito dall'immagine: aggiorna con bootc"
#exec /usr/lib/zed.app/bin/zed "$@"
#WRAP
#chmod 0755 /usr/bin/zed
#
# desktop file e icone (il nome del .desktop puo' variare)
#if [[ -d /usr/lib/zed.app/share ]]; then
#  cp -a /usr/lib/zed.app/share/. /usr/share/
#fi
#compgen -G "/usr/share/applications/*[zZ]ed*.desktop" >/dev/null \
#  || echo "::warning::nessun desktop file di Zed trovato in /usr/share/applications"
#
# librerie dinamiche mancanti: in un'immagine immutabile e' un errore
#missing="$(ldd /usr/lib/zed.app/libexec/zed-editor 2>&1 | grep 'not found' || true)"
#if [[ -n "$missing" ]]; then
#  echo "::error::librerie mancanti per Zed:"
#  echo "$missing"
#  exit 1
#fi
#
# --version puo' richiedere display/HOME in build: fallback a un test di eseguibilita'
#if ! zed_out="$(HOME="$tmp" /usr/bin/zed --version 2>/dev/null)" || [[ "$zed_out" != *"$ZED_VER"* ]]; then
#  echo "::warning::zed --version non verificabile in build, controllo solo l'eseguibile"
#  test -x /usr/lib/zed.app/libexec/zed-editor
#fi
#
#if command -v gtk-update-icon-cache >/dev/null 2>&1; then
#  gtk-update-icon-cache -f -t /usr/share/icons/hicolor
#else
#  echo "::warning::gtk-update-icon-cache assente: elimino la cache di hicolor"
#  rm -f /usr/share/icons/hicolor/icon-theme.cache
#fi
#update-desktop-database /usr/share/applications 2>/dev/null || true
