#!/bin/bash
# Check the setup and build JSC or WebKit (macOS).
#
# Run from the top of a WebKit checkout (github.com/WebKit/WebKit):
#
#   webkit_setup_build.sh jsc              # Debug JavaScriptCore (jsc)
#   webkit_setup_build.sh full             # Debug WebKit (MiniBrowser)
#   webkit_setup_build.sh full --release --run
#   webkit_setup_build.sh jsc --arch arm64e
#   webkit_setup_build.sh full --ref WebKit-7621.2.5.11.8
#   webkit_setup_build.sh full --dry-run   # checks and command only
#
# Options:
#   --debug | --release     build configuration (default: --debug)
#   --arch arm64|arm64e     architecture (default: arm64)
#   --asan                  AddressSanitizer; stays on until
#                           set-webkit-configuration --no-asan
#   --deployment-target X.Y minimum macOS. Default: the SDK's version, or
#                           this Mac's major.minor when it is older
#   --ref <ref>             git checkout --detach <ref> (clean tree)
#   --run                   then smoke-test jsc, or launch MiniBrowser
#   --dry-run               checks only: print, build and change nothing
#   --force                 continue despite a failed disk-space check
#   --no-availability-downgrade
#                           don't add -Wno-error=unguarded-availability
#                           (adding it later recompiles every project)
#   --compat-patches DIR    git apply DIR/*.patch first (skips applied
#                           ones); for tags the public SDK can't build,
#                           see compat_patches/ next to this script
#   --jobs N                parallel compile jobs (default: all cores);
#                           4-6 on 16 GB Macs, WebCore jobs need ~1 GB
#   -h | --help             this text
#
# Needs an Apple-silicon Mac and Xcode (the Command Line Tools alone are
# not enough), matching the source: main needs the latest Xcode, release
# tags an Xcode of their era (Safari 18.x: Xcode 16.2). Pick one with
# DEVELOPER_DIR=/Applications/Xcode-X.app/Contents/Developer.
#
# Log lines: [+] success, [-] warning or failure, [*] information.
# Indented lines are sub-steps of the line above them.

set -u

# _log <tag> <depth> <message...>: one log line, indented by <depth> tabs
_log() {
    local tag=$1 depth=$2 pad=""; shift 2
    while [ "$depth" -gt 0 ]; do pad+=$'\t'; depth=$((depth - 1)); done
    printf '%s%s %s\n' "$pad" "$tag" "$*"
}
info() { _log '[*]' 0 "$@"; }
ok()   { _log '[+]' 0 "$@"; }
warn() { _log '[-]' 0 "$@" >&2; }
die()  { _log '[-]' 0 "$@" >&2; exit 1; }
# the same, one level down: sub-steps of the current step
sinfo() { _log '[*]' 1 "$@"; }
sok()   { _log '[+]' 1 "$@"; }
swarn() { _log '[-]' 1 "$@" >&2; }
sdie()  { _log '[-]' 1 "$@" >&2; exit 1; }

# the header comment above, without the leading "# "
usage() { awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0"; exit 0; }

# ver_lt A B: true if version A < B, comparing major.minor ("15" = "15.0")
ver_lt() {
    local a1=${1%%.*} b1=${2%%.*} a2 b2
    a2=$(echo "$1" | cut -d. -f2); b2=$(echo "$2" | cut -d. -f2)
    [ "$a1" = "$1" ] && a2=0; [ "$b1" = "$2" ] && b2=0
    a2=${a2:-0}; b2=${b2:-0}
    [ "$a1" -lt "$b1" ] || { [ "$a1" -eq "$b1" ] && [ "$a2" -lt "$b2" ]; }
}

# ---------- arguments ----------
TARGET="${1:-}"; [ $# -gt 0 ] && shift
case "$TARGET" in
    jsc|full) ;;
    -h|--help|"") usage ;;
    *) die "First argument must be 'jsc' or 'full' (got '$TARGET')" ;;
esac

# need_val <option> <next arg>: the value must exist and not be a flag
need_val() { [ -n "${2:-}" ] && [[ "$2" != -* ]] || die "$1 needs a value"; }

