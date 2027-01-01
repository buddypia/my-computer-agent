#!/usr/bin/env bash
set -euo pipefail

# Helper launcher for EmbeddingGemma 2 Local Server
# Detects available Python environments with torch + sentence_transformers

PORT="${1:-38765}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_PY="${SCRIPT_DIR}/embeddinggemma_server.py"

PYTHON_BIN=""

if [[ -n "${MCA_PYTHON:-}" && -x "${MCA_PYTHON}" ]]; then
    PYTHON_BIN="${MCA_PYTHON}"
elif [[ -x "${SCRIPT_DIR}/../.venv/bin/python" ]]; then
    PYTHON_BIN="${SCRIPT_DIR}/../.venv/bin/python"
elif [[ -x "${SCRIPT_DIR}/../../.venv/bin/python" ]]; then
    PYTHON_BIN="${SCRIPT_DIR}/../../.venv/bin/python"
elif command -v uv >/dev/null 2>&1; then
    PY_SPEC=">=3.11,<3.15"
    SPEC_PKGS="torch sentence-transformers"
    if command -v shasum >/dev/null 2>&1; then
        SPEC_HASH="$(printf '%s\n%s\n' "${PY_SPEC}" "${SPEC_PKGS}" | shasum -a 256 | awk '{print substr($1, 1, 12)}')"
    elif command -v sha256sum >/dev/null 2>&1; then
        SPEC_HASH="$(printf '%s\n%s\n' "${PY_SPEC}" "${SPEC_PKGS}" | sha256sum | awk '{print substr($1, 1, 12)}')"
    else
        SPEC_HASH="$(python3 -c 'import hashlib, sys; print(hashlib.sha256((sys.argv[1]+"\n"+sys.argv[2]+"\n").encode()).hexdigest()[:12])' "${PY_SPEC}" "${SPEC_PKGS}")"
    fi
    VENV_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/my-computer-agent"
    VENV_DIR="${VENV_ROOT}/embeddinggemma-venv-${SPEC_HASH}"
    LOCK_DIR="${VENV_ROOT}/.lock-embeddinggemma-${SPEC_HASH}"
    if [[ ! -f "${VENV_DIR}/.ready" || ! -x "${VENV_DIR}/bin/python" ]]; then
        mkdir -p "${VENV_ROOT}"
        waited=0
        while ! mkdir "${LOCK_DIR}" 2>/dev/null; do
            if [[ -d "${LOCK_DIR}" ]]; then
                lock_age="$(python3 -c 'import os, time, sys; print(int(time.time()-os.path.getmtime(sys.argv[1])))' "${LOCK_DIR}" 2>/dev/null || echo 0)"
                if [[ "${lock_age}" -ge 300 ]]; then
                    rmdir "${LOCK_DIR}" 2>/dev/null || rm -rf "${LOCK_DIR}" 2>/dev/null || true
                    continue
                fi
            fi
            if [[ "${waited}" -ge 120 ]]; then
                echo "❌ Error: embeddinggemma venv lock timed out (${LOCK_DIR})" >&2
                exit 1
            fi
            sleep 1
            waited=$((waited + 1))
        done
        STAGE_DIR=""
        cleanup_venv_lock() {
            [[ -n "${STAGE_DIR:-}" ]] && rm -rf "${STAGE_DIR}" 2>/dev/null || true
            rmdir "${LOCK_DIR}" 2>/dev/null || rm -rf "${LOCK_DIR}" 2>/dev/null || true
        }
        trap cleanup_venv_lock EXIT INT TERM

        if [[ ! -f "${VENV_DIR}/.ready" || ! -x "${VENV_DIR}/bin/python" ]]; then
            STAGE_DIR="${VENV_DIR}.tmp.$$"
            rm -rf "${STAGE_DIR}"
            uv venv --quiet --python "${PY_SPEC}" "${STAGE_DIR}" 1>&2
            uv pip install --quiet --python "${STAGE_DIR}/bin/python" torch sentence-transformers 1>&2
            touch "${STAGE_DIR}/.ready"
            rm -rf "${VENV_DIR}"
            mv "${STAGE_DIR}" "${VENV_DIR}"
            STAGE_DIR=""
            find "${VENV_ROOT}" -mindepth 1 -maxdepth 1 -type d -name "embeddinggemma-venv-*" ! -name "embeddinggemma-venv-${SPEC_HASH}" ! -name "*.tmp.*" -mtime +7 -exec rm -rf {} + 2>/dev/null || true
        fi
        trap - EXIT INT TERM
        cleanup_venv_lock
    fi
    PYTHON_BIN="${VENV_DIR}/bin/python"
elif command -v python3 >/dev/null 2>&1; then
    PYTHON_BIN="python3"
fi

if [[ -z "${PYTHON_BIN}" ]]; then
    echo "❌ Error: Python with torch & sentence-transformers not found." >&2
    echo "Please set MCA_PYTHON=/path/to/python or install uv." >&2
    exit 1
fi

echo "🚀 Starting EmbeddingGemma 2 server with ${PYTHON_BIN} on port ${PORT}..."
exec "${PYTHON_BIN}" "${SERVER_PY}" --port "${PORT}"
