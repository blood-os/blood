#!/usr/bin/env bash
# build-fork-seed.sh <linux-x86_64|linux-arm64|macos-arm64>
# compat: expires: 2027-01-20 (blood-os/blood#2) - delete once a fork-cut seed pinned in seed.json
# natively supports std.os.Os.FreeBsd (variant 5) and @target(os: "freebsd" | "none").
#
# Builds a native fork bootstrap compiler + sealed std-store on a clean host that upstream's
# pinned v0.0.28 seed cannot compile directly (fork adds os_tag 5 none, FreeBSD @target masks,
# and 5-variant std.os.Os):
#   Stage A: upstream v0.0.28 tag source (c3b7430d...) with only target_os_enum type-check
#            widened to 5 variants, built by the upstream v0.0.28 seed -> cc-a.
#   Stage B: fork std+compiler+deps with @target restricted to the 4 seed OS words (FreeBSD-only
#            lists become "macos"; never ship or run this tree's std on macOS), built by cc-a -> cc-b.
#            cc-b's parser/emitter/compiler tables are the fork's (they support freebsd/none).
#   Stage C: unmodified fork bootstrap closure built (release, no --dev) by cc-b -> blood,
#            stripped (and ad-hoc signed on macOS), then its own matching std-store sealed by
#            running that exact stripped binary.
# Smoke-gates the packaged binary + std-store against both ci.yml seed commands, then writes a
# flat blood-0.0.28-<platform>.tar.gz plus <platform>.sha256 into $OUT (default ${RUNNER_TEMP:-/tmp}/fork-seed-out).
set -euo pipefail
LC_ALL=C; export LC_ALL
TZ=UTC; export TZ
COPYFILE_DISABLE=1; export COPYFILE_DISABLE

platform=${1:-}
case "$platform" in
  linux-x86_64) seed_sha256=6722f48ec0407017595c0539682077132385607710f1657e3766884a6483365b ;;
  linux-arm64)  seed_sha256=657610f36a2c0b04148a651f2f1308f58ef304e11f2991a4b7e0ad2207db1bce ;;
  macos-arm64)  seed_sha256=67037f4b13d6e8eacfd9f320dac2a02f9f6fe393263bed06d02ba281db2d9ee1 ;;
  *) echo "usage: $0 <linux-x86_64|linux-arm64|macos-arm64>" >&2; exit 2 ;;
esac

here=$(cd "$(dirname "$0")" && pwd)
root=${ROOT:-$(cd "$here/../.." && pwd)}
work=${WORK:-${RUNNER_TEMP:-/tmp}/fork-seed-work-$platform}
out=${OUT:-${RUNNER_TEMP:-/tmp}/fork-seed-out}
mkdir -p "$work" "$out"
work=$(cd "$work" && pwd)
out=$(cd "$out" && pwd)

seed_ver=0.0.28
bridge_rev=c3b7430d145ebedb7248e0b92a86780d14c8c211

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}';
  else shasum -a 256 "$1" | awk '{print $1}'; fi
}

# Prefer in-process libLLVM for every intermediate compiler (fast, no clang -c fanout), unless
# the caller already pinned BLOOD_LIBLLVM. Only exported when a shared library exists.
if [ -z "${BLOOD_LIBLLVM:-}" ]; then
  for cand in \
    /usr/lib/x86_64-linux-gnu/libLLVM.so.23.1 /usr/lib/x86_64-linux-gnu/libLLVM-23.so \
    /usr/lib/aarch64-linux-gnu/libLLVM.so.23.1 /usr/lib/aarch64-linux-gnu/libLLVM-23.so \
    /usr/lib/x86_64-linux-gnu/libLLVM.so.22.1 /usr/lib/x86_64-linux-gnu/libLLVM.so.21.1 \
    /usr/lib/x86_64-linux-gnu/libLLVM.so.20.1 /usr/lib/x86_64-linux-gnu/libLLVM.so.19.1 \
    /usr/lib/x86_64-linux-gnu/libLLVM.so.18.1 /usr/lib/aarch64-linux-gnu/libLLVM.so.18.1 \
    /usr/lib/libLLVM.so.23.1 /usr/lib/libLLVM.so \
    /opt/homebrew/opt/llvm@23/lib/libLLVM.23.1.dylib /opt/homebrew/opt/llvm/lib/libLLVM.dylib \
    /usr/local/opt/llvm@23/lib/libLLVM.23.1.dylib /usr/local/opt/llvm/lib/libLLVM.dylib; do
    if [ -f "$cand" ]; then BLOOD_LIBLLVM=$cand; break; fi
  done
  if [ -z "${BLOOD_LIBLLVM:-}" ]; then
    BLOOD_LIBLLVM=$(find /usr/lib /usr/local /opt/homebrew -maxdepth 5 -name 'libLLVM.so*' -o -name 'libLLVM*.dylib' 2>/dev/null | head -n 1 || true)
  fi
  if [ -n "${BLOOD_LIBLLVM:-}" ] && [ -f "$BLOOD_LIBLLVM" ]; then export BLOOD_LIBLLVM
  else unset BLOOD_LIBLLVM || true; fi
