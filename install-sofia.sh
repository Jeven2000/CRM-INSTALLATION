#!/usr/bin/env bash
# ==============================================================================
# ProjectMata — SOFIA CRM & Telephony Automated Bootstrap Installer
# Repository : https://github.com/Jeven2000/CRM-INSTALLATION
# Website    : https://projectmata.com
# Target OS  : Ubuntu 24.04.x LTS (including fresh Ubuntu 24.04.03 Server)
# ==============================================================================
#
# Usage (One-Liner from SOFIA SuperAdmin Level-9 Dashboard):
#   wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh \
#     | sudo bash -s -- --url "https://YOUR_DOMAIN/sofia/api/release/download?token=YOUR_API_KEY"
#
# Interactive Usage:
#   wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash
#
# Check / Analyze Interrupted Install:
#   wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash -s -- --analyze
#
# Resume From Already-Downloaded ZIP (No Re-Download):
#   wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash -s -- --resume
#
# Optional Flags:
#   --url <URL>             Secured SOFIA Release API download URL (includes ?token=...)
#   --token <API_KEY>       Optional API key (appended if not already in --url)
#   --sha256 <HASH>         Expected SHA-256 hash (auto-fetched from X-Release-SHA256 if omitted)
#   --analyze | --check     Inspect running processes, disk space, downloaded ZIP integrity, & /var/www/html/sofia status
#   --resume                Resume from existing /tmp/sofia-crm-bootstrap/sofia-crm-latest.zip or /var/www/html/sofia (no re-download)
#   --local-zip <PATH>      Use a local ZIP file directly instead of downloading
#   --insecure | -k         Allow self-signed HTTPS certificates on the source server
#   --skip-installer        Download, verify, and deploy to /var/www/html/sofia without running install.sh
#   --installer-args "..."  Extra flags forwarded to /var/www/html/sofia/deploy/installer/install.sh
# ==============================================================================

set -euo pipefail

# ---------- Colors & Logging ----------
if [[ -t 1 ]]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_CYAN='\033[1;36m'
    C_GREEN='\033[1;32m'
    C_YELLOW='\033[1;33m'
    C_RED='\033[1;31m'
else
    C_RESET=''; C_BOLD=''; C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''
fi

log_info()  { echo -e "${C_CYAN}[SOFIA-INSTALL]${C_RESET} $*"; }
log_ok()    { echo -e "${C_GREEN}[OK]${C_RESET} $*"; }
log_warn()  { echo -e "${C_YELLOW}[WARN]${C_RESET} $*"; }
log_error() { echo -e "${C_RED}[ERROR]${C_RESET} $*" >&2; }

banner() {
    echo -e "${C_CYAN}"
    echo "=============================================================================="
    echo "   PROJECTMATA — SOFIA CRM & TELEPHONY AUTOMATED SERVER BOOTSTRAPPER"
    echo "   Repository : https://github.com/Jeven2000/CRM-INSTALLATION"
    echo "   Website    : https://projectmata.com"
    echo "=============================================================================="
    echo -e "${C_RESET}"
}

# ---------- Parse Arguments ----------
DOWNLOAD_URL=""
API_TOKEN=""
EXPECTED_SHA256=""
INSECURE_TLS=0
SKIP_INSTALLER=1
ANALYZE_ONLY=0
RESUME_MODE=0
LOCAL_ZIP=""
INSTALLER_ARGS=""
TARGET_BASE="/var/www/html"
TARGET_DIR="/var/www/html/sofia"
# Use persistent /var/cache (on root disk, survives reboots, avoids small /tmp tmpfs)
WORK_DIR="/var/cache/sofia-crm-bootstrap"
LEGACY_WORK_DIR="/tmp/sofia-crm-bootstrap"
ZIP_FILE="${WORK_DIR}/sofia-crm-latest.zip"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --url)
            DOWNLOAD_URL="${2:-}"
            shift 2
            ;;
        --token|--api-key)
            API_TOKEN="${2:-}"
            shift 2
            ;;
        --sha256)
            EXPECTED_SHA256="${2:-}"
            shift 2
            ;;
        --analyze|--check|--status)
            ANALYZE_ONLY=1
            shift
            ;;
        --resume)
            RESUME_MODE=1
            shift
            ;;
        --local-zip)
            LOCAL_ZIP="${2:-}"
            RESUME_MODE=1
            shift 2
            ;;
        --insecure|-k)
            INSECURE_TLS=1
            shift
            ;;
        --skip-installer)
            SKIP_INSTALLER=1
            shift
            ;;
        --run-installer)
            SKIP_INSTALLER=0
            shift
            ;;
        --installer-args)
            INSTALLER_ARGS="${2:-}"
            shift 2
            ;;
        -h|--help)
            sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            log_warn "Ignoring unknown argument: $1"
            shift
            ;;
    esac
