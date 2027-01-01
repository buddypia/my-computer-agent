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
    if [[ ! "${SPEC_HASH}" =~ ^[0-9a-f]{12}$ ]]; then
        echo "❌ Error: invalid hash computed for embeddinggemma spec" >&2
        exit 1
    fi
    VENV_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/my-computer-agent"
    if [[ "${VENV_ROOT}" != /* || -L "${VENV_ROOT}" ]]; then
        echo "❌ Error: unsafe VENV_ROOT (${VENV_ROOT})" >&2
        exit 1
    fi
    VENV_DIR="${VENV_ROOT}/embeddinggemma-venv-${SPEC_HASH}"
    if [[ -L "${VENV_DIR}" ]]; then
        echo "❌ Error: unsafe VENV_DIR symlink (${VENV_DIR})" >&2
        exit 1
    fi
    LOCK_DIR="${VENV_ROOT}/.lock-embeddinggemma-${SPEC_HASH}"

    file_mtime() {
        local out
        out="$(stat -f %m "$1" 2>/dev/null || true)"
        [[ "${out}" =~ ^[0-9]+$ ]] && { printf '%s\n' "${out}"; return 0; }
        out="$(stat -c %Y "$1" 2>/dev/null || true)"
        [[ "${out}" =~ ^[0-9]+$ ]] && { printf '%s\n' "${out}"; return 0; }
        if command -v python3 >/dev/null 2>&1; then
            out="$(python3 -c 'import os, sys; print(int(os.path.getmtime(sys.argv[1])))' "$1" 2>/dev/null || true)"
            [[ "${out}" =~ ^[0-9]+$ ]] && { printf '%s\n' "${out}"; return 0; }
        fi
        return 0
    }

    file_uid() {
        local out
        out="$(stat -f %u "$1" 2>/dev/null || true)"
        [[ "${out}" =~ ^[0-9]+$ ]] && { printf '%s\n' "${out}"; return 0; }
        out="$(stat -c %u "$1" 2>/dev/null || true)"
        [[ "${out}" =~ ^[0-9]+$ ]] && { printf '%s\n' "${out}"; return 0; }
        if command -v python3 >/dev/null 2>&1; then
            out="$(python3 -c 'import os, sys; print(os.stat(sys.argv[1]).st_uid)' "$1" 2>/dev/null || true)"
            [[ "${out}" =~ ^[0-9]+$ ]] && { printf '%s\n' "${out}"; return 0; }
        fi
        return 0
    }

    if [[ ! -d "${VENV_ROOT}" ]]; then
        (umask 077 && mkdir -p "${VENV_ROOT}")
    fi
    root_owner="$(file_uid "${VENV_ROOT}")"
    my_uid="$(id -u)"
    if [[ ! "${root_owner}" =~ ^[0-9]+$ || "${root_owner}" != "${my_uid}" ]]; then
        echo "❌ Error: VENV_ROOT owner mismatch (${VENV_ROOT})" >&2
        exit 1
    fi
    chmod 700 "${VENV_ROOT}" 2>/dev/null || true

    if [[ ! -f "${VENV_DIR}/.ready" || ! -x "${VENV_DIR}/bin/python" ]]; then
        LOCK_HELD=0
        STAGE_DIR=""
        BACKUP_DIR=""
        cleanup_venv_lock() {
            if [[ -n "${STAGE_DIR:-}" && -e "${STAGE_DIR}" ]]; then
                rm -rf "${STAGE_DIR}" 2>/dev/null || true
            fi
            if [[ -n "${BACKUP_DIR:-}" && -e "${BACKUP_DIR}" ]]; then
                if [[ ! -e "${VENV_DIR}" ]]; then
                    mv "${BACKUP_DIR}" "${VENV_DIR}" 2>/dev/null || true
                else
                    rm -rf "${BACKUP_DIR}" 2>/dev/null || true
                fi
            fi
            if [[ "${LOCK_HELD:-0}" -eq 1 ]]; then
                local owner_pid
                owner_pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
                if [[ "${owner_pid}" = "$$" ]]; then
                    rm -f "${LOCK_DIR}/pid" 2>/dev/null || true
                    rmdir "${LOCK_DIR}" 2>/dev/null || true
                elif [[ -z "${owner_pid}" ]]; then
                    rmdir "${LOCK_DIR}" 2>/dev/null || true
                fi
                LOCK_HELD=0
            fi
        }
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap cleanup_venv_lock EXIT

        waited=0
        warned_age=0
        while true; do
            if mkdir_err="$(mkdir "${LOCK_DIR}" 2>&1)"; then
                LOCK_HELD=1
                printf '%s\n' "$$" > "${LOCK_DIR}/pid"
                break
            fi
            if [[ ! -d "${LOCK_DIR}" ]]; then
                echo "❌ Error: failed to create lock (${LOCK_DIR}): ${mkdir_err}" >&2
                exit 1
            fi
            owner_pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
            stale=0
            if [[ "${owner_pid}" =~ ^[0-9]+$ ]]; then
                if ! kill -0 "${owner_pid}" 2>/dev/null; then
                    stale=1
                fi
            else
                lock_mtime="$(file_mtime "${LOCK_DIR}")"
                if [[ "${lock_mtime}" =~ ^[0-9]+$ ]]; then
                    now_ts="$(date +%s)"
                    if [[ $((now_ts - lock_mtime)) -ge 300 ]]; then
                        stale=1
                    fi
                elif [[ "${warned_age}" -eq 0 ]]; then
                    echo "⚠️ Warning: cannot read mtime of ${LOCK_DIR}; waiting until timeout" >&2
                    warned_age=1
                fi
            fi
            if [[ "${stale}" -eq 1 ]]; then
                if [[ "${owner_pid}" =~ ^[0-9]+$ ]]; then
                    cur_pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
                    if [[ "${cur_pid}" = "${owner_pid}" ]] && ! kill -0 "${owner_pid}" 2>/dev/null; then
                        rm -f "${LOCK_DIR}/pid" 2>/dev/null || true
                        rmdir "${LOCK_DIR}" 2>/dev/null || true
                    fi
                else
                    rmdir "${LOCK_DIR}" 2>/dev/null || true
                fi
            fi
            if [[ "${waited}" -ge 300 ]]; then
                echo "❌ Error: embeddinggemma venv lock timed out (${LOCK_DIR})" >&2
                exit 1
            fi
            sleep 1
            waited=$((waited + 1))
        done

        if [[ ! -f "${VENV_DIR}/.ready" || ! -x "${VENV_DIR}/bin/python" ]]; then
            read -r -a pkg_args <<< "${SPEC_PKGS}"
            STAGE_DIR="$(mktemp -d "${VENV_DIR}.tmp.XXXXXX")"
            uv venv --quiet --python "${PY_SPEC}" "${STAGE_DIR}" 1>&2
            uv pip install --quiet --python "${STAGE_DIR}/bin/python" "${pkg_args[@]}" 1>&2
            touch "${STAGE_DIR}/.ready"
            if [[ -e "${VENV_DIR}" ]]; then
                BACKUP_DIR="${VENV_DIR}.old.$$"
                rm -rf "${BACKUP_DIR}"
                mv "${VENV_DIR}" "${BACKUP_DIR}"
            fi
            mv "${STAGE_DIR}" "${VENV_DIR}"
            STAGE_DIR=""
            if [[ -n "${BACKUP_DIR}" ]]; then
                rm -rf "${BACKUP_DIR}"
                BACKUP_DIR=""
            fi
            for cand in "${VENV_ROOT}"/embeddinggemma-venv-*; do
                [[ -d "${cand}" ]] || continue
                base="$(basename "${cand}")"
                [[ "${base}" = "embeddinggemma-venv-${SPEC_HASH}" ]] && continue
                case "${base}" in
                    *.tmp.*|*.old.*)
                        [[ -n "$(find "${cand}" -maxdepth 0 -mtime +1 2>/dev/null || true)" ]] || continue
                        ;;
                    *)
                        if [[ -f "${cand}/.ready" ]]; then
                            [[ -n "$(find "${cand}/.ready" -maxdepth 0 -mtime +7 2>/dev/null || true)" ]] || continue
                        else
                            [[ -n "$(find "${cand}" -maxdepth 0 -mtime +7 2>/dev/null || true)" ]] || continue
                        fi
                        ;;
                esac
                if ! rm -rf "${cand}" 2>/dev/null; then
                    echo "⚠️ Warning: failed to remove stale venv dir: ${cand}" >&2
                fi
            done
        fi
        cleanup_venv_lock
        trap - EXIT INT TERM
    elif [[ -n "$(find "${VENV_DIR}/.ready" -maxdepth 0 -mtime +0 2>/dev/null || true)" ]]; then
        touch "${VENV_DIR}/.ready" 2>/dev/null || true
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
