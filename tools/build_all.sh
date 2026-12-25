#!/bin/bash
# tools/build_all.sh — the gate every phase of the Swift 6.4 adoption must pass.
# Clean-builds all 12 targets into build_gate/<target> (never touches your
# own build*/ dirs), runs host tests, records sizes and exported symbols.
# Written for macOS /bin/bash 3.2: no associative arrays.
set -euo pipefail
cd "$(dirname "$0")/.."

NOTES=docs/superpowers/notes/swift64-sizes.md
ALL=(esp32c6 pico pico_w pico2 pico2_w smk_kbd_rp2040 nrf52840dk feather_nrf52840 samd21 stm32f4 stm32wb ortho60_rp2040)
TARGETS=("${ALL[@]}")
LABEL="$(git rev-parse --short HEAD)"; BASELINE=""; CHECK_POLLS=0; SYMBASE=0; ESP_SIZE=0
# Row the +2 % size check compares against: recorded after the RM2 radio boards landed (2026-12-24),
# on the SDK commits pinned in CLAUDE.md (Prerequisites → "Pinned SDK versions"). 6.4.2-bonds, the
# previous default, stays in the sizes file as a reference row.
AGAINST="6.4.2-rm2"
while [ $# -gt 0 ]; do
  case "$1" in
    --baseline) BASELINE="$2"; LABEL="$2"; shift 2 ;;
    --label) LABEL="$2"; shift 2 ;;
    --against) AGAINST="$2"; shift 2 ;;
    --only) IFS=, read -r -a TARGETS <<< "$2"; shift 2 ;;
    --check-polls) CHECK_POLLS=1; shift ;;
    --symbols-baseline) SYMBASE=1; shift ;;
    --esp-size) ESP_SIZE=1; shift ;;   # also build esp32c6 with tools/sdkconfig.size; informational row
    *) echo "unknown arg $1" >&2; exit 2 ;;
  esac
done