done

if [[ -n "${LOCAL_ZIP}" ]]; then
    ZIP_FILE="${LOCAL_ZIP}"
elif [[ ! -f "${ZIP_FILE}" && -f "${LEGACY_WORK_DIR}/sofia-crm-latest.zip" ]]; then
    WORK_DIR="${LEGACY_WORK_DIR}"
    ZIP_FILE="${LEGACY_WORK_DIR}/sofia-crm-latest.zip"
fi

# ---------- Helper: Run unzip -tq with live SSH keepalive heartbeat ----------
run_unzip_integrity_test() {
    local zf="$1"
    local log_out="${WORK_DIR}/unzip_test.log"
    mkdir -p "${WORK_DIR}"
    rm -f "${log_out}"

    log_info "Running full archive corruption test (unzip -tq) — keepalive ticker active..."
    unzip -tq "${zf}" > "${log_out}" 2>&1 &
    local upid=$!
    local elapsed=0
    while kill -0 "${upid}" 2>/dev/null; do
        sleep 5
        elapsed=$((elapsed + 5))
        printf "\r${C_CYAN}[SOFIA-INSTALL]${C_RESET}   -> Verifying ZIP CRC32 integrity... %ds elapsed (keepalive)" "${elapsed}"
    done
    echo ""
    wait "${upid}"
    local rc=$?
    if [[ ${rc} -ne 0 ]]; then
        tail -n 20 "${log_out}" >&2 || true
        return ${rc}
    fi
    tail -n 3 "${log_out}" || true
    return 0
}

# ---------- Helper: Extract ZIP with live percentage & SSH keepalive ----------
extract_zip_with_progress() {
    local zf="$1"
    local dest="$2"
    local total_entries=0
    total_entries="$(unzip -Z1 "${zf}" 2>/dev/null | wc -l || echo 0)"
    log_info "Extracting archive (${total_entries} entries) to staging directory..."

    local err_log="${WORK_DIR}/unzip_extract.err"
    rm -f "${err_log}"
    unzip -o -q "${zf}" -d "${dest}" 2> "${err_log}" &
    local epid=$!
    local elapsed=0

    while kill -0 "${epid}" 2>/dev/null; do
        sleep 3
        elapsed=$((elapsed + 3))
        local done_files=0
        local done_size="0M"
        done_files="$(find "${dest}" -maxdepth 12 2>/dev/null | wc -l || echo 0)"
        done_size="$(du -sh "${dest}" 2>/dev/null | awk '{print $1}' || echo '0M')"
        if [[ "${total_entries}" -gt 0 ]]; then
            local pct=$(( (done_files * 100) / total_entries ))
            [[ ${pct} -gt 99 ]] && pct=99
            printf "\r${C_CYAN}[SOFIA-INSTALL]${C_RESET}   -> Extracting: %3d%% (%s / %s items | %s extracted | %ds elapsed)   " \
                "${pct}" "${done_files}" "${total_entries}" "${done_size}" "${elapsed}"
        else
            printf "\r${C_CYAN}[SOFIA-INSTALL]${C_RESET}   -> Extracting: %s items (%s extracted | %ds elapsed)   " \
                "${done_files}" "${done_size}" "${elapsed}"
        fi
    done
    echo ""
    wait "${epid}"
    local rc=$?
    if [[ ${rc} -ne 0 ]]; then
        log_error "Extraction failed (exit ${rc}). Last error lines:"
        tail -n 20 "${err_log}" >&2 || true
        return ${rc}
    fi
    log_ok "Extraction complete (100% — $(du -sh "${dest}" 2>/dev/null | awk '{print $1}') extracted in ${elapsed}s)."
    return 0
}

