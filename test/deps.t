#!/bin/sh
# test/deps.t - `setup.sh deps` and the deps half of `check` (shared-notes
# _install-placement.md "setup.sh deps"). A provisioner reads exit 2 from an
# unknown verb as "not adopted" and any other failure as a broken package, so
# the usage exit is pinned here too; so is the skip helper naming the package
# from the list.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init deps
S=$HERE/setup.sh
. "$HERE/lib/deps_lib"

# --- deps: the validated list, no option, and the usage exit ---------------
_o=$(sh "$S" deps) || fail "setup.sh deps failed"
[ "$_o" = "$(deps_lines < "$HERE/share/deps")" ] \
  || fail "deps did not print the validated share/deps"
[ -n "$_o" ] || fail "deps printed nothing"
_rc=0; sh "$S" deps --system >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps took an option (exit $_rc)"
_rc=0; sh "$S" no-such-verb >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown verb exited $_rc, not the usage exit 2"

# --- check: runtime missing FAILs, test missing WARNs, optional unprobed ----
# WF_PREFIX is an empty dir: check then stops after its deps, at "wayfire not
# installed", so only the deps lines and that one FAIL are in the output.
mkdir "$T/p"
_chk() { WF_PREFIX=$T/p WFM_DEPS_LIST=$L NO_COLOR=1 sh "$S" check 2>&1; }
# The section's own verdict, which that FAIL would mask in a full check.
_dck() { _rc=0; WFM_DEPS_LIST=$L sh "$S" deps-check >/dev/null 2>&1 || _rc=$?
  [ "$_rc" = "$1" ] || fail "the deps section exited $_rc, want $1: $2"; }
L=$T/list
printf 'runtime cmd sh dash\nruntime cmd no-such-r pkg-r\n' > "$L"
printf 'test cmd no-such-t pkg-t\noptional cmd no-such-o pkg-o\n' >> "$L"
printf 'runtime cmd no-such-n - # built elsewhere\n' >> "$L"
_o=$(_chk) || :
_dck 1 "a runtime dep missing"
case $_o in *"[FAIL] missing runtime dep: cmd no-such-r (install pkg-r)"*) ;;
  *) fail "a missing runtime dep was not a FAIL naming pkg-r: $_o" ;; esac
case $_o in *"[WARN] missing test dep: cmd no-such-t (install pkg-t)"*) ;;
  *) fail "a missing test dep was not a WARN naming pkg-t: $_o" ;; esac
case $_o in *"missing runtime dep: cmd no-such-n (not an apt package"*) ;;
  *) fail "a missing - dep was not named as not apt: $_o" ;; esac
case $_o in *no-such-o*) fail "an optional dep was probed: $_o" ;; esac
case $_o in *"runtime and test deps present"*)
  fail "a failing deps check also claimed OK: $_o" ;; esac
# A missing TEST dep alone warns and fails nothing: the deps line is OK.
printf 'runtime cmd sh dash\ntest cmd no-such-t pkg-t\n' > "$L"
printf 'optional cmd no-such-o pkg-o\n' >> "$L"
_o=$(_chk) || :
_dck 0 "only a test dep missing"
case $_o in *"[OK]   1 runtime and test deps present; 1 optional not"*) ;;
  *) fail "a list missing only a test dep was not counted OK: $_o" ;; esac
printf 'runtime deb x y\n' > "$L"
_o=$(_chk) || :
_dck 1 "a malformed list"
case $_o in *"unknown kind 'deb'"*"[FAIL] list is malformed"*) ;;
  *) fail "a malformed list was not named: $_o" ;; esac

# --- dep_have: present, missing naming its package, undeclared --------------
printf 'test cmd sh dash\ntest cmd no-such-h pkg-h\n' > "$L"
WFM_DEPS_LIST=$L dep_have cmd sh || fail "dep_have missed a present dep"
_o=$(WFM_DEPS_LIST=$L dep_have cmd no-such-h || echo "rc=$? $DEP_WHY")
case $_o in "rc=1 needs cmd no-such-h (install pkg-h)") ;;
  *) fail "dep_have did not name the missing dep's package: $_o" ;; esac
_o=$(WFM_DEPS_LIST=$L dep_have cmd undeclared-z 2>&1) || :
case $_o in *"does not declare it"*) ;;
  *) fail "dep_have accepted an undeclared dep: $_o" ;; esac
_o=$(WFM_DEPS_LIST=$L dep_need cmd no-such-h) || fail "dep_need did not skip"
case $_o in "skip deps (needs cmd no-such-h (install pkg-h))") ;;
  *) fail "dep_need did not skip naming the package: $_o" ;; esac

# --- the real list: every dep a test names is declared ----------------------
_n=0
_re='dep_(have|need) (cmd|file|py|gi|gst) [A-Za-z0-9/._+-]+'
for _f in "$HERE"/test/*.t; do
  [ "$_f" = "$HERE/test/deps.t" ] && continue
  for _d in $(grep -ohE "$_re" "$_f" | awk '{ print $2 ":" $3 }'); do
    _n=$((_n + 1))
    WFM_DEPS_LIST= dep_have "${_d%%:*}" "${_d#*:}" || :
  done
done
[ "$_n" -gt 0 ] || fail "found no dep_have or dep_need in the tests"

pass "verb, usage exit, check, skip helper; $_n test deps declared"
