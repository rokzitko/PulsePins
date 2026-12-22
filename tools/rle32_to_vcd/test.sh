#!/usr/bin/env bash
set -euo pipefail

# Assumes ./rle32_to_vcd is already built and executable.

BIN="${1:-./rle32_to_vcd}"
OUT="test_out.vcd"
width=${DATA_WIDTH:-32}
mask=$(printf '%*s' "$((width / 4))" '' | tr ' ' f)
pattern=89abcdef12345678
sample=${pattern: -${#mask}}

if [[ ! -x "$BIN" ]]; then
  echo "ERROR: binary not found or not executable: $BIN" >&2
  exit 2
fi

echo "[1/3] Generate RLE stimulus and convert to VCD"
cat > test_rle.txt <<EOF
# value runlen
0x00000000 3
0x$mask 2
0x$sample 4
0x$sample 1   # same value again (still should emit at boundary)
0x00000001 5
EOF

# dt=1, timescale=1ns
"$BIN" "$OUT" 1 1ns < test_rle.txt

echo "[2/3] Sanity checks"
grep -q '^\$timescale 1ns \$end$' "$OUT"
grep -Fxq "\$var wire $width b bus$width \$end" "$OUT"
grep -q '^#0$' "$OUT"

# Expected time markers:
# 0, 3, 5, 9, 10, 15
for t in 0 3 5 9 10 15; do
  grep -q "^#${t}$" "$OUT"
done

# Value lines
for value in 0 "0x$mask" "0x$sample" 1; do
  bits=$(python3 -c "print(format($value, '0${width}b'))")
  grep -Fxq "b$bits b" "$OUT"
done
if "$BIN" /dev/null <<<"0x1$mask 1" 2>/dev/null; then
  echo "ERROR: oversized sample accepted" >&2
  exit 1
fi

echo "[3/3] OK"
echo "Generated: $OUT"
echo "Tip: open with GTKWave: gtkwave $OUT"