# ==============================================================================
# ANALYZE / CHECK MODE (--analyze | --check)
# ==============================================================================
if [[ "${ANALYZE_ONLY}" -eq 1 ]]; then
    banner
    log_info "Running SOFIA Installation Diagnostics & Recovery Analysis..."
    echo ""

    # 1. Disk Space & Uptime Check
    log_info "[1/5] System Uptime & Disk Space Check (/ and /var/cache):"
    echo "  Uptime: $(uptime -p 2>/dev/null || uptime)"
    df -h / /var/cache /tmp 2>/dev/null | awk 'NR==1 || !seen[$6]++'
    AVAIL_GB="$(df -BG / | awk 'NR==2 {gsub(/G/,"",$4); print $4}')"
    if [[ -n "${AVAIL_GB}" && "${AVAIL_GB}" =~ ^[0-9]+$ && "${AVAIL_GB}" -lt 20 ]]; then
        log_warn "Low free disk space on / (${AVAIL_GB} GB available). Extracting the full ~16 GB codebase requires at least 20+ GB free!"
    else
        log_ok "Disk space looks healthy (${AVAIL_GB:-?} GB free on /)."
    fi

    # 2. Active Background Processes
    echo ""
    log_info "[2/5] Checking active wget / unzip / install.sh processes:"
    ACTIVE_PROCS="$(ps -eo pid,pcpu,pmem,etime,cmd | grep -E 'sofia-crm-latest\.zip|sofia-crm-bootstrap|deploy/installer/install\.sh' | grep -v grep || true)"
    if [[ -n "${ACTIVE_PROCS}" ]]; then
        log_warn "An installation or extraction process is STILL RUNNING:"
        echo "${ACTIVE_PROCS}"
    else
        log_ok "No stuck wget/unzip/install.sh processes currently running."
    fi

    # 3. Downloaded ZIP Status
    echo ""
    log_info "[3/5] Checking downloaded archive (${ZIP_FILE}):"
    ZIP_OK=0
    if [[ -f "${ZIP_FILE}" ]]; then
        ZBYTES="$(stat -c%s "${ZIP_FILE}" 2>/dev/null || echo 0)"
        ZMB="$(awk "BEGIN {printf \"%.2f\", ${ZBYTES}/1048576}")"
        MAGIC_HEX="$(head -c 4 "${ZIP_FILE}" | od -An -tx1 | tr -d ' \n')"
        log_info "  Found: ${ZIP_FILE} (${ZMB} MB / ${ZBYTES} bytes, header=0x${MAGIC_HEX})"

        if [[ -f "${WORK_DIR}/headers.txt" ]]; then
            HLEN="$(grep -i '^content-length:' "${WORK_DIR}/headers.txt" | tail -n 1 | awk -F': ' '{print $2}' | tr -d '\r\n ' || true)"
            HSHA="$(grep -i '^x-release-sha256:' "${WORK_DIR}/headers.txt" | tail -n 1 | awk -F': ' '{print $2}' | tr -d '\r\n ' || true)"
            if [[ -n "${HLEN}" && "${HLEN}" =~ ^[0-9]+$ ]]; then
                if [[ "${ZBYTES}" -eq "${HLEN}" ]]; then
                    log_ok "  Byte size matches server Content-Length (${HLEN} bytes — 100% downloaded)."
                else
                    PCT_DL="$(awk "BEGIN {printf \"%.1f\", (${ZBYTES}*100)/${HLEN}}")"
                    log_warn "  Download incomplete: ${ZBYTES} / ${HLEN} bytes (${PCT_DL}%). Re-run original --url command to resume!"
                fi
            fi
            if [[ -n "${HSHA}" ]]; then
                log_info "  Verifying SHA-256 against saved header..."
                ASHA="$(sha256sum "${ZIP_FILE}" | awk '{print $1}')"
                if [[ "${ASHA,,}" == "${HSHA,,}" ]]; then
                    log_ok "  SHA-256 MATCH: ${ASHA}"
                else
                    log_error "  SHA-256 MISMATCH (expected ${HSHA}, got ${ASHA})."
                fi
            fi
        fi

        if [[ "${MAGIC_HEX}" == "504b0304" ]]; then
            if command -v unzip >/dev/null 2>&1; then
                if run_unzip_integrity_test "${ZIP_FILE}"; then
                    log_ok "  Archive corruption check PASSED (0 corrupted files — ready to resume without re-downloading!)."
                    ZIP_OK=1
                else
                    log_error "  Archive is CORRUPTED or truncated. Re-run the installer with --url to resume/redownload."
                fi
            else
                log_warn "  unzip is not installed yet; cannot run integrity test."
            fi
        else
            log_error "  File is NOT a valid ZIP archive."
        fi
    else
        log_info "  No ZIP file found at ${ZIP_FILE} (either not downloaded yet or already cleaned up after extraction)."
    fi

    # 4. Staging Extraction Folder Status
    echo ""
    log_info "[4/5] Checking staging extraction folder (${WORK_DIR}/extracted):"
    if [[ -d "${WORK_DIR}/extracted" ]]; then
        STAGE_SZ="$(du -sh "${WORK_DIR}/extracted" 2>/dev/null | awk '{print $1}')"
        STAGE_CNT="$(find "${WORK_DIR}/extracted" -maxdepth 10 2>/dev/null | wc -l)"
        log_warn "  Partial/staging extraction folder exists (${STAGE_SZ}, ${STAGE_CNT} items) — interrupted mid-extraction."
    else
        log_ok "  No leftover staging folder."
    fi

    # 5. Target /var/www/html/sofia Status
    echo ""
    log_info "[5/5] Checking target directory (${TARGET_DIR}):"
    TARGET_READY=0
    if [[ -d "${TARGET_DIR}" ]]; then
        TGT_SZ="$(du -sh "${TARGET_DIR}" 2>/dev/null | awk '{print $1}')"
        log_info "  Found ${TARGET_DIR} (${TGT_SZ})."
        if [[ -f "${TARGET_DIR}/deploy/installer/install.sh" && -f "${TARGET_DIR}/router.php" ]]; then
            log_ok "  Core files present (deploy/installer/install.sh & router.php found)."
            TARGET_READY=1
        else
            log_warn "  ${TARGET_DIR} exists but appears incomplete (missing deploy/installer/install.sh or router.php)."
        fi
    else
        log_info "  ${TARGET_DIR} does not exist yet."
    fi

    # Summary & Recommended Next Command
    echo ""
    echo -e "${C_BOLD}==================== RECOMMENDED NEXT ACTION ====================${C_RESET}"
    if [[ -n "${ACTIVE_PROCS}" ]]; then
        echo "  A background process is still working. Wait for it to finish, or re-run --analyze in a minute."
    elif [[ "${ZIP_OK}" -eq 1 ]]; then
        echo -e "  ${C_GREEN}Your ZIP is already downloaded & 100% verified! Resume WITHOUT re-downloading:${C_RESET}"
        echo ""
        echo "    wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash -s -- --resume"
    elif [[ "${TARGET_READY}" -eq 1 ]]; then
        echo -e "  ${C_GREEN}/var/www/html/sofia is already extracted! Launch the full SOFIA installer directly:${C_RESET}"
        echo ""
        echo "    sudo bash /var/www/html/sofia/deploy/installer/install.sh"
    else
        echo -e "  ${C_YELLOW}Re-run your One-Line Installer Command (with --url) from SuperAdmin -> CRM Release & Installer.${C_RESET}"
        echo "  (wget --continue will automatically resume any partial download.)"
    fi
    echo "================================================================="
    exit 0
