#!/bin/bash
# SPDX-License-Identifier: MIT
# Run from a checksummed experimental bundle on the DE10-Nano.
set -euo pipefail

readonly native_mhz=125
case ${DATA_WIDTH:-32} in
  32) abi=6 ;;
  48) abi=1584 ;;
  *) echo "Invalid DE10-Nano DATA_WIDTH" >&2; exit 2 ;;
esac

check_clocks() {
  awk -v core="$1" -v internal="$2" -v mode="${3:-setup}" \
      -v native="$native_mhz" -v stamp="$PP_STAMP" -v abi="$abi" -v summary="$logfile" '
    function near(value, expected) {
      return value >= expected-0.1 && value <= expected+0.1
    }
    function fail(msg) {
      print msg >"/dev/stderr"; failed=1; exit 1
    }
    BEGIN {
      if (mode=="reset") tag="After S2F: "
      if (mode=="int") tag="After int_clk: "
    }
    {
      progress = /^(Running |SUCCESS$|Restoring |After S2F: freq_meter:|Fatal:|Timeout:|FAILED:)/
      line = tag $0
      if (mode=="reset") { print line >"/dev/stderr"; fflush() }
      else if (mode!="sweep" || progress) { print line; fflush() }
      if (progress || /^(Bitstream timestamp:|freq_meter:|core_clk=|int_clk=|After int_clk: freq_meter:)/) {
        print line >>summary; fflush(summary)
      }
    }
    /^(Fatal:|Timeout:|FAILED:)/ { failed=1 }
    /^SUCCESS$/ { success=1 }
    /^Running \.\/test/ { tests++ }
    /^Bitstream timestamp:/ {
      if ($0 != "Bitstream timestamp: " stamp ", ABI version: " abi)
        fail("Unexpected bitstream timestamp or ABI: " $0)
      seen++
    }
    $1=="freq_meter:" && ($2=="core_clk" || $2=="int_clk" || $2=="streamer_clk") {
      expected=($2=="core_clk" ? core : internal)
      gsub(/\047/, "", $3) # frequency formatter groups fractional digits with apostrophes
      if (mode=="reset" && near($3+0,native)) expected=native
      if ($4!="MHz" || !near($3+0,expected)) fail("Clock mismatch: " $0 ", expected " expected " MHz")
      rate[$2]=expected
    }
    /^(core|int)_clk=/ {
      split($1,p,"="); gsub(/_|Hz/,"",p[2])
      expected=(p[1]=="core_clk" ? core : internal)
      if (p[2]+0 != 1000000*expected) fail("PLL register mismatch: " $0)
      readback[p[1]]++
    }
    END {
      if (failed) exit 1
      if (!seen || !rate["core_clk"] || !rate["int_clk"] || !rate["streamer_clk"])
        fail("Missing bitstream or frequency-meter report")
      if (mode=="readback" && (!readback["core_clk"] || !readback["int_clk"]))
        fail("Missing PLL register readback")
      if (mode=="sweep" && (!success || !tests)) fail("Incomplete board sweep")
      if (mode=="reset") {
        if (rate["int_clk"]!=rate["streamer_clk"]) fail("Streamer does not follow int_clk after reset")
        print rate["core_clk"], rate["int_clk"]
      }
    }'
}

select_rate() {
  local core=$1 internal=$2
  # When slowing down, lower the consumer clock before the producer.
  if [[ $internal != "$PP_MHZ" ]]; then
    echo "Restoring int_clk to $PP_MHZ MHz"
    ./pptool -quiet -int_pll "${PP_MHZ}M" 2>&1 | check_clocks "$core" "$PP_MHZ" int
  fi
  if [[ $core != "$PP_MHZ" ]]; then
    echo "Restoring core_clk to $PP_MHZ MHz"
    ./pptool -quiet -core_pll "${PP_MHZ}M" 2>&1 | check_clocks "$PP_MHZ" "$PP_MHZ"
  fi
  ./pptool 2>&1 | check_clocks "$PP_MHZ" "$PP_MHZ" readback
}