ARM=/opt/homebrew/opt/arm-gcc-bin@14/bin; export PATH="$ARM:$PATH"
ESPBIN=$(ls -d "$HOME"/.espressif/tools/riscv32-esp-elf/*/riscv32-esp-elf/bin 2>/dev/null | head -1)
: "${PICO_SDK_PATH:=$HOME/pico-sdk}" "${TINYUSB_PATH:=$HOME/tinyusb}" "${CMSIS_CORE_PATH:=$HOME/CMSIS_6}"
: "${CMSIS_F4_PATH:=$HOME/cmsis-device-f4}" "${CMSIS_WB_PATH:=$HOME/cmsis-device-wb}" "${BTSTACK_PATH:=$HOME/btstack}"
: "${NRF5_SDK_PATH:=$HOME/nRF5_SDK}" "${NRFXLIB_PATH:=$HOME/sdk-nrfxlib}"
export PICO_SDK_PATH TINYUSB_PATH CMSIS_CORE_PATH CMSIS_F4_PATH CMSIS_WB_PATH BTSTACK_PATH NRF5_SDK_PATH NRFXLIB_PATH
GCC=(-DCMAKE_C_COMPILER=$ARM/arm-none-eabi-gcc -DCMAKE_CXX_COMPILER=$ARM/arm-none-eabi-g++ -DCMAKE_ASM_COMPILER=$ARM/arm-none-eabi-gcc)

elf_of() {
  case $1 in
    esp32c6|esp32c6_idle) echo build_gate/$1/my_swift_keyboard.elf ;;
    pico|pico_w|pico2|pico2_w|smk_kbd_rp2040|ortho60_rp2040) echo build_gate/$1/smk_rp2040.elf ;;
    nrf52840dk|feather_nrf52840) echo build_gate/$1/smk_nrf52840 ;;
    *) echo build_gate/$1/smk_$1 ;;
  esac
}
# Real static SRAM: ALLOC sections whose address is in RAM (ARM: 0x2xxxxxxx; esp32c6: .dram0.* —
# not .flash_rodata_dummy, which `size -B` counts as 512 KB of bss). Informational only: the gated
# "ram" figure stays data+bss so rows stay comparable. On RP2040/RP2350 it includes the .data
# section that `size -B` files under text (it is flagged READONLY,CODE).
sram_of() {
  if [ "$1" = esp32c6 ]; then
    "$(tool_of "$1" size)" -A "$(elf_of "$1")" | awk '$1 ~ /^\.dram0\./ {s += $2} END {print s + 0}'
  else
    "$(tool_of "$1" size)" -A "$(elf_of "$1")" | awk '$3 >= 536870912 && $3 < 805306368 {s += $2} END {print s + 0}'
  fi
}
tool_of() { if [ "$1" = esp32c6 ] || [ "$1" = esp32c6_idle ]; then echo "$ESPBIN/riscv32-esp-elf-$2"; else echo "$ARM/arm-none-eabi-$2"; fi; }

build_one() {
  local t=$1 d=build_gate/$1
  rm -rf "$d"; mkdir -p build_gate
  case $t in
    esp32c6)
      ( . "$HOME/.espressif/v6.0.1/esp-idf/export.sh" >/dev/null
        # SDKCONFIG inside the build dir: the gate must not read (or be fooled by) a stale,
        # git-ignored root ./sdkconfig, which would make sdkconfig.defaults edits inert.
        idf.py -B "$d" -DIDF_TARGET=esp32c6 -DSDKCONFIG="$PWD/$d/sdkconfig" build ) >"$d.log" 2>&1 ;;
    pico|pico_w|pico2|pico2_w|smk_kbd_rp2040|ortho60_rp2040)
      local pb=$t; case $t in smk_kbd_rp2040|ortho60_rp2040) pb=pico_w ;; esac
      { cmake -G Ninja -S ports/rp2040 -B "$d" -DPICO_BOARD=$pb -DSMK_TARGET_BOARD=$t "${GCC[@]}" && ninja -C "$d"; } >"$d.log" 2>&1 ;;
    nrf52840dk|feather_nrf52840)
      { cmake -G Ninja -S ports/nrf52840 -B "$d" -DSMK_TARGET_BOARD=$t && ninja -C "$d"; } >"$d.log" 2>&1 ;;
    samd21|stm32f4|stm32wb)
      { cmake -G Ninja -S ports/$t -B "$d" && ninja -C "$d"; } >"$d.log" 2>&1 ;;
  esac
}

fail=0; FLASH=(); RAM=()
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  if build_one "$t" && [ -f "$(elf_of "$t")" ]; then
    elf=$(elf_of "$t")
    read -r f r < <("$(tool_of "$t" size)" -B "$elf" | awk 'NR==2 {print $1+$2, $2+$3}')
    FLASH[$i]=$f; RAM[$i]=$r
    "$(tool_of "$t" nm)" -g --defined-only "$elf" | awk '{print $NF}' | sort > "build_gate/$t/symbols.txt"
    [ $SYMBASE = 1 ] && cp "build_gate/$t/symbols.txt" "docs/superpowers/notes/symbols-$t.txt"
    echo "PASS build $t  flash=$f ram=$r sram=$(sram_of "$t")"
  else
    echo "FAIL build $t  (see build_gate/$t.log)"; fail=1; FLASH[$i]=FAIL; RAM[$i]=FAIL
  fi
done

# SysTick_Handler on the four SysTick ports (ports/common/SysTickClock.swift) must be our strong
# definition: the startup files ship a weak default, and nm prints that as W. A W here means the
# ms clock never ticks.
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  case $t in nrf52840dk|feather_nrf52840|stm32f4|stm32wb|samd21) ;; *) continue ;; esac
  [ "${FLASH[$i]}" = FAIL ] && continue
  ty=$("$(tool_of "$t" nm)" "$(elf_of "$t")" | awk '$NF=="SysTick_Handler" {print $2}')
  if [ "$ty" = T ]; then echo "PASS systick $t SysTick_Handler is a strong definition"
  else echo "FAIL systick $t SysTick_Handler nm type '${ty:-missing}', expected T (weak startup default linked?)"; fail=1; fi
done

# The stack-protector canary seed (ports/common/StackGuard.swift, ports/<port>/StackGuardSeed.swift) must
# be linked on the five hand-rolled ARM builds and the six RP2040-family builds: main() stores smk_stack_guard_seed() into
# __stack_chk_guard, which is otherwise a constant-0 .bss word.
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  case $t in nrf52840dk|feather_nrf52840|stm32f4|stm32wb|samd21|pico|pico_w|pico2|pico2_w|smk_kbd_rp2040|ortho60_rp2040) ;; *) continue ;; esac
  [ "${FLASH[$i]}" = FAIL ] && continue
  ty=$("$(tool_of "$t" nm)" "$(elf_of "$t")" | awk '$NF=="smk_stack_guard_seed" {print $2}')
  if [ "$ty" = T ]; then echo "PASS stackguard $t smk_stack_guard_seed linked"
  else echo "FAIL stackguard $t smk_stack_guard_seed nm type '${ty:-missing}', expected T"; fail=1; fi
done

# Flash-backed keymap store (docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md, section 7),
# per target that has one: (i) the no-op StubKeymapStorage is gone, (ii) no .got section in RAM (a GOT
# placed at _edata, past what Reset_Handler copies, left Swift's stack-guard pointer uninitialised;
# it must be merged into flash), (iii) the linker reserves the store at its documented address.
journal_addr() { case $1 in nrf52840dk) echo 000fc000 ;; esac; }
bond_addr() { case $1 in nrf52840dk) echo 000fd000 ;; stm32wb) echo 0806d000 ;; esac; }
store_addr() { case $1 in samd21) echo 0003f000 ;; stm32f4) echo 08004000 ;; stm32wb) echo 0806f000 ;; nrf52840dk) echo 000ff000 ;; feather_nrf52840) echo 000f3000 ;; esac; }
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  [ -n "$(store_addr "$t")" ] || continue
  [ "${FLASH[$i]}" = FAIL ] && continue
  # nm output goes into a variable, not a pipe: under pipefail, grep -q exiting early SIGPIPEs nm and
  # the pipeline reads as "no match" (a false FAIL for presence checks, a false PASS for absence checks).
  syms=$("$(tool_of "$t" nm)" "$(elf_of "$t")")
  if grep -q StubKeymapStorage <<<"$syms"; then
    echo "FAIL store $t StubKeymapStorage is still linked"; fail=1
  else echo "PASS store $t no StubKeymapStorage"; fi
  badgot=$("$(tool_of "$t" size)" -A "$(elf_of "$t")" | awk '$1 ~ /^\.got/ && $3 >= 536870912 {print $1}')
  if [ -n "$badgot" ]; then echo "FAIL store $t .got section in RAM ($badgot): not copied by the startup code"; fail=1
  else echo "PASS store $t .got is in flash"; fi
  got=$("$(tool_of "$t" nm)" "$(elf_of "$t")" | awk '$NF=="__smk_keymap_store_start" {print $1}')
  if [ "$got" = "$(store_addr "$t")" ]; then echo "PASS store $t __smk_keymap_store_start = 0x$got"
  else echo "FAIL store $t __smk_keymap_store_start is '${got:-missing}', expected $(store_addr "$t")"; fail=1; fi
done

# stm32wb extras: the ECC double-error NMI handler must be ours (the startup file's weak default is an
# infinite loop, which would hang boot on one torn double word), and bonds must go through BTstack's
# flash-bank TLV (btstack_tlv_flash_bank_init_instance linked) with the explicit-delete layout.
# nrf52840dk persists bonds the same way (no NMI handler, default delete layout).
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  case $t in stm32wb|nrf52840dk) ;; *) continue ;; esac
  [ "${FLASH[$i]}" = FAIL ] && continue
  if [ $t = stm32wb ]; then
    ty=$("$(tool_of "$t" nm)" "$(elf_of "$t")" | awk '$NF=="NMI_Handler" {print $2}')
    if [ "$ty" = T ]; then echo "PASS store $t NMI_Handler is a strong definition"
    else echo "FAIL store $t NMI_Handler nm type '${ty:-missing}', expected T (weak startup default linked?)"; fail=1; fi
  fi
  got=$("$(tool_of "$t" nm)" "$(elf_of "$t")" | awk '$NF=="__smk_bond_store_start" {print $1}')
  if [ "$got" = "$(bond_addr "$t")" ]; then echo "PASS store $t __smk_bond_store_start = 0x$got"
  else echo "FAIL store $t __smk_bond_store_start is '${got:-missing}', expected $(bond_addr "$t")"; fail=1; fi
  syms=$("$(tool_of "$t" nm)" "$(elf_of "$t")")
  if grep -q ' T btstack_tlv_flash_bank_init_instance$' <<<"$syms"; then echo "PASS store $t btstack_tlv_flash_bank_init_instance linked"
  else echo "FAIL store $t btstack_tlv_flash_bank_init_instance missing (bonds not persistent)"; fail=1; fi
  if grep -q ' T smk_bond_maintain$' <<<"$syms"; then echo "PASS store $t smk_bond_maintain linked"
  else echo "FAIL store $t smk_bond_maintain missing (spare bank never cleaned while idle)"; fail=1; fi
  if [ -n "$(journal_addr "$t")" ]; then
    got=$(awk '$NF=="__smk_bond_journal_start" {print $1}' <<<"$syms")
    if [ "$got" = "$(journal_addr "$t")" ]; then echo "PASS store $t __smk_bond_journal_start = 0x$got"
    else echo "FAIL store $t __smk_bond_journal_start is '${got:-missing}', expected $(journal_addr "$t")"; fail=1; fi
  fi
done

# stm32wb mailbox (ports/stm32wb/WbMailbox.swift): none of ST's SLA0044 mailbox layer may be linked, and
# the reference table must sit at the SRAM2a base, where CPU2 looks for it (IPCCDBA default).
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  [ "$t" = stm32wb ] || continue
  [ "${FLASH[$i]}" = FAIL ] && continue
  syms=$("$(tool_of "$t" nm)" "$(elf_of "$t")")
  st=$(awk '$NF ~ /^(TL_Init|TL_Enable|TL_MM_EvtDone|shci_init|shci_send|LST_insert_tail|HW_IPCC_Enable)$/ {printf "%s ", $NF}' <<<"$syms")
  if [ -z "$st" ]; then echo "PASS mailbox $t no ST mailbox symbols"
  else echo "FAIL mailbox $t ST mailbox symbols linked: $st"; fail=1; fi
  got=$(awk '$NF ~ /^\$e9smk_swift10wbRefTable.*vp$/ {print $1}' <<<"$syms")
  if [ "$got" = 20030000 ]; then echo "PASS mailbox $t wbRefTable = 0x$got"
  else echo "FAIL mailbox $t wbRefTable is at '${got:-missing}', expected 20030000 (SRAM2a base)"; fail=1; fi
  for h in IPCC_C1_RX_IRQHandler IPCC_C1_TX_IRQHandler; do
    ty=$(awk -v h="$h" '$NF==h {print $2}' <<<"$syms")
    if [ "$ty" = T ]; then echo "PASS mailbox $t $h is a strong definition"
    else echo "FAIL mailbox $t $h nm type '${ty:-missing}', expected T (weak startup default linked?)"; fail=1; fi
  done
done

# feather_nrf52840 has no BLE and never starts MPSL: no mpsl_timeslot_* code and no BTstack bond TLV may
# be linked into it (dead flash, and the direct NVMC path is what it must use). MPSL core symbols
# (mpsl_low_priority_process via mpsl_glue_poll, the MPSL_IRQ handlers) and the SDC transport do get
# linked there, which is pre-existing and not checked.
for i in "${!TARGETS[@]}"; do
  [ "${TARGETS[$i]}" = feather_nrf52840 ] || continue
  [ "${FLASH[$i]}" = FAIL ] && continue
  t=feather_nrf52840
  syms=$("$(tool_of "$t" nm)" "$(elf_of "$t")")
  if grep -q 'mpsl_timeslot_\|btstack_tlv_flash_bank\|smk_bond_maintain\|__smk_bond_journal' <<<"$syms"; then
    echo "FAIL store $t links mpsl_timeslot_* or the BTstack bond TLV (feather must use the direct NVMC path only)"; fail=1
  else echo "PASS store $t no mpsl_timeslot_*/bond TLV symbols"; fi
done

# RP2040-family keymap store (design F3): the shared FlashKeymapStore sits over ports/rp2040/FlashBackend.swift,
# whose sector comes from smk_keymap_store_offset(): the last 4 KB sector, or the one before it on RP2350
# (erratum RP2350-E10 keeps the last sector free, ports/rp2040/platform/smk_flash_layout.h). The function is
# one literal load, so the expected offset is read straight from its disassembly.
rp_store_off() { case $1 in pico|pico_w|smk_kbd_rp2040|ortho60_rp2040) echo 001ff000 ;; pico2|pico2_w) echo 003fe000 ;; esac; }
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  [ -n "$(rp_store_off "$t")" ] || continue
  [ "${FLASH[$i]}" = FAIL ] && continue
  dis=$("$(tool_of "$t" objdump)" -d "$(elf_of "$t")")
  body=$(awk '/<smk_keymap_store_offset>:/ {f=1; next} f && /^$/ {exit} f' <<<"$dis")
  if grep -q "\.word	0x$(rp_store_off "$t")" <<<"$body"; then echo "PASS store $t smk_keymap_store_offset = 0x$(rp_store_off "$t")"
  else echo "FAIL store $t smk_keymap_store_offset is not 0x$(rp_store_off "$t")"; fail=1; fi
