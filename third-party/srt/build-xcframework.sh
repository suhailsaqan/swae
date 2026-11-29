#!/bin/zsh
# libsrt.xcframework from fixed sources: SRT (Haivision's v1.5.7 with the patches in ./patches) and the
# OpenSSL libcrypto that SRT encrypts with, merged into each slice's libsrt.a. Slices: iOS device (arm64)
# and the simulator (arm64, x86_64), minimum iOS 16.4.
#
#   ./build-xcframework.sh [--install | --verify] [--work <new or empty folder>]
#
# It builds into <work>/out (by default a new folder in $TMPDIR) and prints what it made, with SHA-256s:
# <work>/out/SHA256SUMS has every file of libsrt.xcframework, and first the toolchain that built it.
# With --install it then replaces libsrt.xcframework, Includes/ and SHA256SUMS next to this script.
# With --verify it compares what it built with them instead: every file's SHA-256 against SHA256SUMS here, the
# framework here against SHA256SUMS too, and Includes/ file for file. Exit 0 if all the same, 1 if not.
#
# The sources are checked before they are used:
# - SRT: the tag v1.5.7 as github.com/Haivision/srt serves it must be commit 899348d8...; after the
#   patches, the tree must be 5c14f601... (git's own hash of every file).
# - OpenSSL 3.5.9: the tarball's SHA-256 must be 603f5602... (openssl.org's; the tarball's files are the
#   release tag's).
# Offline: SRT_GIT=<a clone of Haivision/srt> and OPENSSL_TARBALL=<the tarball>, checked the same way.
#
# The patches (./patches, `git format-patch` files, each naming the commit it was taken from):
#   0001-0006  Moblin's fork (github.com/eerimoq/srt, tag moblin-0.4.0, its six commits on v1.5.7): the
#              send callback (srt_send_callback) and SRTO_SRTLAPATCHES, which Swae's SRT and SRTLA code use.
#   0007-0010  upstream master fixes after 1.5.7: #3366 (a division by zero in the send rate estimator),
#              #3406 (control packets with an empty payload), #3401 (srt_cleanup() waiting 1 s), #3409 (a
#              use after free when key material arrives during srt_close()).
#   0011       Swae's: the GC's closing pass retried after 1 ms, not 200 ms, as in 1.5.3 (srt_cleanup()
#              by libsrt's last user took about 200 ms: a switch away from SRT, the end of a relayed broadcast).
#   0012-0013  upstream master fixes after 1.5.7 that a caller can reach on the phone's SRT and SRTLA server:
#              #3385 (FEC: a large drop left the received cells' base stale, so a peer could make the receiver
#              grow its cell list to any size) and #3371 (the receive buffer's positions out of range in message
#              mode without TSBPD: a crash or a wrong buffer state).
#
# Needs Xcode's command line tools, git, curl, perl, python3, and CMake 3.5 or newer (CMAKE=<path to cmake>;
# Kitware's macOS build works). About 4 minutes. Two builds give the same bytes: archive dates zeroed
# (ZERO_AR_DATE), OpenSSL's build date from SRT's commit (SOURCE_DATE_EPOCH), the work folder's path
# mapped away, OpenSSL's install paths fixed (/usr/local), no debug info. Same bytes, that is, with the same
# toolchain: SHA256SUMS's first lines name the one the shipped library was built with (Xcode, its clang and
# SDKs, CMake), and --verify says when this build's differs.
#
# SRT_PATCHES=<folder> and SRT_TREE=<tree hash> build another patch set, only to test it (a red run);
# what comes out of that isn't the shipped library, so --install and --verify refuse to run with either set.
set -euo pipefail
setopt null_glob

HERE=${0:A:h}
SRT_URL=https://github.com/Haivision/srt.git
SRT_TAG=v1.5.7
SRT_COMMIT=899348d8318eb9a3c5a5b6ec43c4a1114288773a
# (Set before the defaults below: an override of either is a test's build, never installed or verified.)
OVERRIDES=()
[[ -z ${SRT_TREE:-} ]] || OVERRIDES+=(SRT_TREE)
[[ -z ${SRT_PATCHES:-} ]] || OVERRIDES+=(SRT_PATCHES)
SRT_TREE=${SRT_TREE:-5c14f601aeaf82de4da1cf6361b5c32960fce82d}
SRT_PATCHES=${SRT_PATCHES:-$HERE/patches}
OPENSSL_VERSION=3.5.9
OPENSSL_URL=https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz
OPENSSL_SHA256=603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
IOS_MIN=16.4
JOBS=${JOBS:-4}

