# Helpers shared by the case scripts, rtlmeter_case.sh and
# vhdl/vhdl_case.sh, which source this file. They read the caller's
# variables:
#   commands  the commands file; unset or empty for none
#   readelf   llvm-readelf; unset or empty to skip check_elf
#   allowed   (array) host libraries a binary may need besides glibc's;
#             unset for none

# log_command <step> <argv...>: appends "<step> <argv, shell-quoted>" to
# the commands file.
log_command() {
  [[ -n "${commands:-}" ]] || return 0
  { printf '%s' "$1"; shift; printf ' %q' "$@"; printf '\n'; } >> "$commands"
}

now() { date +%s.%N; }

# GNU time's -f, -a and -o; another /usr/bin/time (BusyBox) takes the
# fallback.
gnu_time=0
if [[ -x /usr/bin/time ]] && /usr/bin/time -f %e -a -o /dev/null true 2> /dev/null; then
  gnu_time=1
fi

# timed_step <file> <step> <argv...>: runs the command, records it, and
# appends its measurement to <file>, "<step> <wall> <user> <system> <max
# RSS in KiB>"; without GNU time, "<step> <wall>". With an empty <file>
# the command runs unmeasured. Returns the command's status.
timed_step() {
  local file="$1" name="$2" st=0 t0 t1
  shift 2
  log_command "$name" "$@"
  if [[ -z "$file" ]]; then
    "$@" || st=$?
  elif [[ $gnu_time == 1 ]]; then
    /usr/bin/time -f "$name %e %U %S %M" -a -o "$file" "$@" || st=$?
  else
    t0="$(now)"
    "$@" || st=$?
    t1="$(now)"
    awk -v s="$name" -v a="$t0" -v b="$t1" 'BEGIN { printf "%s %.3f\n", s, b - a }' >> "$file"
  fi
  return $st
}

# The binaries a run times must take nothing from the host but glibc, and no
# glibc newer than the sysroot's 2.31: every NEEDED library must be one of
# glibc's (glibc_libs), or in allowed. check_elf records each binary's
# NEEDED list, the newest GLIBC symbol version it needs, and the host's ldd
# output (steps "elf" and "ldd"), and fails the case (exit 1) if a binary
# breaks the rule.
glibc_libs=" libc.so.6 libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libutil.so.1 libresolv.so.2 libmvec.so.1 ld-linux-x86-64.so.2 "
check_elf() {
  [[ -n "${readelf:-}" ]] || return 0
  local bin="$1" needed glibc bad="" n a path sum dyn ver odd
  dyn="$("$readelf" -d "$bin")" || { echo "FAIL: $readelf -d $bin failed" >&2; exit 1; }
  ver="$("$readelf" -V "$bin")" || { echo "FAIL: $readelf -V $bin failed" >&2; exit 1; }
  needed="$(sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' <<< "$dyn" | tr '\n' ' ')"
  glibc="$({ grep -o 'GLIBC_[0-9][0-9.]*' <<< "$ver" || true; } | sed 's/GLIBC_//' | sort -V | tail -1)"
  # Symbol versions that are not a release number (GLIBC_PRIVATE,
  # GLIBC_ABI_DT_RELR from glibc 2.36) tie a binary to a newer or a
  # particular glibc.
  odd="$({ grep -o 'GLIBC_[A-Za-z0-9_.]*' <<< "$ver" || true; } | { grep -v '^GLIBC_[0-9][0-9.]*$' || true; } | sort -u | tr '\n' ' ')"
  log_command elf "$bin" "NEEDED: ${needed% }" "GLIBC: ${glibc:-none}"
  if command -v ldd > /dev/null; then
    { ldd "$bin" 2>&1 || true; } | while IFS= read -r l; do log_command ldd "$bin" "$l"; done
  fi
  for n in $needed; do
    [[ "$glibc_libs" == *" $n "* ]] && continue
    # An allowed host library is recorded with the host file's path and
    # SHA-256, so that every run says which one it used.
    for a in ${allowed[@]+"${allowed[@]}"}; do
      if [[ "$n" == "$a" ]]; then
        path="$({ ldd "$bin" 2>/dev/null || true; } | awk -v l="$a" '$1 == l && $2 == "=>" && $3 ~ /^\// { print $3 }')"
        sum=""
        [[ -f "$path" ]] && sum="$(sha256sum "$path" | cut -d' ' -f1)"
        log_command host-lib "$bin" "$a" "${path:-?}" "sha256:${sum:-?}"
        continue 2
      fi
    done
    bad+=" $n"
  done
  if [[ -n "$odd" ]]; then
    echo "FAIL: $bin needs glibc symbol versions tied to a newer or particular glibc: ${odd% }" >&2
    exit 1
  fi
  if [[ -n "$bad" ]]; then
    echo "FAIL: $bin needs libraries from the host other than glibc's:$bad" >&2
    exit 1
  fi
  if [[ -n "$glibc" && "$(printf '%s\n2.31\n' "$glibc" | sort -V | tail -1)" != 2.31 ]]; then
    echo "FAIL: $bin needs glibc $glibc, newer than the sysroot's 2.31" >&2
    # Which symbols: those bound to a version newer than 2.31.
    "$readelf" --dyn-syms --wide "$bin" | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /@GLIBC_[0-9]/) print $i }' |
      sed -n 's/^\(.*@GLIBC_[0-9.]*\).*/\1/p' | sort -u |
      while IFS= read -r sym; do
        v="${sym##*@GLIBC_}"
        if [[ "$(printf '%s\n2.31\n' "$v" | sort -V | tail -1)" != 2.31 ]]; then echo "  $sym" >&2; fi
      done || true
    exit 1
  fi
}