fi

# ---------- Root Check ----------
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    log_error "This installer must be run as root (use: sudo bash ...)."
    exit 1
fi

banner

# ---------- OS Check ----------
if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    log_info "Detected OS: ${PRETTY_NAME:-Unknown}"
    if [[ "${ID:-}" != "ubuntu" ]]; then
        log_warn "Target OS is ${PRETTY_NAME:-Unknown}. Ubuntu 24.04 LTS is recommended."
    fi
else
    log_warn "Unable to detect /etc/os-release; continuing anyway."
fi

# ---------- Handle --resume Mode (No Re-Download!) ----------
SKIP_DOWNLOAD=0
if [[ "${RESUME_MODE}" -eq 1 ]]; then
    if [[ -f "${ZIP_FILE}" ]]; then
        log_ok "Resume mode: using existing archive ${ZIP_FILE} (skipping download!)."
        SKIP_DOWNLOAD=1
        if [[ -z "${EXPECTED_SHA256}" && -f "${WORK_DIR}/headers.txt" ]]; then
            EXPECTED_SHA256="$(grep -i '^x-release-sha256:' "${WORK_DIR}/headers.txt" | tail -n 1 | awk -F': ' '{print $2}' | tr -d '\r\n ' || true)"
        fi
    elif [[ -f "${TARGET_DIR}/deploy/installer/install.sh" && -f "${TARGET_DIR}/router.php" ]]; then
        log_ok "Resume mode: ${TARGET_DIR} is already extracted! Jumping directly to SOFIA installer..."
        chmod +x "${TARGET_DIR}/deploy/installer/install.sh"
        if [[ "${SKIP_INSTALLER}" -eq 1 ]]; then
            exit 0
        fi
        if [[ -r /dev/tty ]]; then
            # shellcheck disable=SC2086
            sudo bash "${TARGET_DIR}/deploy/installer/install.sh" ${INSTALLER_ARGS} < /dev/tty
        else
            # shellcheck disable=SC2086
            sudo bash "${TARGET_DIR}/deploy/installer/install.sh" ${INSTALLER_ARGS}
        fi
        exit 0
    else
        log_error "Resume requested, but neither ${ZIP_FILE} nor ${TARGET_DIR}/deploy/installer/install.sh was found."
        log_error "Run with --url \"<PUBLIC_DOWNLOAD_LINK>\" to download the archive."
        exit 1
    fi
fi

# ---------- Prompt for Secured Download URL if needed ----------
if [[ "${SKIP_DOWNLOAD}" -eq 0 && -z "${DOWNLOAD_URL}" ]]; then
    echo ""
    log_info "Paste the Direct Public Download API Link (with API key) from:"
    log_info "  SOFIA SuperAdmin Dashboard (Level 9) -> SuperAdmin Access -> CRM Release & Installer"
    echo ""
    if [[ -r /dev/tty ]]; then
        read -r -p "Secured Download URL: " DOWNLOAD_URL < /dev/tty
    else
        log_error "No interactive terminal available and --url was not provided."
        exit 1
    fi
fi