fi
echo "libLLVM override: ${BLOOD_LIBLLVM:-none (default discovery)}"

# 1. Upstream v0.0.28 seed (always from anomalyco/blood, never from fork releases or seed.json).
seed_dir=$work/upstream-seed
if [ ! -x "$seed_dir/blood" ]; then
  mkdir -p "$seed_dir"
  archive=$seed_dir/blood-${seed_ver}-$platform.tar.gz
  curl -fsSL --retry 3 -o "$archive" \
    "https://github.com/anomalyco/blood/releases/download/v${seed_ver}/blood-${seed_ver}-${platform}.tar.gz"
  got=$(sha256_of "$archive")
  [ "$got" = "$seed_sha256" ] || { echo "upstream seed sha256 mismatch: $got" >&2; exit 1; }
  tar -xzf "$archive" -C "$seed_dir"
fi
seed_blood=$seed_dir/blood
"$seed_blood" version

# 2. Bridge source from the exact upstream v0.0.28 tag commit.
a_src=$work/a-src
if [ ! -d "$a_src/std" ]; then
  rm -rf "$a_src" "$work/a-tar"
  mkdir -p "$a_src" "$work/a-tar"
  curl -fsSL --retry 3 -o "$work/a-tar/src.tar.gz" \
    "https://codeload.github.com/anomalyco/blood/tar.gz/$bridge_rev"
  tar -xzf "$work/a-tar/src.tar.gz" -C "$work/a-tar"
  top=$(find "$work/a-tar" -mindepth 1 -maxdepth 1 -type d | head -n 1)
  cp -R "$top/package.blood" "$top/std" "$top/compiler" "$top/pkg" "$a_src/"
  cp -R "$top/tools" "$a_src/" 2>/dev/null || true
fi
perl -0pi -e 's/\Q["Linux", "MacOs", "Windows", "Wasm"]\E/["Linux", "MacOs", "Windows", "Wasm", "FreeBsd"]/g' \
  "$a_src/compiler/check/sig/node/ty.blood"
