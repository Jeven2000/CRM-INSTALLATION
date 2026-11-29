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
# Optional Flags:
#   --url <URL>             Secured SOFIA Release API download URL (includes ?token=...)
#   --token <API_KEY>       Optional API key (appended if not already in --url)
#   --sha256 <HASH>         Expected SHA-256 hash (auto-fetched from X-Release-SHA256 if omitted)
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
SKIP_INSTALLER=0
INSTALLER_ARGS=""
TARGET_BASE="/var/www/html"
TARGET_DIR="/var/www/html/sofia"
WORK_DIR="/tmp/sofia-crm-bootstrap"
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
        --insecure|-k)
            INSECURE_TLS=1
            shift
            ;;
        --skip-installer)
            SKIP_INSTALLER=1
            shift
            ;;
        --installer-args)
            INSTALLER_ARGS="${2:-}"
            shift 2
            ;;
        -h|--help)
            sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            log_warn "Ignoring unknown argument: $1"
            shift
            ;;
    esac
done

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

# ---------- Prompt for Secured Download URL if not passed ----------
if [[ -z "${DOWNLOAD_URL}" ]]; then
    echo ""
    log_info "Paste the Direct Public Download API Link (with API key) from:"
    log_info "  SOFIA SuperAdmin Dashboard (Level 9) -> System -> CRM Release & Installer"
    echo ""
    if [[ -r /dev/tty ]]; then
        read -r -p "Secured Download URL: " DOWNLOAD_URL < /dev/tty
    else
        log_error "No interactive terminal available and --url was not provided."
        exit 1
    fi
fi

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

# ==============================================================================
# STEP 1: System Update & Base Packages (Apache2, OpenSSH, wget, curl, unzip)
# ==============================================================================
echo ""
log_info "[1/6] Updating APT package index & installing base prerequisites (apache2, openssh-server, wget, curl, unzip)..."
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

systemctl enable --now apache2 >/dev/null 2>&1 || true
systemctl enable --now ssh >/dev/null 2>&1 || systemctl enable --now sshd >/dev/null 2>&1 || true
log_ok "Base packages installed and Apache2 + SSH services enabled."

# ==============================================================================
# STEP 2: Validate API Key & Fetch Package Metadata (Content-Length & SHA-256)
# ==============================================================================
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

# ==============================================================================
# STEP 3: Download Codebase ZIP with Live Percentage Progress & Resume
# ==============================================================================
echo ""
log_info "[3/6] Downloading SOFIA CRM codebase archive (showing live percentage)..."
echo ""

# Remove any stale incomplete archive if its size exceeds remote length
if [[ -f "${ZIP_FILE}" && -n "${REMOTE_LEN}" && "${REMOTE_LEN}" =~ ^[0-9]+$ ]]; then
    LOCAL_SIZE="$(stat -c%s "${ZIP_FILE}" 2>/dev/null || echo 0)"
    if [[ "${LOCAL_SIZE}" -gt "${REMOTE_LEN}" ]]; then
        rm -f "${ZIP_FILE}"
    fi
fi

wget \
    --continue \
    --tries=5 \
    --timeout=30 \
    --read-timeout=60 \
    --show-progress \
    --progress=bar:force:noscroll \
    "${WGET_TLS_FLAGS[@]}" \
    -O "${ZIP_FILE}" \
    "${DOWNLOAD_URL}"

echo ""
if [[ ! -s "${ZIP_FILE}" ]]; then
    log_error "Downloaded file is empty or missing: ${ZIP_FILE}"
    exit 1
fi
DOWNLOADED_BYTES="$(stat -c%s "${ZIP_FILE}")"
DOWNLOADED_MB="$(awk "BEGIN {printf \"%.2f\", ${DOWNLOADED_BYTES}/1048576}")"
log_ok "Download finished (${DOWNLOADED_MB} MB)."

# ==============================================================================
# STEP 4: Integrity & Corruption Verification (Size, Magic, SHA-256, unzip -t)
# ==============================================================================
echo ""
log_info "[4/6] Testing downloaded archive for corruption & integrity..."

# 4a. Verify exact byte count if server sent Content-Length
if [[ -n "${REMOTE_LEN}" && "${REMOTE_LEN}" =~ ^[0-9]+$ && "${DOWNLOADED_BYTES}" -ne "${REMOTE_LEN}" ]]; then
    log_error "Incomplete download! Expected ${REMOTE_LEN} bytes, got ${DOWNLOADED_BYTES} bytes."
    log_error "Re-run the installer command to resume/retry cleanly."
    exit 1
