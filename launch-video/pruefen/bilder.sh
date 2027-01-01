#!/bin/zsh
# bilder.sh <Sekunde …> – Standbilder des Films nach out/bilder, für die Prüfung
cd ${0:a:h}/..; B=/tmp/oskar-film-bundle; rm -rf $B; npx remotion bundle src/index.ts --out-dir=$B --log=error >/dev/null || exit 1
mkdir -p out/bilder
print -l $@ | xargs -P 3 -I{} sh -c 'npx remotion still --timeout=20000 '$B' Film out/bilder/$(printf %05.2f {}).png --frame=$(python3 -c "print(round({}*60))") --log=error >/dev/null'
