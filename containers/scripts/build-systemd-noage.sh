#!/usr/bin/env bash
# build-systemd-noage.sh - ricompila l'SRPM systemd di Fedora senza il campo birthDate.
#
# Gira in uno stadio basato su fedora-bootc (ha i repo e dnf); la rootfs dell'immagine
# da patchare e' montata in sola lettura su /target e serve a due cose:
#   1. leggere la versione esatta di systemd installata (si scarica l'SRPM corrispondente);
#   2. sapere quali sottopacchetti sono installati (si producono solo quelli).
#
# Il revert e' quello del commit upstream che ha aggiunto birthDate (lo stesso che usa
# Liberated systemd), applicato ai sorgenti di Fedora con patch -R. Se non si applica
# pulito o se birthDate resta nei sorgenti, la build FALLISCE: niente immagini a meta'.
#
# Uscita: /out/*.rpm
set -euo pipefail

NOAGE_COMMIT="${NOAGE_COMMIT:-acb6624fa19ddd68f9433fb0838db119fe18c3ed}"
# sha256 di https://github.com/systemd/systemd/commit/<commit>.diff
# Calcolalo con:  curl -fsSL https://github.com/systemd/systemd/commit/<commit>.diff | sha256sum
# e incolla l'hash qui sotto (tra le virgolette finali).
NOAGE_PATCH_SHA256="${NOAGE_PATCH_SHA256:-0f6c5bd76042efb950f9116aae755b2b226fe8efed2c2b02cc7e0c6de02d7382}"
NOAGE_TAG="${NOAGE_TAG:-noage}"

root=/target
work=/tmp/noage
topdir="$work/rpmbuild"
out=/out

die() { printf 'ERRORE: %s\n' "$*" >&2; exit 1; }

mkdir -p "$work" "$out"

# Se il revert non si applica, stampa quanto serve per capire perche' (file .rej,
# patch di Fedora che toccano gli stessi file, stato attuale del codice).
diagnose() {
  set +e
  echo "================ DIAGNOSTICA REVERT ================"
  echo "--- file .rej:"
  find "$topdir/BUILD" -name '*.rej' | while IFS= read -r f; do
    echo "##### $f"; cat "$f"
  done
  echo "--- patch di Fedora che toccano i file in errore (prime 40 righe):"
  find "$topdir/SOURCES" -name '*.patch' ! -name noage.patch \
      -exec grep -lE 'src/home/homectl\.c|src/basic/time-util\.h' {} + \
    | while IFS= read -r p; do echo "##### $p"; head -n 40 "$p"; done
  echo "--- stato attuale di homectl.c e time-util.h:"
  find "$topdir/BUILD" \( -path '*src/home/homectl.c' -o -path '*src/basic/time-util.h' \) \
    | while IFS= read -r f; do
        echo "##### $f"
        grep -n -i -B2 -A2 'birth' "$f"
        grep -n -E 'getopt_long|OPTION|parse_argv' "$f" | head -n 20
      done
  echo "====================================================="
}

evr="$(rpm --root "$root" -q --qf '%{VERSION}-%{RELEASE}' systemd)" \
  || die "systemd non risulta installato in $root"
[[ -n "$evr" ]] || die "versione di systemd non determinata"
dist="$(rpm --root "$root" -q --qf '%{RELEASE}' systemd | sed -E 's/^[^.]*//')"
[[ -n "$dist" ]] || die "suffisso dist non determinato (release senza .fcNN?)"
newdist="${dist}.${NOAGE_TAG}"
echo "systemd nell'immagine: ${evr} -> si produce release con dist '${newdist}'"