CONFIG=debug; ARCH=arm64; ASAN=0; DT=""; REF=""; RUN=0; DRY=0; FORCE=0
JOBS=""; NODOWNGRADE=0; PATCHDIR=""
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage ;;
        --debug) CONFIG=debug ;;
        --release) CONFIG=release ;;
        --arch) need_val "$1" "${2:-}"; shift; ARCH=$1
            case "$ARCH" in arm64|arm64e) ;; *) die "--arch must be arm64 or arm64e" ;; esac ;;
        --asan) ASAN=1 ;;
        --deployment-target) need_val "$1" "${2:-}"; shift; DT=$1
            [[ "$DT" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--deployment-target must look like 14.4 (got '$DT')" ;;
        --ref) need_val "$1" "${2:-}"; shift; REF=$1 ;;
        --run) RUN=1 ;;
        --dry-run) DRY=1 ;;
        --force) FORCE=1 ;;
        --no-availability-downgrade) NODOWNGRADE=1 ;;
        --compat-patches) need_val "$1" "${2:-}"; shift; PATCHDIR=$1
            [ -d "$PATCHDIR" ] || die "--compat-patches: '$PATCHDIR' is not a directory" ;;
        --jobs) need_val "$1" "${2:-}"; shift; JOBS=$1
            [[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "--jobs needs a positive number (got '$JOBS')" ;;
        *) die "Unknown option: $1 (see --help)" ;;
    esac
    shift
done
CONFIG_DIR=$(echo "${CONFIG:0:1}" | tr '[:lower:]' '[:upper:]')${CONFIG:1}   # Debug/Release

# ---------- 1. check the setup ----------
info "Checking the setup"

# the checkout; run again after --ref, since another ref can differ
check_checkout() {
    [ -x Tools/Scripts/build-webkit ] && [ -x Tools/Scripts/build-jsc ] \
        || sdie "Not the top of a WebKit checkout (no Tools/Scripts/build-webkit)"
    [ -d Source/JavaScriptCore ] || sdie "Source/JavaScriptCore missing: not a full checkout?"
    if [ "$TARGET" = full ]; then
        local d
        for d in Source/WebCore Source/WebKit Source/ThirdParty/ANGLE Tools/MiniBrowser; do
            [ -n "$(ls -A "$d" 2>/dev/null)" ] \
                || sdie "$d is missing or empty (sparse checkout?); a full build needs all of Source/"
        done
    else
        # WebKit's scripts find the checkout root through Source/WebCore,
        # even for JSC-only builds; an empty directory is enough.
        [ -d Source/WebCore ] || sdie "Source/WebCore missing; WebKit's scripts use it to find the checkout root"
    fi
}
describe_checkout() {
    echo "$(pwd) ($(git rev-parse --short HEAD 2>/dev/null) $(git describe --tags --exact-match 2>/dev/null || true))"
}
check_checkout
sok "Checkout: $(describe_checkout)"

# the machine
[ "$(uname -s)" = Darwin ] || sdie "This script is for macOS"
[ "$(uname -m)" = arm64 ] || sdie "Expected an Apple-silicon Mac (uname -m: $(uname -m)); use a native arm64 shell"
HOST_VER=$(sw_vers -productVersion); HOST_MAJOR=${HOST_VER%%.*}
HOST_MINOR=$(echo "$HOST_VER" | cut -s -d. -f2); HOST_MINOR=${HOST_MINOR:-0}
HOST_MM="$HOST_MAJOR.$HOST_MINOR"
sinfo "Host: macOS $HOST_VER, $(sysctl -n hw.ncpu) cores, $(( $(sysctl -n hw.memsize) / 1073741824 )) GB RAM"

# Xcode: prefer the selected developer dir; if that is only the Command
# Line Tools, fall back to the newest Xcode*.app in /Applications (by its
# version, not its file name)
if [ -n "${DEVELOPER_DIR:-}" ]; then
    [[ "$DEVELOPER_DIR" == *CommandLineTools* ]] \
        && sdie "DEVELOPER_DIR=$DEVELOPER_DIR is the Command Line Tools; point it at an Xcode.app/Contents/Developer"
    [ -d "$DEVELOPER_DIR" ] || sdie "DEVELOPER_DIR=$DEVELOPER_DIR does not exist"
else
    SEL=$(xcode-select -p 2>/dev/null || true)
    if [ -z "$SEL" ] || [[ "$SEL" == *CommandLineTools* ]]; then
        XCODES=$(for a in /Applications/Xcode*.app; do
                    [ -d "$a" ] || continue
                    v=$(defaults read "$a/Contents/Info" CFBundleShortVersionString 2>/dev/null) \
                        && echo "$v $a"
                 done | sort -V)
        [ -n "$XCODES" ] || sdie "No Xcode.app in /Applications; the Command Line Tools alone can't build WebKit"
        XC=$(echo "$XCODES" | tail -1 | cut -d' ' -f2-)
        export DEVELOPER_DIR="$XC/Contents/Developer"
        swarn "xcode-select points at the Command Line Tools; using $XC for this run (permanently: sudo xcode-select -s $XC)"
        if [ "$(echo "$XCODES" | wc -l)" -gt 1 ]; then
            swarn "Installed Xcodes (older tags may need an older one, via DEVELOPER_DIR):"
            echo "$XCODES" | sed 's/^/\t\t/' >&2
        fi
    fi
fi
XCODE_VER=$(xcodebuild -version 2>/dev/null | awk 'NR==1{print $2}')
[ -n "$XCODE_VER" ] || sdie "xcodebuild doesn't work; open Xcode once, or run: sudo xcodebuild -runFirstLaunch"
xcodebuild -license check >/dev/null 2>&1 \
    || sdie "Xcode license not accepted; run: sudo xcodebuild -license accept"
xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1 \
    || sdie "Xcode first-launch setup not done; run: sudo xcodebuild -runFirstLaunch"
SDK_VER=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || sdie "No macOS SDK found via xcrun"
sok "Xcode $XCODE_VER, macOS SDK $SDK_VER"

# A stray SDKROOT (often the Command Line Tools SDK) makes WebKit's
# Makefile pass --sdk <path>, which fails with "Couldn't determine
# platform name from Xcode SDK"
if [ -n "${SDKROOT:-}" ]; then
    swarn "Unsetting SDKROOT=$SDKROOT for this build"; unset SDKROOT
fi

# Build output directory (honors WEBKIT_OUTPUTDIR) and the sanitizers
# stored there by set-webkit-configuration. They stay on across runs.
BASE_DIR=$(Tools/Scripts/webkit-build-directory --top-level 2>/dev/null | tail -1)
BASE_DIR=${BASE_DIR:-$(pwd)/WebKitBuild}
SAN_ON=""
for s in ASan TSan UBSan; do
    [ "$(cat "$BASE_DIR/$s" 2>/dev/null)" = YES ] && SAN_ON+="$s "
done
[ $ASAN -eq 1 ] && [[ "$SAN_ON" != *ASan* ]] && SAN_ON+="ASan "
SAN_ON=${SAN_ON% }
[ -n "$SAN_ON" ] && sinfo "Sanitizers on for this build: $SAN_ON (stored in $BASE_DIR)"

# Deployment target. WebKit doesn't set one, so Xcode uses the SDK's
# version and binaries then don't start on an older Mac ("built for macOS
# X which is newer than running OS"). Use this Mac's exact major.minor:
# WebKit needs point-release APIs (IOSurfaceSetOwnershipIdentity needs
# 14.4, not 14.0).
if [ -z "$DT" ] && ver_lt "$HOST_MM" "$SDK_VER"; then
    DT=$HOST_MM
    swarn "This Mac (macOS $HOST_VER) is older than the SDK ($SDK_VER): targeting macOS $DT"
elif [ -n "$DT" ] && ver_lt "$HOST_MM" "$DT"; then
    swarn "Deployment target $DT is newer than this Mac (macOS $HOST_VER): the binaries won't run here"
fi
RETARGETED=0
[ -n "$DT" ] && ver_lt "$DT" "$SDK_VER" && RETARGETED=1
[ "$TARGET" = full ] && [ $RETARGETED -eq 1 ] \
    && swarn "Retargeted full builds can hit -Wunguarded-availability errors; macOS >= $SDK_VER is the reliable setup"

# Disk. Rough minimums: Debug JSC measured ~5.5 GB, full-WebKit figures
# are conservative estimates. Measured where the build output goes.
case "$TARGET-$CONFIG" in
    jsc-debug) NEED=15 ;; jsc-release) NEED=10 ;;
    full-debug) NEED=100 ;; full-release) NEED=60 ;;