if [[ "${SKIP_DOWNLOAD}" -eq 0 ]]; then
    DOWNLOAD_URL="$(echo "${DOWNLOAD_URL}" | xargs)"
    if [[ -z "${DOWNLOAD_URL}" || ! "${DOWNLOAD_URL}" =~ ^https?:// ]]; then
        log_error "Invalid or empty download URL. Expected https://.../sofia/api/release/download?token=..."
        exit 1
    fi

    if [[ -n "${API_TOKEN}" && "${DOWNLOAD_URL}" != *"token="* && "${DOWNLOAD_URL}" != *"api_key="* ]]; then
        if [[ "${DOWNLOAD_URL}" == *"?"* ]]; then
            DOWNLOAD_URL="${DOWNLOAD_URL}&token=${API_TOKEN}"
        else
            DOWNLOAD_URL="${DOWNLOAD_URL}?token=${API_TOKEN}"
        fi
    fi
fi

# ==============================================================================
# STEP 1: System Update & Base Packages (Apache2, OpenSSH, wget, curl, unzip)
# ==============================================================================
echo ""
log_info "[1/6] Ensuring base prerequisites (apache2, openssh-server, wget, curl, unzip)..."
if ! command -v apache2 >/dev/null 2>&1 || ! command -v unzip >/dev/null 2>&1 || ! command -v wget >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install -y --no-install-recommends \
        apache2 \
        openssh-server \
        wget \
        curl \
        unzip \
        ca-certificates \
        gnupg \
        lsb-release
fi

systemctl enable --now apache2 >/dev/null 2>&1 || true
systemctl enable --now ssh >/dev/null 2>&1 || systemctl enable --now sshd >/dev/null 2>&1 || true
log_ok "Base packages ready and Apache2 + SSH services enabled."

# ==============================================================================
# STEP 2 & 3: Validate API Key & Download Codebase ZIP (Skipped in --resume)
# ==============================================================================
REMOTE_LEN=""
if [[ "${SKIP_DOWNLOAD}" -eq 0 ]]; then
    echo ""
    log_info "[2/6] Verifying API key & checking SOFIA release package headers..."
    mkdir -p "${WORK_DIR}"
    chmod 700 "${WORK_DIR}"

    CURL_TLS_FLAGS=()
    WGET_TLS_FLAGS=()
    if [[ "${INSECURE_TLS}" -eq 1 ]]; then
        CURL_TLS_FLAGS=(-k)
        WGET_TLS_FLAGS=(--no-check-certificate)
    fi

    HEADER_FILE="${WORK_DIR}/headers.txt"
    rm -f "${HEADER_FILE}"

    HTTP_CODE="$(curl -sS -I -L "${CURL_TLS_FLAGS[@]}" -D "${HEADER_FILE}" -o /dev/null -w '%{http_code}' --connect-timeout 20 --max-time 60 "${DOWNLOAD_URL}" || echo "000")"

    if [[ "${HTTP_CODE}" == "000" && "${INSECURE_TLS}" -eq 0 ]]; then
        log_warn "TLS verification failed or server uses a self-signed certificate. Retrying probe with --insecure..."
        INSECURE_TLS=1
        CURL_TLS_FLAGS=(-k)
        WGET_TLS_FLAGS=(--no-check-certificate)
        HTTP_CODE="$(curl -sS -I -L -k -D "${HEADER_FILE}" -o /dev/null -w '%{http_code}' --connect-timeout 20 --max-time 60 "${DOWNLOAD_URL}" || echo "000")"
    fi

    if [[ "${HTTP_CODE}" != "200" ]]; then
        log_error "Release download authorization failed (HTTP ${HTTP_CODE})."
        case "${HTTP_CODE}" in
            401|403)
                log_error "Your API key is missing, invalid, disabled, expired, or has reached its download limit."
                ;;
            404)
                log_error "Release ZIP not found on source server. Build it first in SuperAdmin -> CRM Release & Installer."
                ;;
            429)
                log_error "Rate limit exceeded on source server. Wait 15 minutes and try again with a valid key."
                ;;
            000)
                log_error "Could not reach the source server. Check DNS, firewall, and internet connectivity."
                ;;
        esac
        exit 1
    fi

    REMOTE_SHA256="$(grep -i '^x-release-sha256:' "${HEADER_FILE}" | tail -n 1 | awk -F': ' '{print $2}' | tr -d '\r\n ' || true)"
    REMOTE_LEN="$(grep -i '^content-length:' "${HEADER_FILE}" | tail -n 1 | awk -F': ' '{print $2}' | tr -d '\r\n ' || true)"
    if [[ -z "${REMOTE_LEN}" ]]; then
        REMOTE_LEN="$(grep -i '^x-release-size:' "${HEADER_FILE}" | tail -n 1 | awk -F': ' '{print $2}' | tr -d '\r\n ' || true)"
    fi

    if [[ -z "${EXPECTED_SHA256}" && -n "${REMOTE_SHA256}" ]]; then
        EXPECTED_SHA256="${REMOTE_SHA256}"
    fi

    if [[ -n "${REMOTE_LEN}" && "${REMOTE_LEN}" =~ ^[0-9]+$ ]]; then
        SIZE_MB="$(awk "BEGIN {printf \"%.2f\", ${REMOTE_LEN}/1048576}")"
        log_ok "API key verified! Package size: ${SIZE_MB} MB"
    else
        log_ok "API key verified!"
    fi

    if [[ -n "${EXPECTED_SHA256}" ]]; then
        log_info "Expected SHA-256: ${EXPECTED_SHA256}"
    fi

    # Auto-clean stale cached ZIP whenever the server published a newer release (different SHA-256)
    CACHED_SHA_FILE="${WORK_DIR}/zip.sha256"
    if [[ -f "${ZIP_FILE}" && -n "${EXPECTED_SHA256}" ]]; then
        CACHED_SHA=""
        [[ -f "${CACHED_SHA_FILE}" ]] && CACHED_SHA="$(tr -d '\r\n ' < "${CACHED_SHA_FILE}" 2>/dev/null || true)"
        if [[ -z "${CACHED_SHA}" || "${CACHED_SHA,,}" != "${EXPECTED_SHA256,,}" ]]; then
            log_warn "Cached archive is from a different/untracked release — removing stale ${ZIP_FILE}..."
            rm -f "${ZIP_FILE}" "${CACHED_SHA_FILE}"
        fi
    fi

    # Auto-skip download if local ZIP already matches exact size & release SHA-256
    NEED_WGET=1
    if [[ -f "${ZIP_FILE}" && -n "${REMOTE_LEN}" && "${REMOTE_LEN}" =~ ^[0-9]+$ ]]; then
        LOCAL_SIZE="$(stat -c%s "${ZIP_FILE}" 2>/dev/null || echo 0)"
        if [[ "${LOCAL_SIZE}" -eq "${REMOTE_LEN}" ]]; then
            log_ok "Existing ${ZIP_FILE} already matches exact server size (${REMOTE_LEN} bytes) — skipping re-download!"
            NEED_WGET=0
        elif [[ "${LOCAL_SIZE}" -gt "${REMOTE_LEN}" ]]; then
            rm -f "${ZIP_FILE}" "${CACHED_SHA_FILE}"
        fi
    fi

    if [[ "${NEED_WGET}" -eq 1 ]]; then
        if [[ -n "${EXPECTED_SHA256}" ]]; then
            printf '%s\n' "${EXPECTED_SHA256}" > "${CACHED_SHA_FILE}"
        fi
        echo ""
        log_info "[3/6] Downloading SOFIA CRM codebase archive (showing live percentage)..."
        echo ""
        wget \
            --continue \
            --tries=10 \
            --timeout=30 \
            --read-timeout=60 \
            --show-progress \
            --progress=bar:force:noscroll \
            "${WGET_TLS_FLAGS[@]}" \
            -O "${ZIP_FILE}" \
            "${DOWNLOAD_URL}"
        echo ""
    fi