done

# RP2040-family BLE bond persistence (design F2): the CYW43 boards link le_device_db_tlv.c, which
# dereferences its TLV unconditionally, so each must link a TLV setup (pico_w, pico2_w,
# smk_kbd_rp2040 and ortho60_rp2040 all via pico-sdk's btstack_cyw43_init) and the pico-sdk flash bank under it.
# The bank placement itself (directly below the keymap sector) is pinned by
# _Static_asserts in ports/rp2040/platform/smk_bond_tlv.c. Plain pico/pico2 have no BLE: none of it may link.
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  case $t in pico_w|pico2_w|smk_kbd_rp2040|ortho60_rp2040|pico|pico2) ;; *) continue ;; esac
  [ "${FLASH[$i]}" = FAIL ] && continue
  syms=$("$(tool_of "$t" nm)" "$(elf_of "$t")")
  case $t in
    pico|pico2)
      if grep -q 'btstack_tlv_\|le_device_db_tlv\|pico_flash_bank' <<<"$syms"; then
        echo "FAIL bonds $t links a BTstack TLV or flash-bank symbol (no BLE on this board)"; fail=1
      else echo "PASS bonds $t no TLV/flash-bank symbols"; fi ;;
    *)
      for sym in btstack_tlv_set_instance le_device_db_tlv_configure btstack_tlv_flash_bank_init_instance pico_flash_bank_instance; do
        if grep -q " T $sym\$" <<<"$syms"; then echo "PASS bonds $t $sym linked"
        else echo "FAIL bonds $t $sym missing (bonds not persistent, or NULL TLV dereference)"; fail=1; fi
      done ;;
  esac