esac
DF_DIR=$BASE_DIR; [ -d "$DF_DIR" ] || DF_DIR=$(dirname "$BASE_DIR"); [ -d "$DF_DIR" ] || DF_DIR=.
FREE=$(df -g "$DF_DIR" | awk 'NR==2{print $4}')
if [ "$FREE" -lt "$NEED" ]; then
    if [ $FORCE -eq 1 ]; then swarn "Only ${FREE} GB free (want >= ${NEED} GB); continuing because of --force"
    else sdie "Only ${FREE} GB free in $DF_DIR; a $TARGET $CONFIG build wants >= ${NEED} GB (override: --force)"; fi
else
    sok "Disk: ${FREE} GB free (want >= ${NEED} GB)"
fi

# Xcode 26+ ships the Metal toolchain as a separate download. Only the
# full build compiles Metal shaders; skip the download when it's present.
if [ "$TARGET" = full ] && [ "${XCODE_VER%%.*}" -ge 26 ] 2>/dev/null; then
    if xcrun metal --version >/dev/null 2>&1; then
        sok "Metal toolchain present"
    elif [ $DRY -eq 1 ]; then
        sinfo "Would run: xcodebuild -downloadComponent MetalToolchain"
    else
        xcodebuild -downloadComponent MetalToolchain >/dev/null || sdie "Metal toolchain download failed"
        sok "Metal toolchain installed"
    fi