else
    log_info "[2/6] & [3/6] Skipped (resuming from local verified archive ${ZIP_FILE})."
fi

if [[ ! -s "${ZIP_FILE}" ]]; then
    log_error "Archive file is empty or missing: ${ZIP_FILE}"
    exit 1
fi
DOWNLOADED_BYTES="$(stat -c%s "${ZIP_FILE}")"
DOWNLOADED_MB="$(awk "BEGIN {printf \"%.2f\", ${DOWNLOADED_BYTES}/1048576}")"
log_ok "Archive ready (${DOWNLOADED_MB} MB)."

# ==============================================================================
# STEP 4: Integrity & Corruption Verification (Size, Magic, SHA-256, unzip -tq)
# ==============================================================================
echo ""
log_info "[4/6] Testing downloaded archive for corruption & integrity..."

if [[ -n "${REMOTE_LEN}" && "${REMOTE_LEN}" =~ ^[0-9]+$ && "${DOWNLOADED_BYTES}" -ne "${REMOTE_LEN}" ]]; then
    log_error "Incomplete download! Expected ${REMOTE_LEN} bytes, got ${DOWNLOADED_BYTES} bytes."
    log_error "Re-run the installer command to resume/retry cleanly."
    exit 1
fi

MAGIC_HEX="$(head -c 4 "${ZIP_FILE}" | od -An -tx1 | tr -d ' \n')"
if [[ "${MAGIC_HEX}" != "504b0304" ]]; then
    log_error "Downloaded file is NOT a valid ZIP archive (header=0x${MAGIC_HEX})."
    log_error "The server may have returned an HTML/JSON error instead of the release ZIP."
    rm -f "${ZIP_FILE}"
    exit 1
fi