done

# The CYW43 radio path: every CYW43 board brings its radio up through pico-sdk's cyw43_arch_init.
# The RM2 boards (smk_kbd_rp2040 Rev B, ortho60_rp2040) must also carry nothing of the removed Rev A UART radio (H4
# transport, Broadcom chipset driver, PatchRAM).
for i in "${!TARGETS[@]}"; do
  t=${TARGETS[$i]}
  case $t in pico_w|pico2_w|smk_kbd_rp2040|ortho60_rp2040) ;; *) continue ;; esac
  [ "${FLASH[$i]}" = FAIL ] && continue
  # nm output into a variable, not a pipe (see the store block above).
  syms=$("$(tool_of "$t" nm)" "$(elf_of "$t")")
  if grep -q ' T cyw43_arch_init$' <<<"$syms"; then echo "PASS radio $t cyw43_arch_init linked"
  else echo "FAIL radio $t cyw43_arch_init missing (no CYW43 radio bring-up)"; fail=1; fi
  case $t in
    smk_kbd_rp2040|ortho60_rp2040)
      if grep -q 'hci_transport_h4_instance\|btstack_chipset_bcm_instance\|brcm_patchram_buf' <<<"$syms"; then
        echo "FAIL radio $t links the Rev A UART radio (H4 / chipset_bcm / PatchRAM)"; fail=1
      else echo "PASS radio $t no UART H4/PatchRAM symbols"; fi ;;
  esac