fi

# ---------- 2. prepare the checkout ----------
info "Preparing the checkout"
CHANGED=0

if [ -n "$REF" ]; then
    DIRTY=$(git status --porcelain --untracked-files=no)
    if [ -n "$DIRTY" ]; then
        swarn "Local changes:"
        echo "$DIRTY" | sed 's/^/\t\t/' >&2
        sdie "--ref needs a clean tree; revert the changes you don't need: git checkout -- . (or git stash)"
    fi
    git rev-parse --verify --quiet "$REF^{commit}" >/dev/null \
        || sdie "Unknown ref '$REF' (git fetch origin --tags first?)"
    if [ $DRY -eq 1 ]; then sinfo "Would run: git checkout --detach $REF"
    else
        OLD_HEAD=$(git rev-parse HEAD)
        git checkout --quiet --detach "$REF" || sdie "git checkout $REF failed"
        sok "Checked out $REF"
        check_checkout
        if [ "$(git rev-parse HEAD)" != "$OLD_HEAD" ] && [ -d "$BASE_DIR/$CONFIG_DIR" ]; then
            swarn "Switched refs over an existing build; if it fails oddly, remove $BASE_DIR/$CONFIG_DIR"
        fi
    fi
    CHANGED=1
fi

# libpas (pas_lock.h) on some 2025 trees picks os_unfair_lock_lock_with_
# flags by SDK version, not deployment target: fails when targeting 14.
# In a dry run with --ref, look at the file in that ref.
PASLOCK=Source/bmalloc/libpas/src/libpas/pas_lock.h
PASLOCK_OLD='(PAS_PLATFORM(MAC) && __MAC_OS_X_VERSION_MAX_ALLOWED >= 150000)'
paslock_needs_fix() {
    if [ $DRY -eq 1 ] && [ -n "$REF" ]; then
        git show "$REF:$PASLOCK" 2>/dev/null | grep -qF "$PASLOCK_OLD"
    else
        grep -qF "$PASLOCK_OLD" "$PASLOCK" 2>/dev/null
    fi
}
if [ -n "$DT" ] && ver_lt "$DT" 15.0 && paslock_needs_fix; then
    if [ $DRY -eq 1 ]; then sinfo "Would patch $PASLOCK (MAX_ALLOWED -> MIN_REQUIRED) for macOS $DT"
    else
        sed -i '' 's/(PAS_PLATFORM(MAC) \&\& __MAC_OS_X_VERSION_MAX_ALLOWED >= 150000)/(PAS_PLATFORM(MAC) \&\& __MAC_OS_X_VERSION_MIN_REQUIRED >= 150000)/' "$PASLOCK"
        sok "Patched $PASLOCK for macOS $DT (review: git diff $PASLOCK)"
    fi
    CHANGED=1