ACTUAL_SHA256="$(sha256sum "${ZIP_FILE}" | awk '{print $1}')"
if [[ -n "${EXPECTED_SHA256}" ]]; then
    if [[ "${ACTUAL_SHA256,,}" != "${EXPECTED_SHA256,,}" ]]; then
        log_error "SHA-256 CHECKSUM MISMATCH — file is corrupted or tampered!"
        log_error "  Expected : ${EXPECTED_SHA256}"
        log_error "  Actual   : ${ACTUAL_SHA256}"
        rm -f "${ZIP_FILE}" "${WORK_DIR}/zip.sha256"
        exit 1
    fi
    log_ok "SHA-256 verified: ${ACTUAL_SHA256}"
else
    log_info "SHA-256 computed: ${ACTUAL_SHA256}"
fi

if ! run_unzip_integrity_test "${ZIP_FILE}"; then
    log_error "CORRUPTION DETECTED: unzip -t failed! Aborting before modifying /var/www/html."
    if [[ -z "${LOCAL_ZIP}" ]]; then
        rm -f "${ZIP_FILE}"
    fi
    exit 1
fi
log_ok "Archive integrity test PASSED — zero corrupted files."

# ==============================================================================
# STEP 5: Adjust /var/www/html Permissions, Extract & Move to /var/www/html/sofia
# ==============================================================================
echo ""
log_info "[5/6] Preparing ${TARGET_BASE} permissions and extracting to ${TARGET_DIR}..."

mkdir -p "${TARGET_BASE}"
chmod 755 "${TARGET_BASE}"

STAGE_DIR="${WORK_DIR}/extracted"
rm -rf "${STAGE_DIR}"
mkdir -p "${STAGE_DIR}"

extract_zip_with_progress "${ZIP_FILE}" "${STAGE_DIR}"

if [[ -d "${STAGE_DIR}/sofia" && -f "${STAGE_DIR}/sofia/deploy/installer/install.sh" ]]; then
    SRC_DIR="${STAGE_DIR}/sofia"
elif [[ -f "${STAGE_DIR}/deploy/installer/install.sh" ]]; then
    SRC_DIR="${STAGE_DIR}"
else
    log_error "Extracted archive does not contain deploy/installer/install.sh. Aborting."
    exit 1
fi

if [[ -d "${TARGET_DIR}" ]]; then
    BACKUP_DIR="${TARGET_DIR}.backup.$(date +%Y%m%d_%H%M%S)"
    log_warn "Existing ${TARGET_DIR} found — moving it safely to ${BACKUP_DIR}"
    mv "${TARGET_DIR}" "${BACKUP_DIR}"
fi

mv "${SRC_DIR}" "${TARGET_DIR}"

chown -R www-data:www-data "${TARGET_DIR}"
chmod -R u=rwX,g=rX,o=rX "${TARGET_DIR}"
mkdir -p "${TARGET_DIR}/storage" "${TARGET_DIR}/uploads" "${TARGET_DIR}/logs" "${TARGET_DIR}/runtime" "${TARGET_DIR}/backups" "${TARGET_DIR}/certs"
chown -R www-data:www-data "${TARGET_DIR}/storage" "${TARGET_DIR}/uploads" "${TARGET_DIR}/logs" "${TARGET_DIR}/runtime" "${TARGET_DIR}/backups" "${TARGET_DIR}/certs"
chmod -R u=rwX,g=rwX,o=rX "${TARGET_DIR}/storage" "${TARGET_DIR}/uploads" "${TARGET_DIR}/logs" "${TARGET_DIR}/runtime" "${TARGET_DIR}/backups"
chmod 755 "${TARGET_DIR}/certs"
if [[ ! -f "${TARGET_DIR}/uploads/.htaccess" ]]; then
    cat > "${TARGET_DIR}/uploads/.htaccess" <<'HTEOF'
# Defense-in-depth: prevent execution of uploaded scripts while allowing static media and release downloads.
Options -Indexes -ExecCGI
<IfModule mod_php.c>
    php_flag engine off
</IfModule>
<IfModule mod_php8.c>
    php_flag engine off
</IfModule>
<FilesMatch "\.(?:php[0-9]?|phtml|phar|pht|shtml|sh|bash|cgi|pl|py|rb|jsp|asp|aspx)$">
    Require all denied
</FilesMatch>
HTEOF
fi
chown root:www-data "${TARGET_DIR}/uploads/.htaccess"
chmod 644 "${TARGET_DIR}/uploads/.htaccess"
if [[ -f "${TARGET_DIR}/.htaccess" ]]; then
    chown root:www-data "${TARGET_DIR}/.htaccess"
    chmod 644 "${TARGET_DIR}/.htaccess"
fi
find "${TARGET_DIR}/deploy" -type f -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
find "${TARGET_DIR}/docker" -type f -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true