done

if SMK_HOST_TESTS_ONLY=1 swift test >build_gate/swift-test.log 2>&1; then echo "PASS swift test"; else echo "FAIL swift test (build_gate/swift-test.log)"; fail=1; fi

# The idle-scan overlay build for --check-polls: IdleProbe.anyKeyPressed exists only there, so the
# default esp32c6 build never shows a dropped settle delay in it. Own dir, hermetic -DSDKCONFIG like
# every other esp32c6 build here; not size-checked and never a row in the sizes table. Only when
# esp32c6 is among the targets of this run.
IDLE_BUILT=0
if [ $CHECK_POLLS = 1 ]; then
  for t in "${TARGETS[@]}"; do
    [ "$t" = esp32c6 ] || continue
    d=build_gate/esp32c6_idle; rm -rf "$d"
    if ( . "$HOME/.espressif/v6.0.1/esp-idf/export.sh" >/dev/null
         idf.py -B "$d" -DIDF_TARGET=esp32c6 -DSDKCONFIG="$PWD/$d/sdkconfig" \
           -DSDKCONFIG_DEFAULTS="sdkconfig.defaults;tools/sdkconfig.battery_idle" build ) >"$d.log" 2>&1
    then IDLE_BUILT=1; echo "PASS build esp32c6_idle (poll-check overlay, not gated on size)"
    else echo "FAIL build esp32c6_idle (see $d.log)"; fail=1; fi
  done