# On the test PATH only: testqout calls ppreset, which can restore either
# PLL to the fitted profile. Invoke the real command by absolute path.
if [[ ${0##*/} == ppreset ]]; then
  cd "${PP_BUNDLE:?}"
  logfile="${PP_TRIAL_DIR:?}/resets.log"
  rates=$(./ppreset -quiet "$@" 2>&1 | check_clocks "$PP_MHZ" "$PP_MHZ" reset)
  read -r core internal <<< "$rates"
  select_rate "$core" "$internal"
  exit 0
fi

if [[ ! ${1:-} =~ ^[0-9]+$ || ! ${2:-all} =~ ^(100|125|all)$ || $# -gt 3 ||
      ( $# == 3 && $3 != setup-only ) ]]; then
  echo "Usage: board.sh SYSID_TIMESTAMP [all|100|125] [setup-only]" >&2
  exit 2
fi
export TZ=UTC0 LC_ALL=C PP_BUNDLE="$PWD"
# Non-interactive SSH sessions do not source the board's login profile.
export PYTHONPATH="/home/root/python:/home/root/python/build${PYTHONPATH:+:$PYTHONPATH}"
unset PP_CORE_PLL PP_INT_PLL PP_RESET_FPGA PP_INT_CLK PP_EXT_CLK PP_CLK PP_FREQ_RESCALE
replay="$(dirname "$(readlink -f "$0")")/replay.py"
if [[ ${3:-} != setup-only && ! -r $replay ]]; then
  echo "Missing board replay test: $replay" >&2
  exit 2
fi
PP_STAMP=$(date -u -d "@$1" '+%b %e %Y %H:%M:%S')
export PP_STAMP
sha256sum -c SHA256SUMS
images=(*.rbf)
[[ ${#images[@]} == 1 && -f ${images[0]} && -x ./pptool && -x ./ppreset ]]
grep -Fqx "$(sha256sum "${images[0]}")" SHA256SUMS
rates=(100 125)
if [[ ${2:-all} != all ]]; then rates=("$2"); fi
status=0
for PP_MHZ in "${rates[@]}"; do
  PP_TRIAL_DIR=$(mktemp -d "/var/volatile/pp-$PP_MHZ.XXXXXX")
  export PP_MHZ PP_TRIAL_DIR
  logfile="$PP_TRIAL_DIR/clocks.log"
  echo "Clock checks and results: $PP_TRIAL_DIR"
  date -u '+%Y-%m-%d %H:%M:%S UTC' | tee "$logfile"
  ln -s "$(readlink -f "$0")" "$PP_TRIAL_DIR/ppreset"
  FPGA-writeConfig -f "${images[0]}"
  ./pptool -quiet -int_clk 2>&1 | check_clocks "$native_mhz" "$native_mhz"
  select_rate "$native_mhz" "$native_mhz"
  "$PP_TRIAL_DIR/ppreset" 2>&1 | check_clocks "$PP_MHZ" "$PP_MHZ" readback
  echo "Verified $PP_MHZ MHz: both PLL readbacks and three measured clocks after S2F reset."
  if [[ ${3:-} == setup-only ]]; then continue; fi
  echo "Starting $PP_MHZ MHz sweep"
  if ! python3 -B "$replay" 2>&1 | tee "$PP_TRIAL_DIR/replay.log" | check_clocks "$PP_MHZ" "$PP_MHZ"; then
    echo "Long replay failed at $PP_MHZ MHz; resetting before the standard tests." >&2
    status=1
    "$PP_TRIAL_DIR/ppreset" 2>&1 | check_clocks "$PP_MHZ" "$PP_MHZ" readback
  fi
  rc=0
  PATH="$PP_TRIAL_DIR:$PWD:$PATH" /home/root/run_all_tests 2>&1 |
    check_clocks "$PP_MHZ" "$PP_MHZ" sweep || rc=$?
  logs=/var/volatile/pulsepins-test-logs
  reports=()
  while read -r name; do
    [[ -f $logs/report.$name ]] && reports+=("report.$name")
  done < <(awk '/^Running \.\/test/ {sub(/^\.\//,"",$2); print $2}' "$logfile")
  if (( ${#reports[@]} )); then
    tar -czf "$PP_TRIAL_DIR/reports.tar.gz" -C "$logs" "${reports[@]}"
  fi
  if (( rc )); then
    echo "Sweep failed (exit $rc); see $PP_TRIAL_DIR and $logs" >&2
    status=$rc
    continue
  fi
  ./pptool 2>&1 | check_clocks "$PP_MHZ" "$PP_MHZ" readback
  echo "Completed $PP_MHZ MHz standard tests. Clock log: $logfile"
done
exit "$status"