if [[ -z "${LOCAL_ZIP}" ]]; then
    rm -rf "${WORK_DIR}"
else
    rm -rf "${STAGE_DIR}"
fi

# Auto-sanitize /var/www/html/sofia/.env to use this server's actual IP address (strips Master IPs & domains)
DETECTED_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{print $7; exit}' || hostname -I 2>/dev/null | awk '{print $1}' || true)"
if [[ -n "${DETECTED_IP}" && -f "${TARGET_DIR}/.env" ]]; then
    log_info "Updating ${TARGET_DIR}/.env with this server's IP (${DETECTED_IP})..."
    _boot_upsert_env() {
        local k="$1" v="$2"
        if grep -q "^${k}=" "${TARGET_DIR}/.env"; then
            sed -i "s|^${k}=.*|${k}=${v}|" "${TARGET_DIR}/.env"
        else
            echo "${k}=${v}" >> "${TARGET_DIR}/.env"
        fi
    }
    _boot_upsert_env "TERMINAL_HOST" "${DETECTED_IP}"
    _boot_upsert_env "TERMINAL_LOCAL_HOST" "${DETECTED_IP}"
    _boot_upsert_env "TERMINAL_ALLOWED_ORIGINS" "https://${DETECTED_IP}"
    _boot_upsert_env "TERMINAL_DOMAIN" "https://${DETECTED_IP}"
    _boot_upsert_env "SOFIA_PUBLIC_URL" "'https://${DETECTED_IP}'"
    _boot_upsert_env "SOFIA_SERVER_LAN_IP" "${DETECTED_IP}"
    _boot_upsert_env "SOFIA_OMNI_PUBLIC_URL" "https://${DETECTED_IP}/sofia"
    _boot_upsert_env "SOFIA_OMNI_PRIVATE_URL" "https://${DETECTED_IP}/sofia"
    _boot_upsert_env "SOFIA_OMNI_META_REDIRECT_URI" "https://${DETECTED_IP}/sofia/backend/api/oauth/meta_callback.php"
    _boot_upsert_env "SOFIA_TELEPHONY_SIP_DOMAIN" "${DETECTED_IP}"
    _boot_upsert_env "SOFIA_TELEPHONY_REALM" "${DETECTED_IP}"
    _boot_upsert_env "SOFIA_TELEPHONY_WSS_URL" "wss://${DETECTED_IP}:8443/ws"
    _boot_upsert_env "SOFIA_HOST_IP" "${DETECTED_IP}"
    _boot_upsert_env "SOFIA_DB_HOST" "127.0.0.1"
    _boot_upsert_env "DB_HOST" "127.0.0.1"
    _boot_upsert_env "SOFIA_REDIS_HOST" "127.0.0.1"
    _boot_upsert_env "REDIS_HOST" "127.0.0.1"
    _boot_upsert_env "GOOGLE_CALLBACK_URL" "https://${DETECTED_IP}/sofia/webmail/oauth/google/callback"
    chown root:www-data "${TARGET_DIR}/.env"
    chmod 660 "${TARGET_DIR}/.env"
    log_ok "Environment (.env) updated to server IP ${DETECTED_IP} (DB/Redis -> 127.0.0.1)."
fi

log_ok "SOFIA CRM codebase deployed cleanly to ${TARGET_DIR}."

# ==============================================================================
# STEP 6: Auto-Trigger Full SOFIA CRM Installer
# ==============================================================================
INSTALLER_SH="${TARGET_DIR}/deploy/installer/install.sh"
if [[ ! -f "${INSTALLER_SH}" ]]; then
    log_error "Installer script missing: ${INSTALLER_SH}"
    exit 1
fi
chmod +x "${INSTALLER_SH}"

if [[ "${SKIP_INSTALLER}" -eq 1 ]]; then
    echo ""
    echo "========================================================================"
    log_ok "Codebase deployed cleanly to ${TARGET_DIR}!"
    echo "========================================================================"
    echo ""
    echo "Next steps:"
    echo "  1. Review or edit your server environment config (.env):"
    echo "       sudo nano ${TARGET_DIR}/.env"
    echo "     (Set SOFIA_PUBLIC_URL, TERMINAL_DOMAIN, and any custom keys)"
    echo ""
    echo "  2. Run the interactive SOFIA CRM & Telephony installer:"
    echo "       sudo bash ${INSTALLER_SH}"
    echo ""
    exit 0
fi

echo ""
log_info "[6/6] Launching SOFIA CRM Full Installer (${INSTALLER_SH})..."
echo ""

if [[ -r /dev/tty ]]; then
    # shellcheck disable=SC2086
    sudo bash "${INSTALLER_SH}" ${INSTALLER_ARGS} < /dev/tty
else
    # shellcheck disable=SC2086
    sudo bash "${INSTALLER_SH}" ${INSTALLER_ARGS}
fi