fi

if [ $CHECK_POLLS = 1 ]; then
  # Entry forms (see tools/poll_functions.txt):
  #   target:function[#N]      function must contain at least N (default 1)
  #                            distinct real loops, counted by tools/poll_loops.awk
  #                            (back edges that close a loop, not a jump to a
  #                            shared return block).
  #   target:function>callee   function must contain a call or tail call
  #                            (bl/blx/b/jal/j/jalr/jr/call/tail) whose target
  #                            address is callee's address.
  # Both match by ADDRESS, not by objdump's "<name>" labels: ARM objdump treats
  # `$`-prefixed names as mapping symbols and never labels them, which hides
  # every Embedded-Swift mangled name ($e...). RISC-V far calls are an
  # auipc+jalr pair; objdump annotates the jalr with "# <target address>",
  # which is what gets matched there.
  # No early-exit awk in these pipelines: it SIGPIPEs the producer, which
  # pipefail + errexit turn into a silent abort (exit 141).
  # Prints "start stop" (decimal, Thumb bit cleared) for a symbol, or nothing.
  sym_range() {
    "$(tool_of "$1" nm)" -S --defined-only "$(elf_of "$1")" |
      awk -v f="$2" '$NF==f && !s {print $1, (NF==4 ? $2 : "0"); s=1}' |
      while read -r a sz; do echo "$(( 0x$a & ~1 )) $(( (0x$a & ~1) + 0x$sz ))"; done
  }
  while IFS=: read -r t entry; do
    case "$t" in ''|\#*) continue ;; esac
    [ "$t" = esp32c6_idle ] && [ $IDLE_BUILT = 0 ] && continue
    # A subset run (--only) has no ELF for the other targets' entries: skip them.
    if [ "$t" != esp32c6_idle ] && [[ " ${TARGETS[*]} " != *" $t "* ]]; then continue; fi
    fn=${entry%%>*}; callee=""; need=1
    case "$fn" in *'#'*) need=${fn##*#}; fn=${fn%#*} ;; esac
    case "$entry" in *'>'*) callee=${entry#*>} ;; esac
    body=""; range=$(sym_range "$t" "$fn")
    if [ -n "$range" ]; then
      read -r start stop <<<"$range"
      body=$("$(tool_of "$t" objdump)" -d --no-show-raw-insn --start-address=$start --stop-address=$stop "$(elf_of "$t")")
    fi
    ok=0
    if [ -z "$body" ]; then
      why="function not found"
    elif [ -n "$callee" ]; then
      why="no call to $callee (settle/delay call removed or inlined?)"
      crange=$(sym_range "$t" "$callee")
      if [ -n "$crange" ]; then
        read -r cstart _ <<<"$crange"
        hits=$(awk -v want="$(printf '%x' "$cstart")" '
          /^ *[0-9a-f]+:/ {
            m = $2
            if (m !~ /^(bl|blx|b|b\.n|b\.w|jal|j|jalr|jr|call|tail|c\.jal|c\.j)$/) next
            line = $0; sub(/<.*/, "", line)         # drop "<label>" text
            n = split(line, tok, /[ \t,#]+/)
            for (i = 3; i <= n; i++) { x = tok[i]; sub(/^0x/, "", x); sub(/^0+/, "", x)
              if (x == want) { c++; break } }
          }
          END { print c + 0 }' <<<"$body")
        [ "$hits" -gt 0 ] && ok=1
      else
        why="callee $callee not found"
      fi
    else
      hits=$(awk -f tools/poll_loops.awk <<<"$body")
      why="$hits of $need required loops survive: loop deleted?"
      [ "$hits" -ge "$need" ] && ok=1
    fi
    if [ $ok = 1 ]; then echo "PASS poll $t:$entry"
    else echo "FAIL poll $t:$entry ($why)"; fail=1; fi
  done < tools/poll_functions.txt
fi

if [ $ESP_SIZE = 1 ]; then
  # Informational: esp32c6 with the opt-in size overlay (never size-checked, never fails the gate
  # on size). Hermetic for the same reason as the default esp32c6 build.
  d=build_gate/esp32c6_size; rm -rf "$d"
  if ( . "$HOME/.espressif/v6.0.1/esp-idf/export.sh" >/dev/null
       idf.py -B "$d" -DIDF_TARGET=esp32c6 -DSDKCONFIG="$PWD/$d/sdkconfig" \
         -DSDKCONFIG_DEFAULTS="sdkconfig.defaults;tools/sdkconfig.size" build ) >"$d.log" 2>&1; then
    read -r ef er < <("$ESPBIN/riscv32-esp-elf-size" -B "$d/my_swift_keyboard.elf" | awk 'NR==2 {print $1+$2, $2+$3}')
    esram=$("$ESPBIN/riscv32-esp-elf-size" -A "$d/my_swift_keyboard.elf" | awk '$1 ~ /^\.dram0\./ {s += $2} END {print s + 0}')
    echo "INFO esp32c6 size overlay  flash=$ef ram=$er sram=$esram"
    ESP_SIZE_ROW="| $LABEL-esp-size | $ef/$er |"
    for _ in 2 3 4 5 6 7 8 9 10 11 12; do ESP_SIZE_ROW="$ESP_SIZE_ROW - |"; done
  else
    echo "FAIL esp32c6 size overlay build (see $d.log)"; fail=1
  fi
fi

# Rows always use the canonical 12-column order; targets not built this run are "-".
if [ ! -f "$NOTES" ]; then
  { echo "# Swift 6.4 adoption — gate sizes"; echo; echo "flash = text+data, ram = data+bss (bytes). Cells: flash/ram."; echo
    printf '| label |'; for t in "${ALL[@]}"; do printf ' %s |' "$t"; done; echo
    printf '|---|'; for t in "${ALL[@]}"; do printf -- '---|'; done; echo; } > "$NOTES"
fi
row="| $LABEL |"
for t in "${ALL[@]}"; do
  cell="-"
  for i in "${!TARGETS[@]}"; do [ "${TARGETS[$i]}" = "$t" ] && cell="${FLASH[$i]}/${RAM[$i]}"; done
  row="$row $cell |"
done
echo "$row" >> "$NOTES"
[ -n "${ESP_SIZE_ROW:-}" ] && echo "$ESP_SIZE_ROW" >> "$NOTES"

if [ -z "$BASELINE" ]; then
  base=$(grep "^| $AGAINST |" "$NOTES" | head -1 || true)
  if [ -z "$base" ]; then echo "FAIL no '$AGAINST' row in $NOTES"; fail=1; else
    for i in "${!TARGETS[@]}"; do
      t=${TARGETS[$i]}; f=${FLASH[$i]}; r=${RAM[$i]}; [ "$f" = FAIL ] && continue
      col=0; for j in "${!ALL[@]}"; do [ "${ALL[$j]}" = "$t" ] && col=$((j + 3)); done
      cell=$(echo "$base" | awk -F'|' -v c=$col '{gsub(/ /,"",$c); print $c}')
      if [ -z "$cell" ]; then echo "SKIP size $t (no cell in $AGAINST)"; continue; fi
      if [ "$cell" = - ]; then echo "FAIL size $t ('-' cell in $AGAINST)"; fail=1; continue; fi
      bf=${cell%/*}; br=${cell#*/}
      if [ $((f * 100)) -gt $((bf * 102)) ] || [ $((r * 100)) -gt $((br * 102)) ]; then
        echo "FAIL size $t flash $bf->$f ram $br->$r (>2%)"; fail=1
      else echo "PASS size $t flash $bf->$f ram $br->$r"; fi
    done
  fi
fi
exit $fail
