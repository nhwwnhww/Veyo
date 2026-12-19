#!/usr/bin/env bash
set -euo pipefail

# Veyo Desktop 0-token release script:
# Updates Resources/Info.plist (version + build++), syncs README.md badges & changelog,
# optionally builds DMG, commits cleanly (excluding .swiftpm/.DS_Store), tags, and optionally pushes.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

usage() {
    cat <<'EOF'
Usage: ./scripts/release.sh <version> [--note "changelog bullet"] [--dmg] [--push] [--dry-run]

Examples:
  ./scripts/release.sh 1.2.1 --note "修复缩放边界问题"
  ./scripts/release.sh 1.2.1 --dmg --push
  ./scripts/release.sh 1.2.1 --dry-run
EOF
}

if [[ $# -lt 1 ]]; then
    usage
    exit 1
fi

VERSION=""
NOTE=""
BUILD_DMG=false
DO_PUSH=false
DRY_RUN=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --note)
            NOTE="${2:-}"
            shift 2
            ;;
        --dmg)
            BUILD_DMG=true
            shift
            ;;
        --push)
            DO_PUSH=true
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            usage
            exit 2
            ;;
        *)
            if [[ -z "${VERSION}" ]]; then
                VERSION="${1#v}"
            else
                echo "Unexpected argument: $1" >&2
                exit 2
            fi
            shift
            ;;
    esac
done

if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Error: version must follow X.Y.Z format (got '${VERSION}')" >&2
    exit 1
fi

TAG="v${VERSION}"
INFO_PLIST="Resources/Info.plist"
README="README.md"

CURRENT_VER="$(plutil -extract CFBundleShortVersionString raw "${INFO_PLIST}")"
CURRENT_BUILD="$(plutil -extract CFBundleVersion raw "${INFO_PLIST}")"
NEXT_BUILD=$((CURRENT_BUILD + 1))

if git rev-parse "${TAG}" >/dev/null 2>&1; then
    echo "Error: git tag '${TAG}' already exists. Delete it first or bump the version." >&2
    exit 1
fi

# Collect changelog bullets if README doesn't already have ### vX.Y.Z
PREV_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
if [[ -n "${NOTE}" ]]; then
    CHANGELOG_BODY="- ${NOTE}"
elif [[ -n "${PREV_TAG}" ]]; then
    CHANGELOG_BODY="$(git log "${PREV_TAG}..HEAD" --no-merges --pretty=format:'- %s' || true)"
fi
if [[ -z "${CHANGELOG_BODY:-}" ]]; then
    CHANGELOG_BODY="- Routine updates and bug fixes for ${TAG}."
fi

echo "Release plan for Veyo Desktop:"
echo "  Version: ${CURRENT_VER} (Build ${CURRENT_BUILD}) -> ${VERSION} (Build ${NEXT_BUILD})"
echo "  Tag:     ${TAG}"
echo "  DMG:     ${BUILD_DMG}"
echo "  Push:    ${DO_PUSH}"

if [[ "${DRY_RUN}" == "true" ]]; then
    echo "  Changelog preview:"
    echo "${CHANGELOG_BODY}"
    echo "[dry-run] No files modified."
    exit 0
fi

# 1. Update Info.plist
plutil -replace CFBundleShortVersionString -string "${VERSION}" "${INFO_PLIST}"
plutil -replace CFBundleVersion -string "${NEXT_BUILD}" "${INFO_PLIST}"
plutil -lint "${INFO_PLIST}" >/dev/null

# 2. Sync README.md badges, download text, and changelog section
python3 - "${README}" "${VERSION}" "${CHANGELOG_BODY}" <<'PY'
import re, sys

readme_path, version, body = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(readme_path, "r", encoding="utf-8").read()

# Update version badge and latest release download banner
text = re.sub(r"version-v[0-9]+\.[0-9]+\.[0-9]+-blue", f"version-v{version}-blue", text)
text = re.sub(r'alt="v[0-9]+\.[0-9]+\.[0-9]+"', f'alt="v{version}"', text)
text = re.sub(r"最新版本（`v[0-9]+\.[0-9]+\.[0-9]+`）", f"最新版本（`v{version}`）", text)
text = re.sub(r"Veyo-[0-9]+\.[0-9]+\.[0-9]+-macOS-arm64\.dmg", f"Veyo-{version}-macOS-arm64.dmg", text)

# Insert ### vX.Y.Z under ## 更新日志 (Changelog) if not already present
heading = f"### v{version}"
if heading not in text:
    marker = "## 更新日志 (Changelog)\n"
    if marker in text:
        insertion = f"{marker}\n{heading}\n{body.strip()}\n"
        text = text.replace(marker, insertion, 1)

open(readme_path, "w", encoding="utf-8").write(text)
PY

# 3. Run low-token check before committing
if [[ -x "./scripts/check.sh" ]]; then
    ./scripts/check.sh
fi

# 4. Stage cleanly (exclude .swiftpm and .DS_Store)
git add -A -- ':!.swiftpm' ':!*.DS_Store' ':!.DS_Store'
if git diff --cached --quiet; then
    echo "Nothing staged to commit." >&2
    exit 1
fi

git commit -m "release: Veyo ${TAG}"
git tag -a "${TAG}" -m "Veyo ${TAG}"

echo "Committed and tagged ${TAG} locally."

# 5. Optional DMG build
DMG_PATH="dist/Veyo-${VERSION}-macOS-arm64.dmg"
SHA_PATH="${DMG_PATH}.sha256"
if [[ "${BUILD_DMG}" == "true" ]]; then
    ./scripts/build_app.sh
fi

# 6. Optional push + GitHub Release
if [[ "${DO_PUSH}" == "true" ]]; then
    git push origin main
    git push origin "${TAG}"
    echo "Pushed main and ${TAG} to origin."

    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        NOTES_FILE="$(mktemp)"
        trap 'rm -f "${NOTES_FILE}"' EXIT
        python3 - "${README}" "${VERSION}" > "${NOTES_FILE}" <<'PY'
import re, sys
text = open(sys.argv[1], "r", encoding="utf-8").read()
ver = re.escape(sys.argv[2])
m = re.search(rf"^### v{ver}\n(.*?)(?=\n### v|\n---|\Z)", text, re.S | re.M)
print(m.group(1).strip() if m else f"Veyo v{sys.argv[2]}")
PY
        ASSETS=()
        [[ -f "${DMG_PATH}" ]] && ASSETS+=("${DMG_PATH}")
        [[ -f "${SHA_PATH}" ]] && ASSETS+=("${SHA_PATH}")
        gh release create "${TAG}" "${ASSETS[@]}" --title "Veyo ${TAG}" --notes-file "${NOTES_FILE}"
    else
        echo "Note: gh CLI not logged in; skipped GitHub Release creation."
    fi
else
    echo "Local release ready. Run with --push (or 'git push origin main && git push origin ${TAG}') when ready."
fi
