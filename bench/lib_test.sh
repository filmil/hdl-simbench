#!/usr/bin/env bash
# Tests of bench/lib.sh: log_command, timed_step with GNU time and with
# the fallback timer, and check_elf with a stub readelf.
set -euo pipefail

d="$(mktemp -d "${TEST_TMPDIR:-/tmp}/lib_test.XXXXXX")"
trap 'rm -rf "$d"' EXIT
fail=0
check() {
  if [[ "$2" != "$3" ]]; then
    echo "FAIL: $1: got '$2', want '$3'" >&2
    fail=1
  fi
}
lines() { awk 'END { print NR }' "$1"; }

# The caller's variables may be unset: sourcing and calling must not trip
# set -u.
source "$1"
log_command run ./sim
check_elf /bin/true
commands="$d/commands.txt" readelf=""

# Commands are recorded shell-quoted.
log_command run ./sim "a b" 'c$d'
check "log_command" "$(cat "$commands")" "run ./sim a\\ b c\\\$d"

# A measured step: one line, the step name first, and the right number of
# fields for the timer in use.
timed_step "$d/t.txt" compile true
read -r -a f < "$d/t.txt"
check "step name" "${f[0]}" "compile"
if [[ $gnu_time == 1 ]]; then want=5; else want=2; fi
check "fields" "${#f[@]}" "$want"

# The command's status comes back, and the step is still measured. GNU
# time also writes a "Command exited with non-zero status" line; readers
# take the lines that start with a step name.
st=0
timed_step "$d/t.txt" run sh -c 'exit 3' || st=$?
check "status" "$st" "3"
check "measured on failure" "$({ grep -c '^run ' "$d/t.txt" || true; })" "1"

# The fallback timer: "<step> <wall>", wall a number, also on failure.
saved=$gnu_time gnu_time=0
st=0
timed_step "$d/f.txt" run sh -c 'sleep 0.1; exit 5' || st=$?
gnu_time=$saved
check "fallback status" "$st" "5"
check "fallback line" "$(awk '$1 == "run" && NF == 2 && $2 ~ /^[0-9]+\.[0-9]{3}$/ && $2 >= 0.1 { print "ok" }' "$d/f.txt")" "ok"

# With no file, the command runs unmeasured but is still recorded.
st=0
timed_step "" run sh -c 'echo out; exit 4' > "$d/out.txt" || st=$?
check "unmeasured status" "$st" "4"
check "unmeasured output" "$(cat "$d/out.txt")" "out"
check "unmeasured recorded" "$(tail -1 "$commands")" "run sh -c echo\\ out\\;\\ exit\\ 4"

# Without commands, log_command records nothing.
commands=""
log_command run ./sim
check "no commands file" "$(lines "$d/commands.txt")" "5"

# check_elf, with a readelf that reports the NEEDED list in $NEEDED and
# the symbol versions in $VERSIONS, and fails with $READELF_FAIL.
cat > "$d/readelf" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == -d ]]; then
  for n in $NEEDED; do echo " 0x0000000000000001 (NEEDED) Shared library: [$n]"; done
elif [[ "$1" == -V ]]; then
  for v in $VERSIONS; do echo "  0x0010:   Name: $v  Flags: none  Version: 2"; done
elif [[ "$1" == --dyn-syms ]]; then
  for v in $VERSIONS; do echo "     1: 0000000000000000     0 FUNC    GLOBAL DEFAULT   UND sym_${v#GLIBC_}@$v (2)"; done
fi
[[ -z "${READELF_FAIL:-}" ]]
STUB
chmod +x "$d/readelf"
# elf <NEEDED> <VERSIONS> [READELF_FAIL]: check_elf's status and stderr.
elf() {
  local st=0
  ( commands="$d/elf.txt" readelf="$d/readelf" allowed=(libfoo.so.1)
    NEEDED="$1" VERSIONS="$2" READELF_FAIL="${3:-}" check_elf /bin/true ) 2> "$d/err.txt" || st=$?
  echo "$st"
}
check "elf ok" "$(elf "libc.so.6 libm.so.6" "GLIBC_2.2.5 GLIBC_2.31")" "0"
check "elf recorded" "$(grep '^elf ' "$d/elf.txt" | tail -1)" \
  "elf /bin/true NEEDED:\\ libc.so.6\\ libm.so.6 GLIBC:\\ 2.31"
check "elf allowed" "$(elf "libc.so.6 libfoo.so.1" "GLIBC_2.2.5")" "0"
check "elf allowed recorded" "$({ grep -c '^host-lib /bin/true libfoo.so.1 ' "$d/elf.txt" || true; })" "1"
check "elf host lib" "$(elf "libc.so.6 libgcc_s.so.1" "GLIBC_2.2.5")" "1"
check "elf host lib says" "$({ grep -c 'libgcc_s.so.1' "$d/err.txt" || true; })" "1"
check "elf newer glibc" "$(elf "libc.so.6" "GLIBC_2.2.5 GLIBC_2.34")" "1"
check "elf newer glibc symbol" "$(grep -v FAIL "$d/err.txt" | tr -d ' ')" "sym_2.34@GLIBC_2.34"
check "elf private" "$(elf "libc.so.6" "GLIBC_2.2.5 GLIBC_PRIVATE")" "1"
check "elf private says" "$({ grep -c 'GLIBC_PRIVATE' "$d/err.txt" || true; })" "1"
check "elf readelf fails" "$(elf "libc.so.6" "GLIBC_2.2.5" yes)" "1"

[[ $fail -eq 0 ]] && echo PASS
exit $fail