INSTALL=0
VERIFY=0
W=""
while (( $# )); do
  case $1 in
    --install) INSTALL=1 ;;
    --verify) VERIFY=1 ;;
    --work) shift; W=${1:?--work needs a folder} ;;
    *) echo "unknown option: $1 (there are --install, --verify and --work <folder>)"; exit 2 ;;
  esac
  shift
done

die() { echo "build-xcframework.sh: $*" >&2; exit 1; }
(( INSTALL + VERIFY < 2 )) || die "--install or --verify, not both"
if (( INSTALL + VERIFY )) && (( ${#OVERRIDES} )); then
  die "--install and --verify build only the shipped sources: unset ${OVERRIDES[*]} (a build with them is a test's)"
fi
CMAKE=${CMAKE:-$(command -v cmake || true)}
[[ -n $CMAKE && -x $CMAKE ]] || die "no CMake: set CMAKE=<path to cmake>"
for tool in xcrun xcodebuild git curl perl shasum python3; do
  command -v $tool > /dev/null || die "no $tool"
done

if [[ -z $W ]]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/swae-libsrt.XXXXXX")
else
  [[ ! -e $W ]] || [[ -z $(ls -A "$W") ]] || die "$W isn't empty"
  mkdir -p "$W"
fi
W=${W:A}
echo "work folder: $W"
mkdir -p "$W/dl" "$W/out"

# --- SRT, at its tag's commit, patched; the tree checked.
mkdir -p "$W/srt"
git -C "$W/srt" init -q
git -C "$W/srt" fetch -q --depth 1 "${SRT_GIT:-$SRT_URL}" "refs/tags/${SRT_TAG}:refs/tags/${SRT_TAG}"
got=$(git -C "$W/srt" rev-parse "$SRT_TAG^{commit}")
[[ $got == "$SRT_COMMIT" ]] || die "SRT's $SRT_TAG is $got, not $SRT_COMMIT"
git -C "$W/srt" checkout -q "$SRT_COMMIT"
patches=("$SRT_PATCHES"/*.patch)
(( ${#patches} )) || die "no patches in $SRT_PATCHES"
for p in $patches; do
  git -C "$W/srt" apply --index "$p" || die "patch ${p:t} doesn't apply"
done
got=$(git -C "$W/srt" write-tree)
[[ $got == "$SRT_TREE" ]] || die "the patched SRT's tree is $got, not $SRT_TREE"
echo "SRT $SRT_TAG ($SRT_COMMIT) with ${#patches} patches: tree $got"
export SOURCE_DATE_EPOCH=$(git -C "$W/srt" log -1 --format=%ct "$SRT_COMMIT")
export ZERO_AR_DATE=1

# --- OpenSSL's tarball, checked.
TARBALL=${OPENSSL_TARBALL:-$W/dl/openssl-$OPENSSL_VERSION.tar.gz}
[[ -n ${OPENSSL_TARBALL:-} ]] || curl -sSfL -o "$TARBALL" "$OPENSSL_URL"
got=$(shasum -a 256 "$TARBALL" | awk '{print $1}')
[[ $got == "$OPENSSL_SHA256" ]] || die "OpenSSL's tarball is $got, not $OPENSSL_SHA256"
echo "OpenSSL $OPENSSL_VERSION: tarball $got"

# One slice: <name> <OpenSSL target> <SDK> <arch> <minimum version flag>
slice() {
  local name=$1 target=$2 sdk=$3 arch=$4 minflag=$5
  local ossl=$W/openssl/$name
  echo "== $name: OpenSSL ($target)"
  mkdir -p "$ossl"
  tar -xzf "$TARBALL" -C "$ossl"
  ( cd "$ossl/openssl-$OPENSSL_VERSION" &&
    ./Configure "$target" no-shared no-dso no-engine no-tests no-apps no-docs \
      --prefix=/usr/local --openssldir=/usr/local/ssl "$minflag" > "$W/$name-openssl-configure.log" 2>&1 &&
    make -j "$JOBS" build_libs > "$W/$name-openssl-make.log" 2>&1 &&
    make install_dev DESTDIR="$ossl/install" > "$W/$name-openssl-install.log" 2>&1 ) \
    || die "OpenSSL for $name failed: see $W/$name-openssl-*.log"
  echo "== $name: SRT"
  "$CMAKE" -S "$W/srt" -B "$W/build/$name" -G "Unix Makefiles" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MIN -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="-ffile-prefix-map=$W=/swae-libsrt" -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$W=/swae-libsrt" \
    -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DENABLE_APPS=OFF -DENABLE_LOGGING=OFF -DENABLE_MAXREXMITBW=ON \
    -DENABLE_ENCRYPTION=ON -DUSE_ENCLIB=openssl-evp -DUSE_OPENSSL_PC=OFF \
    -DOPENSSL_INCLUDE_DIR="$ossl/install/usr/local/include" \
    -DOPENSSL_CRYPTO_LIBRARY="$ossl/install/usr/local/lib/libcrypto.a" \
    -DOPENSSL_SSL_LIBRARY="$ossl/install/usr/local/lib/libssl.a" \
    > "$W/$name-srt-cmake.log" 2>&1 || die "SRT's CMake for $name failed: see $W/$name-srt-cmake.log"
  "$CMAKE" --build "$W/build/$name" -j "$JOBS" > "$W/$name-srt-make.log" 2>&1 \
    || die "SRT for $name failed: see $W/$name-srt-make.log"
  # SRT and libcrypto in one archive (SRT needs nothing of libssl).
  xcrun libtool -static -no_warning_for_no_symbols -o "$W/build/$name/libsrt-merged.a" \
    "$W/build/$name/libsrt.a" "$ossl/install/usr/local/lib/libcrypto.a"
}

slice os-arm64 ios64-xcrun iphoneos arm64 -mios-version-min=$IOS_MIN
slice sim-arm64 iossimulator-arm64-xcrun iphonesimulator arm64 -mios-simulator-version-min=$IOS_MIN
slice sim-x86_64 iossimulator-x86_64-xcrun iphonesimulator x86_64 -mios-simulator-version-min=$IOS_MIN

mkdir -p "$W/out/os" "$W/out/sim" "$W/out/Includes"
cp "$W/build/os-arm64/libsrt-merged.a" "$W/out/os/libsrt.a"
xcrun lipo -create "$W/build/sim-arm64/libsrt-merged.a" "$W/build/sim-x86_64/libsrt-merged.a" -output "$W/out/sim/libsrt.a"

# The headers Swift imports (module libsrt: srt.h and what it includes; the rest come along as before).
cp "$W/srt/srtcore/"*.h "$W/out/Includes/"
cp "$W/build/os-arm64/version.h" "$W/out/Includes/version.h"
# SRTO_MAXREXMITBW is behind this define in srt.h; the library is built with it.
echo "#define ENABLE_MAXREXMITBW 1" >> "$W/out/Includes/platform_sys.h"
printf 'module libsrt {\n    header "srt.h"\n    export *\n}\n' > "$W/out/Includes/module.modulemap"

xcodebuild -create-xcframework \
  -library "$W/out/sim/libsrt.a" -headers "$W/out/Includes" \
  -library "$W/out/os/libsrt.a" -headers "$W/out/Includes" \
  -output "$W/out/libsrt.xcframework" > "$W/xcframework.log" 2>&1 || die "xcodebuild -create-xcframework failed"
# (xcodebuild lists the two libraries in either order from one run to the next, 2026-11-04: sorted, so two builds give
# the same bytes.)
python3 -I - "$W/out/libsrt.xcframework/Info.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.loads(open(p, 'rb').read())
d['AvailableLibraries'].sort(key=lambda e: e['LibraryIdentifier'])
open(p, 'wb').write(plistlib.dumps(d, fmt=plistlib.FMT_XML, sort_keys=True))
PY

# --- What came out, checked.
X=$W/out/libsrt.xcframework
[[ $(xcrun lipo -archs "$X/ios-arm64/libsrt.a") == "arm64" ]] || die "the device slice isn't arm64 only"
[[ $(xcrun lipo -archs "$X/ios-arm64_x86_64-simulator/libsrt.a" | tr ' ' '\n' | sort | tr '\n' ' ') == "arm64 x86_64 " ]] \
  || die "the simulator slice isn't arm64 and x86_64"
# (grep -c, not -q: under pipefail an early exit of grep would fail the pipe.)
for a in "$X/ios-arm64/libsrt.a" "$X/ios-arm64_x86_64-simulator/libsrt.a"; do
  n=$(strings -a "$a" | grep -c "OpenSSL $OPENSSL_VERSION " || true)
  (( n > 0 )) || die "${a:h:t}: no OpenSSL $OPENSSL_VERSION in it"
  n=$(strings -a "$a" | grep -c -e "$W" -e "$HOME" -e "/Users/" || true)
  (( n == 0 )) || die "${a:h:t}: a build path is in it ($n strings)"
done
grep -q "SRT_VERSION_STRING \"${SRT_TAG#v}\"" "$X/ios-arm64/Headers/version.h" || die "version.h isn't ${SRT_TAG#v}"
echo "== made, $(date -u +%FT%TZ):"
{
  echo "# libsrt.xcframework: SRT $SRT_TAG ($SRT_COMMIT) with ${#patches} patches (tree $SRT_TREE), OpenSSL $OPENSSL_VERSION ($OPENSSL_SHA256)"
  echo "# xcodebuild: $(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')"
  echo "# clang: $(xcrun clang --version | head -1)"
  echo "# sdk: iphoneos $(xcrun --sdk iphoneos --show-sdk-version), iphonesimulator $(xcrun --sdk iphonesimulator --show-sdk-version)"
  echo "# cmake: $("$CMAKE" --version | head -1)"
  ( cd "$W/out" && find libsrt.xcframework -type f | LC_ALL=C sort | while read -r f; do shasum -a 256 "$f"; done )
} > "$W/out/SHA256SUMS"
grep -v -e "/Headers/" "$W/out/SHA256SUMS"
echo "($(grep -c /Headers/ "$W/out/SHA256SUMS") headers; every file's SHA-256 in $W/out/SHA256SUMS)"

if (( INSTALL )); then
  rm -rf "$HERE/libsrt.xcframework" "$HERE/Includes"
  cp -R "$X" "$HERE/libsrt.xcframework"
  cp -R "$W/out/Includes" "$HERE/Includes"
  cp "$W/out/SHA256SUMS" "$HERE/SHA256SUMS"
  echo "installed: $HERE/libsrt.xcframework, $HERE/Includes and $HERE/SHA256SUMS"
fi

if (( VERIFY )); then
  [[ -f $HERE/SHA256SUMS ]] || die "no SHA256SUMS next to the script to verify against"
  differs=0
  # This build against the shipped sums, every file.
  if ! diff <(grep -v '^#' "$HERE/SHA256SUMS") <(grep -v '^#' "$W/out/SHA256SUMS") > "$W/verify-sums.diff"; then
    echo "DIFFERS: this build's files against SHA256SUMS ($W/verify-sums.diff):"; head -20 "$W/verify-sums.diff"
    differs=1
  fi
  # The shipped framework against its own sums.
  ( cd "$HERE" && find libsrt.xcframework -type f | LC_ALL=C sort | while read -r f; do shasum -a 256 "$f"; done ) \
    > "$W/shipped-sums"
  if ! diff <(grep -v '^#' "$HERE/SHA256SUMS") "$W/shipped-sums" > "$W/verify-shipped.diff"; then
    echo "DIFFERS: the framework here against SHA256SUMS ($W/verify-shipped.diff):"; head -20 "$W/verify-shipped.diff"
    differs=1
  fi
  if ! diff -r "$HERE/Includes" "$W/out/Includes" > "$W/verify-includes.diff"; then
    echo "DIFFERS: Includes/ ($W/verify-includes.diff):"; head -20 "$W/verify-includes.diff"
    differs=1
  fi
  if ! diff <(grep '^#' "$HERE/SHA256SUMS") <(grep '^#' "$W/out/SHA256SUMS") > /dev/null; then
    echo "(the toolchain differs: SHA256SUMS here says"; grep '^# [a-z]*:' "$HERE/SHA256SUMS" | sed 's/^/  /'
    echo " and this build"; grep '^# [a-z]*:' "$W/out/SHA256SUMS" | sed 's/^/  /'; echo ")"
  fi
  (( differs )) && exit 1
  echo "verified: every file of libsrt.xcframework ($(grep -vc '^#' "$HERE/SHA256SUMS")) and Includes/ the same as this build"
fi
