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

dnf install -y --setopt=install_weak_deps=False rpm-build dnf5-plugins patch curl git-core python3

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

# Script che applica il revert ai sorgenti di Fedora. In systemd 262.x homectl.c usa il
# nuovo parser OPTION_*: gli hunk del commit non si applicano, quindi quel file si tratta
# a parte (si toglie solo il caso --birth-date). Tutto il resto resta con patch -R
# rigoroso: un hunk rifiutato = build fallita. Alla fine cerca tracce residue.
cat > "$topdir/SOURCES/noage-apply.py" <<'PYEOF'
#!/usr/bin/env python3
"""Rovescia il commit che ha aggiunto birthDate ai sorgenti di Fedora.

Uso, dalla radice dei sorgenti:  python3 -I noage-apply.py <commit.diff>
"""
import pathlib
import re
import subprocess
import sys

HOMECTL = "src/home/homectl.c"
RESIDUE = re.compile(r"birth[-_ ]?date", re.IGNORECASE)
RESIDUE_DIRS = ("src", "man", "test", "docs", "shell-completion", "units")


def die(msg):
    print(f"ERRORE: {msg}", file=sys.stderr)
    sys.exit(1)


def revert_diff(diff_path):
    diff = pathlib.Path(diff_path).read_text(encoding="utf-8")
    blocks = re.split(r"(?m)^(?=diff --git )", diff)
    files = [b for b in blocks if b.startswith("diff --git ")]
    keep = [b for b in files if not b.startswith(f"diff --git a/{HOMECTL} ")]
    if len(keep) != len(files) - 1:
        die(f"{HOMECTL} non compare esattamente una volta nel diff")
    res = subprocess.run(
        ["patch", "-R", "-p1", "-F3", "--no-backup-if-mismatch"],
        input="".join(keep), text=True, check=False)
    if res.returncode != 0:
        die("il revert non si applica pulito (hunk rifiutati sopra)")


def drop_homectl_option():
    path = pathlib.Path(HOMECTL)
    lines = path.read_text(encoding="utf-8").split("\n")
    starts = [i for i, l in enumerate(lines) if '"birth-date"' in l]
    if len(starts) != 1:
        die(f'{HOMECTL}: attesa una sola occorrenza di "birth-date", trovate {len(starts)}')
    s = starts[0]
    if not lines[s].lstrip().startswith("OPTION"):
        die(f"{HOMECTL}: la riga {s + 1} non e' l'inizio di un caso OPTION_*")
    indent = len(lines[s]) - len(lines[s].lstrip())
    e = next((i for i in range(s + 1, len(lines))
              if lines[i].strip() == "break;"
              and len(lines[i]) - len(lines[i].lstrip()) == indent + 8), None)
    if e is None:
        die(f"{HOMECTL}: fine del caso --birth-date non trovata")
    block = lines[s:e + 1]
    if not any("birthDate" in l for l in block):
        die(f"{HOMECTL}: il blocco individuato non tocca birthDate, non lo rimuovo")
    if any(re.match(r"\s*OPTION", l) for l in block[1:]):
        die(f"{HOMECTL}: il blocco individuato contiene altre opzioni, non lo rimuovo")
    end = e + 1
    if end < len(lines) and not lines[end].strip():
        end += 1
    del lines[s:end]
    path.write_text("\n".join(lines), encoding="utf-8")
    print(f"{HOMECTL}: rimosso il caso --birth-date ({e - s + 1} righe)")


def check_residue():
    hits = []
    for d in RESIDUE_DIRS:
        root = pathlib.Path(d)
        if not root.is_dir():
            continue
        for f in sorted(root.rglob("*")):
            if not f.is_file() or f.is_symlink():
                continue
            try:
                text = f.read_text(encoding="utf-8")
            except (UnicodeDecodeError, OSError):
                continue
            for n, line in enumerate(text.split("\n"), 1):
                if RESIDUE.search(line):
                    hits.append(f"{f}:{n}: {line.strip()}")
    if hits:
        print("\n".join(hits[:40]), file=sys.stderr)
        die(f"restano {len(hits)} riferimenti a birth date nei sorgenti")


def main():
    if len(sys.argv) != 2:
        die("uso: noage-apply.py <commit.diff>")
    revert_diff(sys.argv[1])
    drop_homectl_option()
    check_residue()
    print("OK: birthDate rimosso dai sorgenti")


main()
PYEOF

# Inietta nello spec: Source9000/9001 e l'esecuzione subito dopo %autosetup/%setup.
grep -qE '^Source[0-9]*:' "$spec" || die "nessuna riga Source nello spec"
sed -i '0,/^Source[0-9]*:/s//Source9000:       noage.patch\nSource9001:       noage-apply.py\n&/' "$spec"

line="$(grep -nE '^%(autosetup|setup)( |$)' "$spec" | head -n1 | cut -d: -f1 || true)"
[[ -n "$line" ]] || die "%autosetup/%setup non trovato nello spec"
if sed -n "${line}p" "$spec" | grep -q '\\$'; then
  die "la riga %autosetup continua su piu' righe: adattare lo script"
fi
sed -i "${line}a python3 -I %{SOURCE9001} %{SOURCE9000}" "$spec"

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
