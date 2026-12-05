#!/usr/bin/env bash
# Tests of bench/lib.sh's log_command and timed_step. check_elf is tested
# through vhdl/vhdl_case_test.sh, with a stub readelf.
set -euo pipefail

d="$(mktemp -d "${TEST_TMPDIR:-/tmp}/lib_test.XXXXXX")"
fail=0
check() {
  if [[ "$2" != "$3" ]]; then
    echo "FAIL: $1: got '$2', want '$3'" >&2
    fail=1
  fi
}

commands="$d/commands.txt" readelf="" allowed=()
source "$1"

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

# The command's status comes back, and the step is still measured.
st=0
timed_step "$d/t.txt" run sh -c 'exit 3' || st=$?
check "status" "$st" "3"
# GNU time also writes a "Command exited with non-zero status" line; readers
# take the lines that start with a step name.
check "measured on failure" "$(grep -c '^run ' "$d/t.txt")" "1"

# With no file, the command runs unmeasured but is still recorded.
st=0
timed_step "" run sh -c 'echo out; exit 4' > "$d/out.txt" || st=$?
check "unmeasured status" "$st" "4"
check "unmeasured output" "$(cat "$d/out.txt")" "out"
check "unmeasured recorded" "$(tail -1 "$commands")" "run sh -c echo\\ out\\;\\ exit\\ 4"

# Without commands, log_command records nothing.
commands=""
log_command run ./sim
check "no commands file" "$(wc -l < "$d/commands.txt")" "4"

[[ $fail -eq 0 ]] && echo PASS
exit $fail
