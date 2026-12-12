#!/bin/sh
# Headless check of the drag data (no window, no mouse): mounts a zip, a tar.gz and a 7z through the GVFS archive
# backend, builds the drag content for a folder and a file, reads it as text/uri-list and copies what it names -
# what the file manager does on drop. Usage: test/run.sh PATCHED_FILE_ROLLER_SOURCE_TREE
set -eu
SRC=${1:?usage: test/run.sh PATCHED_FILE_ROLLER_SOURCE_TREE}
[ -f "$SRC/src/fr-dnd-gvfs.c" ] || { echo "FAIL: no $SRC/src/fr-dnd-gvfs.c - give a source tree with the patch applied" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/frdnd-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/data/d" && printf 'hello\n' > "$T/data/a.txt" && printf 'x\n' > "$T/data/d/b.txt"
: > "$T/config.h"    # fr-dnd-gvfs.c includes the build's config.h; it needs nothing from it
gcc -o "$T/dnd-test" "$(dirname "$0")/dnd-test.c" "$SRC/src/fr-dnd-gvfs.c" -I"$SRC/src" -I"$T" $(pkg-config --cflags --libs gtk4) 2> "$T/cc.log" \
	|| { echo "FAIL: the test does not compile:" >&2; sed "s/^/  /" "$T/cc.log" >&2; exit 2; }
(cd "$T/data" && zip -qr ../t.zip a.txt d && tar czf ../t.tar.gz a.txt d && { ! command -v 7z >/dev/null || 7z a -bd -bso0 ../t.7z a.txt d; })
rc=0
for a in "$T"/t.zip "$T"/t.tar.gz "$T"/t.7z; do
	[ -e "$a" ] || { echo "SKIP $(basename "$a") (no 7z)"; continue; }
	mkdir -p "$T/out-$(basename "$a")"
	if "$T/dnd-test" "$a" "$T/out-$(basename "$a")" > "$T/log" 2>&1 && cmp -s "$T/data/a.txt" "$T/out-$(basename "$a")/a.txt" && [ -d "$T/out-$(basename "$a")/d" ]
	then echo "PASS $(basename "$a")"; else echo "FAIL $(basename "$a"):"; sed 's/^/  /' "$T/log"; rc=1; fi
done
exit $rc
