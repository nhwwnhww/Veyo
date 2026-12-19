#!/usr/bin/env bash
set -euo pipefail

# Veyo Desktop low-token check script:
# Runs architectural lint + swift build (optional --test), writes full logs to
# /tmp/veyo-desktop-check.log, and prints ONLY concise errors (<= 25 lines)
# so neither humans nor AI models waste tokens reading thousands of log lines.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

LOG_FILE="/tmp/veyo-desktop-check.log"
MAX_LINES=25
RUN_TESTS=false
SHOW_WARNINGS=false

for arg in "$@"; do
    case "$arg" in
        --test) RUN_TESTS=true ;;
        --warnings) SHOW_WARNINGS=true ;;
        -h|--help)
            cat <<'EOF'
Usage: ./scripts/check.sh [--test] [--warnings]
  --test      Also run `swift test --disable-sandbox`
  --warnings  Include compiler warnings in truncated output
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

: > "${LOG_FILE}"

# 1. Architectural & safety lint (0-token fast fail)
if [[ -x "./scripts/lint.sh" ]]; then
    if ! ./scripts/lint.sh >> "${LOG_FILE}" 2>&1; then
        echo "FAIL [lint]:"
        tail -n "${MAX_LINES}" "${LOG_FILE}"
        echo "Full log: ${LOG_FILE}"
        exit 1
    fi
fi

# 2. SwiftPM build (incremental, fast)
if ! swift build --disable-sandbox >> "${LOG_FILE}" 2>&1; then
    echo "FAIL [swift build] (showing up to ${MAX_LINES} error lines):"
    if grep -E "error:|fatal error:" "${LOG_FILE}" >/dev/null 2>&1; then
        grep -E "error:|fatal error:" "${LOG_FILE}" | awk '!seen[$0]++' | head -n "${MAX_LINES}"
    else
        tail -n "${MAX_LINES}" "${LOG_FILE}"
    fi
    echo "Full log: ${LOG_FILE}"
    exit 1
fi

# 3. Optional tests
if [[ "${RUN_TESTS}" == "true" ]]; then
    if ! swift test --disable-sandbox >> "${LOG_FILE}" 2>&1; then
        echo "FAIL [swift test] (showing up to ${MAX_LINES} failure lines):"
        if grep -E "error:|failed|XCTAssert|Test Case.*failed" "${LOG_FILE}" >/dev/null 2>&1; then
            grep -E "error:|failed|XCTAssert|Test Case.*failed" "${LOG_FILE}" | head -n "${MAX_LINES}"
        else
            tail -n "${MAX_LINES}" "${LOG_FILE}"
        fi
        echo "Full log: ${LOG_FILE}"
        exit 1
    fi
fi

if [[ "${SHOW_WARNINGS}" == "true" ]]; then
    WARN_COUNT="$(grep -c "warning:" "${LOG_FILE}" || true)"
    if [[ "${WARN_COUNT}" -gt 0 ]]; then
        echo "WARNINGS (${WARN_COUNT} total, showing up to ${MAX_LINES}):"
        grep "warning:" "${LOG_FILE}" | awk '!seen[$0]++' | head -n "${MAX_LINES}"
    fi
fi

if [[ "${RUN_TESTS}" == "true" ]]; then
    echo "PASS: lint + swift build + swift test (0 errors)"
else
    echo "PASS: lint + swift build (0 errors)"
fi

DIFF_STAT="$(git diff --stat 2>/dev/null || true)"
if [[ -n "${DIFF_STAT}" ]]; then
    echo "--- git diff --stat ---"
    echo "${DIFF_STAT}"
fi