[ "$(grep -c 'Windows", "Wasm", "FreeBsd"' "$a_src/compiler/check/sig/node/ty.blood")" -ge 1 ]
# Make sure Stage A's enum check change applied (op_types checks 4 -> allow 4 or 5).
perl -0pi -e 's/if e\.variants\.len\(\) != 4 \{ false \}/if e.variants.len() != 5 { false }/' \
  "$a_src/compiler/prove/bir/op_types.blood"
[ "$(grep -c 'if e.variants.len() != 5 { false }' "$a_src/compiler/prove/bir/op_types.blood")" -eq 1 ]

sh "$root/tools/stage-bootstrap-ws.sh" "$work/ws-a" "$a_src"

echo "=== Stage A: seed -> cc-a ==="
(
  cd "$work/ws-a"
  export BLOOD_STD_STORE=0 BLOOD_DB="$work/db-a"
  rm -rf "$BLOOD_DB"
  "$seed_blood" load --stage-only .
  "$seed_blood" build --dev blood.drive.main -o "$work/cc-a"
)
"$work/cc-a" version
rm -rf "$work/db-a" "$work/ws-a"

# 3. Stage B: fork tree with @target restricted to the 4 seed OS words (intermediate only).
sh "$root/tools/stage-bootstrap-ws.sh" "$work/ws-b" "$root"
cat > "$work/restrict-targets.pl" <<'PERL'
use strict;
use warnings;
for my $file (@ARGV) {
    open my $in, '<', $file or die "$file: $!";
    my @lines = <$in>;
    close $in;
    my @out;
    for my $line (@lines) {
        if ($line =~ /^\s*\/\//) { push @out, $line; next; }
        unless ($line =~ /\@target\s*\(/) { push @out, $line; next; }
        my $orig_trim = $line;
        $orig_trim =~ s/^\s+|\s+$|\s*;\s*$//g;
        $line =~ s{\@target\s*\(([^)]*)\)}{
            my $inner = $1;
            my ($style) = $inner =~ /os\s*([:=])/;
            $style ||= ':';
            my @vals;
            while ($inner =~ /os\s*[:=]\s*"([a-z]+)"/g) { push @vals, $1; }
            my $has_bsd = grep { $_ eq 'freebsd' } @vals;
            @vals = grep { $_ ne 'freebsd' && $_ ne 'none' } @vals;
            @vals = ('macos') if $has_bsd && !@vals;
            my $joined = join(', ', map { "os$style \"$_\"" } @vals);
            $joined ? "\@target($joined)" : '';
        }ge;
        if ($line !~ /\@target\s*\(/ && $orig_trim =~ /^\@target\s*\([^)]*\);?$/) { next; }
        push @out, $line;
    }
    open my $outf, '>', $file or die "$file: $!";
    print $outf @out;
    close $outf;
}
PERL
find "$work/ws-b" -name '*.blood' -print0 | xargs -0 perl "$work/restrict-targets.pl"
left=$(find "$work/ws-b" -name '*.blood' -exec perl -ne \
  'next if /^\s*\/\//; $n += () = /\@target\([^)]*"(?:freebsd|none)"/g; END { print "$n\n" }' {} + | awk '{s+=$1} END {print s+0}')
[ "$left" = "0" ] || { echo "unrestricted @target entries remain in ws-b" >&2; exit 1; }

echo "=== Stage B: cc-a -> cc-b (restricted @target) ==="
(
  cd "$work/ws-b"
  export BLOOD_STD_STORE=0 BLOOD_DB="$work/db-b"
  rm -rf "$BLOOD_DB"
  "$work/cc-a" load --stage-only .
  "$work/cc-a" build --dev blood.drive.main -o "$work/cc-b"
)
"$work/cc-b" version
rm -rf "$work/cc-a" "$work/db-b" "$work/ws-b"

# 4. Stage C: unmodified checkout built by cc-b, stripped/signed, then sealed with itself.
sh "$root/tools/stage-bootstrap-ws.sh" "$work/ws-final" "$root"
echo "=== Stage C: cc-b -> cc-c (unmodified release build) ==="
(
  cd "$work/ws-final"
  export BLOOD_STD_STORE=0 BLOOD_DB="$work/db-c"
  rm -rf "$BLOOD_DB"
  "$work/cc-b" load --stage-only .
  "$work/cc-b" build blood.drive.main -o "$work/cc-c"
)
rm -rf "$work/db-c" "$work/cc-b" "$work/ws-b"

stage=$work/stage
rm -rf "$stage"
mkdir -p "$stage"
cp "$work/cc-c" "$stage/blood"
chmod 0755 "$stage/blood"
if [ "$(uname -s)" = "Darwin" ]; then
  strip -x "$stage/blood"
  codesign --force --sign - --timestamp=none "$stage/blood"
  codesign --verify --verbose=2 "$stage/blood"
else
  strip "$stage/blood"
fi
cp "$root/LICENSE" "$stage/LICENSE"
[ -f "$root/README.md" ] && cp "$root/README.md" "$stage/README.md" || touch "$stage/README.md"

echo "=== Sealing std-store with the stripped final binary ==="
(
  cd "$work/ws-final"
  env -u BLOOD_STD_STORE BLOOD_DB="$work/db-seal" "$stage/blood" build --std-store="$stage/std-store"
)
[ -d "$stage/std-store/k2-std" ] || { echo "std-store missing k2-std" >&2; exit 1; }
rm -rf "$work/ws-final" "$work/db-seal"

# 5. Smoke-gate the exact packaged binary + std-store (no local std fallback, clean PATH).
smoke_home=$work/seed-isolated
rm -rf "$smoke_home" "$work/smoke-ws" "$work/smoke-blood"
mkdir -p "$smoke_home"
cp -R "$stage/blood" "$stage/std-store" "$smoke_home/"
chmod -R u+rwX "$smoke_home/std-store"

echo "=== Smoke 1: CI stage-1 seed build from staged bootstrap workspace ==="
sh "$root/tools/stage-bootstrap-ws.sh" "$work/smoke-ws" "$root"
(
  cd "$work/smoke-ws"
  env -u BLOOD_STD_STORE "$smoke_home/blood" build --dev blood.drive.main -o "$work/smoke-blood"
)
"$work/smoke-blood" version

echo "=== Smoke 2: ci.yml Gate 3b (seed load --stage-only on full checkout) ==="
(
  cd "$root"
  BLOOD_STD_STORE=0 "$smoke_home/blood" --db "$work/gate3b-db" load --stage-only .
)

archive=$out/blood-${seed_ver}-${platform}.tar.gz
rm -f "$archive"
tar --owner=0 --group=0 --numeric-owner --no-xattrs -czf "$archive" -C "$stage" \
  blood std-store LICENSE README.md
sum=$(sha256_of "$archive")
printf '%s\n' "$sum" > "$out/$platform.sha256"
printf 'fork-seed: wrote %s (%s) sha256=%s\n' "$archive" "$(wc -c < "$archive" | tr -d ' ')" "$sum"