fi

# 4b. Verify ZIP magic bytes (PK\x03\x04)
MAGIC_HEX="$(head -c 4 "${ZIP_FILE}" | od -An -tx1 | tr -d ' \n')"
if [[ "${MAGIC_HEX}" != "504b0304" ]]; then
    log_error "Downloaded file is NOT a valid ZIP archive (header=0x${MAGIC_HEX})."
    log_error "The server may have returned an HTML/JSON error instead of the release ZIP."
    rm -f "${ZIP_FILE}"
    exit 1
fi

# 4c. Verify SHA-256 checksum
ACTUAL_SHA256="$(sha256sum "${ZIP_FILE}" | awk '{print $1}')"
if [[ -n "${EXPECTED_SHA256}" ]]; then
    if [[ "${ACTUAL_SHA256,,}" != "${EXPECTED_SHA256,,}" ]]; then
        log_error "SHA-256 CHECKSUM MISMATCH — file is corrupted or tampered!"
        log_error "  Expected : ${EXPECTED_SHA256}"
        log_error "  Actual   : ${ACTUAL_SHA256}"
        rm -f "${ZIP_FILE}"
        exit 1
    fi
    log_ok "SHA-256 verified: ${ACTUAL_SHA256}"
else
    log_info "SHA-256 computed: ${ACTUAL_SHA256}"
fi

# 4d. Full CRC32 archive test via unzip -tq
log_info "Running full archive corruption test (unzip -tq)..."
if ! unzip -tq "${ZIP_FILE}"; then
    log_error "CORRUPTION DETECTED: unzip -t failed! Aborting before modifying /var/www/html."
    rm -f "${ZIP_FILE}"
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

unzip -q "${ZIP_FILE}" -d "${STAGE_DIR}"

# Determine extracted source folder (handles both sofia/... and flat archive layouts)
if [[ -d "${STAGE_DIR}/sofia" && -f "${STAGE_DIR}/sofia/deploy/installer/install.sh" ]]; then
    SRC_DIR="${STAGE_DIR}/sofia"
elif [[ -f "${STAGE_DIR}/deploy/installer/install.sh" ]]; then
    SRC_DIR="${STAGE_DIR}"
else
    log_error "Extracted archive does not contain deploy/installer/install.sh. Aborting."
    exit 1
fi

# Backup any existing /var/www/html/sofia before moving
if [[ -d "${TARGET_DIR}" ]]; then
    BACKUP_DIR="${TARGET_DIR}.backup.$(date +%Y%m%d_%H%M%S)"
    log_warn "Existing ${TARGET_DIR} found — moving it safely to ${BACKUP_DIR}"
    mv "${TARGET_DIR}" "${BACKUP_DIR}"
fi

mv "${SRC_DIR}" "${TARGET_DIR}"

# Set clean ownership & permissions for Apache2 + installer scripts
chown -R www-data:www-data "${TARGET_DIR}"
chmod -R u+rwX,g+rwX,o+rX "${TARGET_DIR}"
mkdir -p "${TARGET_DIR}/storage" "${TARGET_DIR}/uploads" "${TARGET_DIR}/logs" "${TARGET_DIR}/runtime" "${TARGET_DIR}/backups" "${TARGET_DIR}/certs"
chown -R www-data:www-data "${TARGET_DIR}/storage" "${TARGET_DIR}/uploads" "${TARGET_DIR}/logs" "${TARGET_DIR}/runtime" "${TARGET_DIR}/backups" "${TARGET_DIR}/certs"
find "${TARGET_DIR}/deploy" -type f -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
find "${TARGET_DIR}/docker" -type f -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true

# Clean up temporary download workspace to reclaim disk space
rm -rf "${WORK_DIR}"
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
    log_ok "Extraction complete (--skip-installer set). Run the installer anytime with:"
    echo "  sudo bash ${INSTALLER_SH}"
    exit 0
fi

echo ""
log_info "[6/6] Launching SOFIA CRM Full Installer (${INSTALLER_SH})..."
echo ""

# Attach /dev/tty so interactive whiptail/TUI prompts work even when launched via `wget -qO- ... | sudo bash`
if [[ -r /dev/tty ]]; then
    # shellcheck disable=SC2086
    sudo bash "${INSTALLER_SH}" ${INSTALLER_ARGS} < /dev/tty
else
    # shellcheck disable=SC2086
    sudo bash "${INSTALLER_SH}" ${INSTALLER_ARGS}
fi
