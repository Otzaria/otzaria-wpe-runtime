#!/usr/bin/env bash
# Independent QA: published-size audit must not alter SDK source or mask failures.
set -euo pipefail
repo="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/sdk/lib" "$tmp/fake-bin" "$tmp/no-readelf" "$tmp/empty-sdk"
cat > "$tmp/lib.c" <<'C'
#include <stdio.h>
void wpe_qa_export(void) { puts("audit"); }
C
cc -shared -fPIC -g -o "$tmp/sdk/lib/libWPEWebKit-2.0.so.1.5.12" "$tmp/lib.c"
sha="$(sha256sum "$tmp/sdk/lib/libWPEWebKit-2.0.so.1.5.12" | cut -d' ' -f1)"
bash "$repo/audit-runtime-size.sh" "$tmp/sdk" > "$tmp/actual.tsv"
grep -q '^elf_count[[:space:]]*1$' "$tmp/actual.tsv"
before="$(awk -F '\t' '$1=="elf_bytes_before"{print $2}' "$tmp/actual.tsv")"
after="$(awk -F '\t' '$1=="elf_bytes_after_strip_unneeded"{print $2}' "$tmp/actual.tsv")"
test "$before" -gt "$after"
test "$(sha256sum "$tmp/sdk/lib/libWPEWebKit-2.0.so.1.5.12" | cut -d' ' -f1)" = "$sha"
printf '#!/bin/sh\nexit 41\n' > "$tmp/fake-bin/strip"
chmod +x "$tmp/fake-bin/strip"
if PATH="$tmp/fake-bin:$PATH" bash "$repo/audit-runtime-size.sh" "$tmp/sdk" >"$tmp/out" 2>&1; then
  echo 'audit incorrectly reported success when strip failed' >&2; exit 1
fi
grep -q 'strip failed for lib/libWPEWebKit' "$tmp/out"
rm "$tmp/fake-bin/strip"

# Missing tools, an empty SDK, or an incomplete traversal are not zero savings.
for tool in strip stat cp find mktemp python3 rm; do
  ln -s "$(command -v "$tool")" "$tmp/no-readelf/$tool"
done
if PATH="$tmp/no-readelf" "$BASH" "$repo/audit-runtime-size.sh" "$tmp/sdk" >"$tmp/out" 2>&1; then
  echo 'audit incorrectly reported success without readelf' >&2; exit 1
fi
grep -q 'required audit tool not found: readelf' "$tmp/out"
if bash "$repo/audit-runtime-size.sh" "$tmp/empty-sdk" >"$tmp/out" 2>&1; then
  echo 'audit incorrectly reported success for an empty SDK' >&2; exit 1
fi
grep -q 'no ELF files found in SDK' "$tmp/out"
cat > "$tmp/fake-bin/find" <<'SH'
#!/bin/sh
printf '%s\000' "$1/lib/libWPEWebKit-2.0.so.1.5.12"
exit 42
SH
chmod +x "$tmp/fake-bin/find"
if PATH="$tmp/fake-bin:$PATH" bash "$repo/audit-runtime-size.sh" "$tmp/sdk" >"$tmp/out" 2>&1; then
  echo 'audit incorrectly reported success after partial traversal' >&2; exit 1
fi
grep -q 'failed to enumerate SDK files' "$tmp/out"
test "$(sha256sum "$tmp/sdk/lib/libWPEWebKit-2.0.so.1.5.12" | cut -d' ' -f1)" = "$sha"
echo 'WPE SDK audit independent fixtures passed'
