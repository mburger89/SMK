# Counts the real loops in one function's objdump text (objdump -d --no-show-raw-insn of exactly
# that function's address range, ARM Thumb or RISC-V). Prints the number of DISTINCT back-edge
# targets that close a real loop. Used by tools/build_all.sh --check-polls and by
# tools/poll_check_fixtures/run.sh, so the rule lives in one place.
#
# A backward branch (target address inside the function and below the branch) closes a loop when:
#   - it is conditional (b<cond>, cbz, cbnz, beq/bne/blt[u]/bge[u]/beqz/bnez/..., c.beqz, c.bnez); or
#   - it is a plain `b`/`b.n`/`b.w`/`j`/`c.j` and, walking forward from its target, the first
#     control transfer that is not a call (bl/blx/jal ra/jalr ra/call) is a conditional branch.
#     A return (bx, pop {..pc}, ret, mret), another unconditional branch or an indirect jump means
#     the "back edge" only jumps to a shared merge/return block, which is not a loop.
function hex(s,   i, c, v) { v = 0; s = tolower(s); sub(/^0x/, "", s)
  for (i = 1; i <= length(s); i++) { c = index("0123456789abcdef", substr(s, i, 1))
    if (c == 0) return -1; v = v * 16 + c - 1 }
  return v }
function is_cond(m) {
  # A pop/bx/ldr inside a Thumb IT block (`itt cs; popcs {..pc}`) is a conditional return: it is
  # the loop's exit test, the same as a forward b<cond>.
  if (m ~ /^(pop|bx|ldr)(eq|ne|cs|hs|cc|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le)(\.n|\.w)?$/) return 1
  return m ~ /^(b(ne|eq|cc|cs|hs|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le)|cbz|cbnz)(\.n|\.w)?$/ ||
         m ~ /^(c\.)?b(eq|ne|lt|ltu|ge|geu|gt|gtu|le|leu|eqz|nez|gez|ltz|lez|gtz)$/
}
function is_plain(m) { return m ~ /^(b|j|c\.j)(\.n|\.w)?$/ }
# A call returns to the next instruction, so it does not end the walk.
function is_call(m, o) {
  if (m ~ /^(bl|blx|call|c\.jal|c\.jalr)$/) return 1
  if (m == "jal" && o !~ /^(zero|x0)[ ,]/) return 1   # `jal ra,..` (or a bare `jal addr`); `jal zero,..` is a jump
  # objdump prints `jalr ra,off(rs)` as `jalr off(rs)` or `jalr rs` (rd = ra implied); only an explicit
  # `jalr zero,..`/`jalr x0,..` (or the `jr` mnemonic) is a plain jump.
  if (m == "jalr" && o !~ /^(zero|x0)[ ,]/) return 1
  return 0
}
# Any control transfer: branches, jumps, returns, and writes of pc.
function is_xfer(m, o) {
  if (is_cond(m) || is_plain(m) || is_call(m, o)) return 1
  if (m ~ /^(bx|bxj|jr|jalr|jal|c\.jr|ret|mret|sret|tail)$/) return 1
  if (m ~ /^(pop|ldm[a-z]*)(\.n|\.w)?$/ && o ~ /[{ ,]pc[ ,}]/) return 1
  if (m ~ /^(ldr|mov|movs)(\.n|\.w)?$/ && o ~ /^pc[ ,]/) return 1
  return 0
}
/^ *[0-9a-f]+:/ {
  n++; a = $1; sub(/:$/, "", a); addr[n] = hex(a); mn[n] = $2
  line = $0; sub(/<.*/, "", line); sub(/[ \t]+$/, "", line)
  p = index(line, $2); ops[n] = substr(line, p + length($2)); sub(/^[ \t]+/, "", ops[n])
  idx[addr[n]] = n
}
END {
  if (n == 0) { print 0; exit }
  lo = addr[1]
  for (i = 1; i <= n; i++) {
    m = mn[i]
    if (!is_cond(m) && !is_plain(m)) continue
    t = split(ops[i], tok, /[ \t,]+/); tg = hex(tok[t])
    if (tg < lo || tg >= addr[i]) continue
    if (!(tg in idx)) continue
    ok = is_cond(m)
    if (!ok) {
      for (j = idx[tg]; j <= n; j++) {
        if (is_call(mn[j], ops[j]) || !is_xfer(mn[j], ops[j])) continue
        ok = is_cond(mn[j]); break
      }
    }
    if (ok) seen[tg] = 1
  }
  c = 0; for (k in seen) c++
  print c
}
