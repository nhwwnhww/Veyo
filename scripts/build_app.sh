#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

QUICK_MODE=false
OUTPUT_APP=""

usage() {
    cat >&2 <<'EOF'
Usage: build_app.sh [--quick] [--output <app_path>]

Options:
  --quick            Fast incremental debug build of Veyo.app (skips DMG & SHA256)
  --output <path>    Destination .app bundle path (implies/used with --quick)
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --quick)
            QUICK_MODE=true
            shift
            ;;
        --output)
            if [[ $# -lt 2 || -z "${2}" ]]; then
                echo "Error: --output requires a non-empty .app path" >&2
                usage
                exit 1
            fi
            OUTPUT_APP="$2"
            shift 2
            ;;
        --output=*)
            OUTPUT_APP="${1#*=}"
            if [[ -z "${OUTPUT_APP}" ]]; then
                echo "Error: --output requires a non-empty .app path" >&2
                usage
                exit 1
            fi
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            usage
            exit 1
            ;;
    esac
done

if [[ -n "${OUTPUT_APP}" ]]; then
    if [[ "${OUTPUT_APP}" == "/" || "${OUTPUT_APP}" != *.app ]]; then
        echo "Error: --output path must be a valid bundle path ending in .app (got '${OUTPUT_APP}')" >&2
        exit 1
    fi
fi

APP_NAME="Veyo"
EXEC_NAME="RawLab"
ARCH="arm64"
INFO_PLIST="${REPO_ROOT}/Resources/Info.plist"
ICON_FILE="${REPO_ROOT}/Resources/AppIcon.icns"

plutil -lint "${INFO_PLIST}" >/dev/null
plutil -lint "${REPO_ROOT}/Resources/en.lproj/InfoPlist.strings" >/dev/null
plutil -lint "${REPO_ROOT}/Resources/zh-Hans.lproj/InfoPlist.strings" >/dev/null
if [[ ! -f "${ICON_FILE}" ]]; then
    echo "Error: app icon not found at ${ICON_FILE}" >&2
    exit 1
fi

VERSION="$(plutil -extract CFBundleShortVersionString raw "${INFO_PLIST}")"
DIST_DIR="${REPO_ROOT}/dist"
if [[ -n "${OUTPUT_APP}" ]]; then
    APP_DIR="${OUTPUT_APP}"
else
    APP_DIR="${DIST_DIR}/${APP_NAME}.app"
fi
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"

DMG_NAME="${APP_NAME}-${VERSION}-macOS-${ARCH}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

if [[ "${QUICK_MODE}" == "true" ]]; then
    BUILD_CONFIG="debug"
    SCRATCH_PATH=".build"
    echo "Building ${APP_NAME} v${VERSION} (${ARCH}, quick incremental debug)..."
else
    BUILD_CONFIG="release"
    SCRATCH_PATH=".build-release"
    echo "Building ${APP_NAME} v${VERSION} (${ARCH}, release)..."
fi

swift build --disable-sandbox -c "${BUILD_CONFIG}" --scratch-path "${SCRATCH_PATH}"

BIN_PATH="$(swift build --disable-sandbox -c "${BUILD_CONFIG}" --scratch-path "${SCRATCH_PATH}" --show-bin-path)/${EXEC_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
    echo "Error: built binary not found at ${BIN_PATH}" >&2
    exit 1
fi

mkdir -p "$(dirname "${APP_DIR}")"
if [[ "${QUICK_MODE}" == "true" ]]; then
    rm -rf "${APP_DIR}"
else
    rm -rf "${APP_DIR}" "${DMG_PATH}" "${SHA_PATH}"
fi
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}/en.lproj" "${RESOURCES_DIR}/zh-Hans.lproj" "${FRAMEWORKS_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${EXEC_NAME}"
chmod 755 "${MACOS_DIR}/${EXEC_NAME}"
cp "${INFO_PLIST}" "${CONTENTS_DIR}/Info.plist"
if [[ "${QUICK_MODE}" == "true" ]]; then
    plutil -replace VeyoDevSourceRoot -string "${REPO_ROOT}" "${CONTENTS_DIR}/Info.plist"
fi
cp "${ICON_FILE}" "${RESOURCES_DIR}/AppIcon.icns"
cp "${REPO_ROOT}/Resources/en.lproj/InfoPlist.strings" "${RESOURCES_DIR}/en.lproj/InfoPlist.strings"
cp "${REPO_ROOT}/Resources/zh-Hans.lproj/InfoPlist.strings" "${RESOURCES_DIR}/zh-Hans.lproj/InfoPlist.strings"

bundle_non_system_dylibs() {
    local target="$1"
    local is_main_exec="$2"
    local deps
    deps="$(otool -L "${target}" | awk 'NR>1 {print $1}' | grep -E '^/(opt/homebrew|usr/local)/' || true)"

    local dep
    for dep in ${deps}; do
        local real_dep
        real_dep="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "${dep}")"
        local dep_name
        dep_name="$(basename "${dep}")"
        local dest_lib="${FRAMEWORKS_DIR}/${dep_name}"

        if [[ ! -f "${dest_lib}" ]]; then
            echo "  Bundling framework dylib: ${dep_name}"
            cp -L "${real_dep}" "${dest_lib}"
            chmod 644 "${dest_lib}"
            install_name_tool -id "@loader_path/${dep_name}" "${dest_lib}"
            bundle_non_system_dylibs "${dest_lib}" "false"
        fi

        if [[ "${is_main_exec}" == "true" ]]; then
            install_name_tool -change "${dep}" "@executable_path/../Frameworks/${dep_name}" "${target}"
        else
            install_name_tool -change "${dep}" "@loader_path/${dep_name}" "${target}"
        fi
    done
}

echo "Bundling non-system dynamic libraries into ${FRAMEWORKS_DIR}..."
bundle_non_system_dylibs "${MACOS_DIR}/${EXEC_NAME}" "true"

if otool -L "${MACOS_DIR}/${EXEC_NAME}" "${FRAMEWORKS_DIR}"/*.dylib | grep -qE '/(opt/homebrew|usr/local)/'; then
    echo "Error: found unbundled Homebrew/local dylib reference after relocation:" >&2
    otool -L "${MACOS_DIR}/${EXEC_NAME}" "${FRAMEWORKS_DIR}"/*.dylib | grep -E '/(opt/homebrew|usr/local)/' >&2
    exit 1
fi

echo "Codesigning ${APP_DIR}..."
for dylib in "${FRAMEWORKS_DIR}"/*.dylib; do
    codesign --force --sign - "${dylib}"
done
codesign --force --deep --sign - "${APP_DIR}"
codesign --verify --deep --strict "${APP_DIR}"

if [[ "${QUICK_MODE}" == "true" ]]; then
    echo ""
    echo "Quick build complete:"
    echo "  App: ${APP_DIR}"
    exit 0
fi

STAGING_DIR="$(mktemp -d)"
cleanup() {
    rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

echo "Packaging ${DMG_PATH}..."
ditto "${APP_DIR}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"
hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING_DIR}" -ov -format UDZO "${DMG_PATH}" >/dev/null

echo "Generating SHA256 checksum..."
(
    cd "${DIST_DIR}"
    shasum -a 256 "${DMG_NAME}" > "${SHA_PATH}"
    shasum -a 256 -c "${SHA_PATH}"
)

echo ""
echo "Release build complete:"
echo "  App:    ${APP_DIR}"
echo "  DMG:    ${DMG_PATH}"
echo "  SHA256: ${SHA_PATH}"