# Tutti i pacchetti installati che nascono dall'SRPM systemd (libs, udev, boot-unsigned...).
mapfile -t names < <(
  rpm --root "$root" -qa --qf '%{NAME} %{SOURCERPM}\n' \
    | awk '$2 ~ /^systemd-[0-9]/ {print $1}' | sort -u
)
(( ${#names[@]} > 0 )) || die "nessun pacchetto dell'SRPM systemd trovato in $root"
printf 'pacchetti da sostituire: %s\n' "${names[*]}"

dnf install -y --setopt=install_weak_deps=False rpm-build dnf5-plugins patch curl git-core

# SRPM esatto dell'immagine. Se i repo hanno gia' una versione piu' nuova, la base e' vecchia.
dnf download --source --destdir "$work/srpm" --enable-repo='*-source' "systemd-${evr}" \
  || die "SRPM systemd-${evr} non trovato nei repo source: ricostruisci prima la base/immagine"
srpm="$(find "$work/srpm" -name 'systemd-*.src.rpm' | head -n1)"
[[ -n "$srpm" ]] || die "SRPM non scaricato"

# _topdir e dist devono valere anche per dnf builddep (che legge lo spec con le macro
# predefinite e non trova i file inclusi, es. triggers.systemd).
# /root e' un link a var/roothome, inesistente nel container: si usa una HOME propria.
export HOME="$work/home"
mkdir -p "$HOME"
cat > "$HOME/.rpmmacros" <<EOF
%_topdir $topdir
%dist ${newdist}
EOF

rpm -ivh "$srpm"
spec="$topdir/SPECS/systemd.spec"
[[ -f "$spec" ]] || die "systemd.spec non trovato dopo l'installazione dell'SRPM"

# Patch upstream da rovesciare.
curl -fsSL --proto '=https' --tlsv1.2 \
  "https://github.com/systemd/systemd/commit/${NOAGE_COMMIT}.diff" -o "$work/noage.patch"
if [[ -n "$NOAGE_PATCH_SHA256" ]]; then
  printf '%s  %s\n' "$NOAGE_PATCH_SHA256" "$work/noage.patch" | sha256sum -c -
else
  echo "::warning::NOAGE_PATCH_SHA256 non impostato: la patch scaricata non e' verificata"
fi
grep -q birthDate "$work/noage.patch" || die "la patch scaricata non menziona birthDate: commit sbagliato?"
cp "$work/noage.patch" "$topdir/SOURCES/noage.patch"

# Inietta nello spec: Source9000 e il revert subito dopo %autosetup/%setup.
grep -qE '^Source[0-9]*:' "$spec" || die "nessuna riga Source nello spec"
sed -i '0,/^Source[0-9]*:/s//Source9000:       noage.patch\n&/' "$spec"

line="$(grep -nE '^%(autosetup|setup)( |$)' "$spec" | head -n1 | cut -d: -f1 || true)"
[[ -n "$line" ]] || die "%autosetup/%setup non trovato nello spec"
if sed -n "${line}p" "$spec" | grep -q '\\$'; then
  die "la riga %autosetup continua su piu' righe: adattare lo script"
fi
sed -i "${line}a patch -R -p1 --no-backup-if-mismatch < %{SOURCE9000}" "$spec"

# Prova del solo %prep (estrae i sorgenti, applica le patch di Fedora e il revert):
# se fallisce lo si vede subito, senza scaricare le dipendenze di build.
if ! rpmbuild -bp --nodeps "$spec"; then
  diagnose
  die "il revert di birthDate non si applica ai sorgenti di questa versione (vedi diagnostica sopra)"
fi

dnf builddep -y --setopt=install_weak_deps=False "$spec"

rpmbuild -bb --nocheck \
  --define "_topdir $topdir" \
  --define "dist ${newdist}" \
  "$spec"

# Controllo sui sorgenti effettivamente compilati.
if grep -rIlq birthDate "$topdir/BUILD"; then
  grep -rIl birthDate "$topdir/BUILD" | head -n 20 >&2
  die "birthDate e' ancora presente nei sorgenti compilati: il revert non basta su questa versione"
fi

# Raccoglie solo gli RPM dei pacchetti realmente installati nell'immagine.
declare -A want=() got=()
for n in "${names[@]}"; do want["$n"]=1; done
while IFS= read -r -d '' f; do
  n="$(rpm -qp --qf '%{NAME}' "$f")"
  if [[ -n "${want[$n]:-}" ]]; then
    cp "$f" "$out/"
    got["$n"]=1
  fi
done < <(find "$topdir/RPMS" -name '*.rpm' -print0)

for n in "${names[@]}"; do
  [[ -n "${got[$n]:-}" ]] || die "pacchetto installato ma non prodotto dalla build: $n"
done

echo "OK: RPM prodotti in $out"
ls -l "$out"