fi

# Compatibility patches: check every pending one first, then apply them
# all in one git apply, which is all-or-nothing and applies in order.
if [ -n "$PATCHDIR" ]; then
    sinfo "Compatibility patches from $PATCHDIR"
    if [ $DRY -eq 1 ] && [ -n "$REF" ]; then
        _log '[*]' 2 "Checks skipped: they need $REF checked out (run without --dry-run)"
    else
        TODO=()
        for patch in "$PATCHDIR"/*.patch; do
            [ -e "$patch" ] || continue
            if git apply --reverse --check "$patch" >/dev/null 2>&1; then
                _log '[*]' 2 "Already applied: $(basename "$patch")"
            else
                TODO+=("$patch")
            fi
        done
        if [ ${#TODO[@]} -gt 0 ]; then
            if ! CHECK_ERR=$(git apply --check "${TODO[@]}" 2>&1); then
                echo "$CHECK_ERR" | sed 's/^/\t\t/' >&2
                sdie "Patches don't apply to this checkout (wrong WebKit version?); nothing was applied"
            fi
            if [ $DRY -eq 1 ]; then
                for p in "${TODO[@]}"; do _log '[*]' 2 "Would apply: $(basename "$p")"; done
            else
                git apply "${TODO[@]}" || sdie "git apply failed; nothing was applied"
                for p in "${TODO[@]}"; do _log '[+]' 2 "Applied: $(basename "$p")"; done
            fi
            CHANGED=1
        fi
    fi
fi

if [ $ASAN -eq 1 ]; then
    if [ $DRY -eq 1 ]; then sinfo "Would run: Tools/Scripts/set-webkit-configuration --asan"
    else
        Tools/Scripts/set-webkit-configuration --asan || sdie "set-webkit-configuration --asan failed"
        sok "AddressSanitizer enabled"
        swarn "ASan stays on in this checkout until: Tools/Scripts/set-webkit-configuration --no-asan"
    fi
    CHANGED=1
fi
[ $CHANGED -eq 0 ] && sinfo "Nothing to change"
[ -n "$REF" ] && [ $DRY -eq 0 ] && sok "Checkout now: $(describe_checkout)"

# ---------- 3. build ----------
# build-jsc goes through make: KEY=VALUE become make variables, ARCHS
# picks the architecture and ARGS carries extra xcodebuild settings.
# build-webkit passes KEY=VALUE straight to xcodebuild.
DOWNGRADE=""
if [ "$TARGET" = jsc ]; then
    CMD=(Tools/Scripts/build-jsc "--$CONFIG")
    [ "$ARCH" = arm64e ] && CMD+=("ARCHS=arm64e")
    XARGS=""; [ -n "$DT" ] && XARGS="MACOSX_DEPLOYMENT_TARGET=$DT"
    [ -n "$JOBS" ] && XARGS="${XARGS:+$XARGS }-jobs $JOBS"
    [ -n "$XARGS" ] && CMD+=("ARGS=$XARGS")
else
    CMD=(Tools/Scripts/build-webkit "--$CONFIG")
    [ "$ARCH" = arm64e ] && CMD+=(--architecture arm64e)
    [ -n "$DT" ] && CMD+=("MACOSX_DEPLOYMENT_TARGET=$DT")
    [ -n "$JOBS" ] && CMD+=(-jobs "$JOBS")
    # Retargeting below the SDK trips -Werror=unguarded-availability in
    # WebKit's own code. Downgrade just those to warnings, through a
    # variable CommonBase.xcconfig adds to every project's warning flags.
    # Any sanitizer (and the static analyzer) uses that variable too, so
    # leave it alone then. Newer-macOS code paths may crash if exercised
    # on this older macOS.
    if [ $RETARGETED -eq 1 ] && [ $NODOWNGRADE -eq 0 ]; then
        if [ -n "$SAN_ON" ]; then DOWNGRADE=sanitizer
        else
            CMD+=("WK_SANITIZER_WARNING_CFLAGS=-Wno-error=unguarded-availability-new -Wno-error=unguarded-availability")
            DOWNGRADE=yes
        fi
    fi
fi

info "Building $TARGET ($CONFIG, $ARCH)"
CMD_TEXT=$(printf '%q ' "${CMD[@]}"); sinfo "Command: ${CMD_TEXT% }"
[ "$DOWNGRADE" = yes ] && swarn "Downgrading -Wunguarded-availability errors to warnings for this retargeted build"
[ "$DOWNGRADE" = sanitizer ] && swarn "Not downgrading availability errors: $SAN_ON uses the same flag variable"
if [ $DRY -eq 1 ]; then info "Dry run: nothing built"; exit 0; fi

mkdir -p "$BASE_DIR" || die "Can't create $BASE_DIR"
LOG="$BASE_DIR/setup-build-$TARGET-$CONFIG-$ARCH.log"
if [ -f "$LOG" ]; then
    mv -f "$LOG" "${LOG%.log}.prev.log"
    sinfo "Previous log kept as ${LOG%.log}.prev.log"
fi
sinfo "Full log: $LOG"

START=$(date +%s)
"${CMD[@]}" 2>&1 | tee "$LOG" \
    | grep --line-buffered -E 'error:|\*\* BUILD (SUCCEEDED|FAILED)|is now built' \
    | sed -l 's/^/\t/'
RC=${PIPESTATUS[0]}
ELAPSED=$(( $(date +%s) - START ))
TOOK="$((ELAPSED / 60)) min $((ELAPSED % 60)) s"
if [ "$RC" -ne 0 ]; then
    grep -E ' error:' "$LOG" | head -20 | sed 's/^/\t/' >&2
    warn "Build failed after $TOOK (exit $RC); see $LOG"
    exit "$RC"
fi

# webkit-build-directory reads the stored configuration (ASan etc.) itself
PRODUCTS=$(Tools/Scripts/webkit-build-directory "--$CONFIG" --configuration 2>/dev/null | tail -1)
[ -n "$PRODUCTS" ] && [ -d "$PRODUCTS" ] \
    || die "Build succeeded, but the products directory wasn't found (webkit-build-directory: '$PRODUCTS')"
ok "Build succeeded in $TOOK: $PRODUCTS ($(du -sh "$BASE_DIR" 2>/dev/null | awk '{print $1}') in $BASE_DIR)"

# ---------- 4. smoke test and next steps ----------
arm64e_note() {
    [ "$ARCH" = arm64e ] || return 0
    warn "arm64e: macOS runs arm64e code not built by Apple only with the"
    swarn "-arm64e_preview_abi boot argument, which needs lowered security"
    swarn "settings from Recovery. Use a dedicated test machine for that."
}

if [ "$TARGET" = jsc ]; then
    if [ $RUN -eq 1 ]; then
        OUT=$(DYLD_FRAMEWORK_PATH="$PRODUCTS" "$PRODUCTS/jsc" -e 'print("jsc " + (6*7))' 2>&1)
        if [ "$OUT" = "jsc 42" ]; then ok "Smoke test passed: $OUT"
        else warn "Smoke test printed: $OUT"; fi
    fi
    info "Next steps"
    sinfo "Run JavaScript:  DYLD_FRAMEWORK_PATH=$PRODUCTS $PRODUCTS/jsc file.js"
    sinfo "JSC tests:       Tools/Scripts/run-javascriptcore-tests --$CONFIG"
    sinfo "Engine options:  DYLD_FRAMEWORK_PATH=$PRODUCTS $PRODUCTS/jsc --options"
    arm64e_note
else
    info "Next steps"
    sinfo "MiniBrowser:   Tools/Scripts/run-minibrowser --$CONFIG"
    sinfo "Safari:        Tools/Scripts/run-safari --$CONFIG (installed Safari on this build)"
    sinfo "Layout tests:  Tools/Scripts/run-webkit-tests --$CONFIG"
    arm64e_note
    if [ $RUN -eq 1 ]; then
        info "Launching MiniBrowser (quit it to return to the shell)"
        exec Tools/Scripts/run-minibrowser "--$CONFIG"
    fi
fi
exit 0

# EOF
