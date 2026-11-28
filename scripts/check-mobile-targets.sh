#!/usr/bin/env bash
# Cross-check the targets that can be checked on this machine, and say plainly
# which ones cannot.
#
# # Why this exists
#
# `--features full` is the scaffold's default on every platform, and one of the
# features it turns on (`updater`) has a desktop-only half. For a while the item
# gates inside `updater` and the `use` statements above them disagreed, so the
# crate compiled on Linux and failed on Android — and every local check was green
# because the local machine only ever compiles the desktop branch.
#
# A `cfg` is not a claim until something compiles it. This script compiles it.
#
# # What it can and cannot prove
#
# - **Android**: fully checked here. The NDK is a normal Rust target, so a Linux
#   host cross-compiles it and the cfg graph is proved.
# - **iOS**: *not* checked here unless this is a Mac. The target needs the Apple
#   SDK, and without it the build stops in `cc-rs` looking for `xcrun` before any
#   of our code is looked at. That is reported as "unverified", not as "ok" —
#   a skipped check that prints a pass is the failure mode this whole script is
#   a reaction to.
#
# # Why an Android skip fails, and an iOS skip does not
#
# The first version of this script treated a missing Android target as a `SKIP`
# and still exited 0. On a host without rustup on `PATH` both ABIs skipped and the
# script printed `mobile targets: ok` — a pass it had not earned, on exactly the
# platform the script exists to protect.
#
# So an Android target that is missing is now a failure. Android is cross-checkable
# from any Linux or macOS host once `rustup target add` has run, and the
# `android-check` job installs both targets before calling this, so a skip there
# means the setup broke and the job should be red. `--allow-skip` exists for a
# contributor whose host genuinely cannot do it, and CI never passes it.
#
# iOS is different in kind, not in importance: a Linux host can never prove it, no
# matter what is installed. Failing here would be noise on every non-Mac run, and
# the `ios-check` and `ios` jobs exist on macOS precisely to be that proof. With no
# Apple SDK it is reported as `unverified` and does not set the exit code; when the
# SDK is there the compile is required to pass, or the failure is a real one.
#
# Usage: scripts/check-mobile-targets.sh [--quiet] [--allow-skip]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

quiet=0
allow_skip=0
for arg in "$@"; do
  case "$arg" in
    --quiet) quiet=1 ;;
    --allow-skip) allow_skip=1 ;;
    *)
      echo "usage: scripts/check-mobile-targets.sh [--quiet] [--allow-skip]" >&2
      exit 2
      ;;
  esac
done

# A directory per target, so one target's artifacts cannot mask another's error.
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-target/mobile-check}"
failed=0

say() { [ "$quiet" -eq 0 ] && echo "$@"; return 0; }

# Records a check that could not run. Without `--allow-skip` that is a failure: the
# point of the script is the compile, and "I did not compile it" is not a pass.
skipped() {
  local what="$1" why="$2"
  if [ "$allow_skip" -eq 1 ]; then
    say "  SKIP $what: $why"
  else
    echo "  UNVERIFIED $what: $why" >&2
    echo "    (pass --allow-skip to accept a reduced check, or fix the host)" >&2
    failed=1
  fi
}

check_android() {
  say "checking android (x86_64 + aarch64) ..."
  for target in x86_64-linux-android aarch64-linux-android; do
    if ! command -v rustup >/dev/null 2>&1; then
      skipped "$target" "rustup is not on PATH, so no target can be proven"
      continue
    fi
    if ! rustup target list --installed | grep -qx "$target"; then
      skipped "$target" "not installed (rustup target add $target)"
      continue
    fi
    if out=$(cargo check -p voussoir --target "$target" --features full 2>&1); then
      say "  ok   $target"
    else
      echo "  FAIL $target" >&2
      echo "$out" | grep -E "^error|^ *--> " | head -20 >&2
      failed=1
    fi
  done
}

check_ios() {
  # `xcrun` is the Apple toolchain's shim; without it the cross-compile dies in
  # cc-rs long before our code is parsed, and reporting that as a pass would be a
  # lie about a headline platform.
  if command -v xcrun >/dev/null 2>&1; then
    say "checking ios (aarch64-apple-ios) ..."
    if out=$(cargo check -p voussoir --target aarch64-apple-ios --features full 2>&1); then
      say "  ok   aarch64-apple-ios"
    else
      echo "  FAIL aarch64-apple-ios" >&2
      echo "$out" | grep -E "^error|^ *--> " | head -20 >&2
      failed=1
    fi
  else
    # Not a failure, and not affected by `--allow-skip`: no host without the Apple
    # SDK can prove this, so failing would fire on every Linux run. The macOS jobs
    # are the proof.
    say "  --   ios: unverified (no Apple SDK on this host; the CI job compiles it)"
  fi
}

# The desktop build first: a mobile-only fix that breaks the host is still a break.
say "checking desktop ..."
if out=$(cargo check -p voussoir --features full 2>&1); then
  say "  ok   host"
else
  echo "  FAIL host" >&2
  echo "$out" | grep -E "^error|^ *--> " | head -20 >&2
  failed=1
fi

check_android
check_ios

if [ "$failed" -ne 0 ]; then
  echo "mobile targets: FAILED" >&2
  exit 1
fi
say "mobile targets: ok"
