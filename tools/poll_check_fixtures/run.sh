#!/bin/bash
# Self-test for the --check-polls loop counter (tools/poll_loops.awk). No firmware build needed:
# each tools/poll_check_fixtures/*.txt is a saved `objdump -d --no-show-raw-insn` of one function
# with two header lines, `# need: N` (the `#N` of a poll entry) and `# expect: PASS|FAIL`.
# Prints one line per fixture and exits non-zero if any verdict differs from its expectation.
cd "$(dirname "$0")/../.." || exit 2
rc=0
for f in tools/poll_check_fixtures/*.txt; do
  need=$(sed -n 's/^# need: //p' "$f"); want=$(sed -n 's/^# expect: //p' "$f")
  hits=$(awk -f tools/poll_loops.awk "$f")
  if [ "$hits" -ge "$need" ]; then got=PASS; else got=FAIL; fi
  if [ "$got" = "$want" ]; then echo "ok   $(basename "$f") ($hits loops, need $need -> $got)"
  else echo "BAD  $(basename "$f") ($hits loops, need $need -> $got, expected $want)"; rc=1; fi
done
exit $rc
