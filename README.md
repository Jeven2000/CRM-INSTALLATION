# ProjectMata — SOFIA CRM & Telephony Enterprise Installer

[![Ubuntu 24.04 LTS](https://img.shields.io/badge/Ubuntu-24.04%20LTS-E95420?logo=ubuntu&logoColor=white)](https://ubuntu.com/)
[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](./LICENSE)
[![Website](https://img.shields.io/badge/ProjectMata-projectmata.com-0F62FE)](https://projectmata.com)

Official automated server bootstrapper and installation guide for **ProjectMata SOFIA CRM & Telephony**.

> **Exclusive Distribution Notice:** This repository is exclusively for deploying licensed **ProjectMata SOFIA CRM & Telephony** instances. A valid **SuperAdmin (Level 9) Release API Key** from an authorized SOFIA distribution server is required to download the codebase archive.  
> Interested in SOFIA CRM & Telephony for your organization? Visit **[https://projectmata.com](https://projectmata.com)**.

---

## System Requirements

| Requirement | Minimum | Recommended (Production) |
| :--- | :--- | :--- |
| **Operating System** | Ubuntu 24.04 LTS Server (`amd64`) | Ubuntu 24.04.2 / 24.04.3 LTS Server (`amd64`) |
| **CPU** | 4 vCPU | 8+ vCPU |
| **Memory (RAM)** | 8 GB | 16–32 GB |
| **Storage** | 40 GB SSD | 100+ GB NVMe SSD |
| **Privileges** | `root` or `sudo` user | `root` or `sudo` user |
| **Network** | Outbound HTTPS (443) + LAN/Static IP | Static LAN/Public IP with required SIP/WSS/HTTP ports |

---

## Quick Start Installation

### Method 1 — One-Line Automated Install (Recommended)

1. Log in to your existing **SOFIA CRM** as **SuperAdmin (Level 9)**.
2. Navigate to **SuperAdmin Access → CRM Release & Installer**.
3. Ensure the release ZIP is built (**Build / Rebuild ZIP**), then click **Copy Installer Command** on your active API key.
4. Paste and run the command on your fresh **Ubuntu 24.04.x** server:

```bash
wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh \
  | sudo bash -s -- --url "https://YOUR_PUBLIC_DOMAIN/sofia/api/release/download?token=YOUR_API_KEY"
```

### Method 2 — Interactive Prompt Install

If you prefer to paste your secured download link interactively:

```bash
wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash
```

When prompted, paste the **Direct Public Download API Link** (which includes your API key) from the SuperAdmin dashboard.

> **Fresh Ubuntu 24.04.03 Minimal Servers:** If `wget` is not yet installed on a brand-new server, install it first with `sudo apt update && sudo apt install -y wget` or use `curl`:
> ```bash
> curl -fsSL https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash
> ```

---

## Check, Test, Analyze & Resume Commands (Copy & Paste)

If your SSH/PuTTY session disconnects during downloading, integrity verification (`unzip -tq`), or extraction, **you do not need to re-download the ~8.8 GB archive**.

### 1. Full Diagnostics & ZIP Integrity Test (`--analyze`)
Checks disk space, running `wget`/`unzip`/`install.sh` processes, downloaded ZIP size, SHA-256 checksum, `unzip -tq` CRC32 test, staging folder, and `/var/www/html/sofia` status, then prints the exact next recovery step:

```bash
wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash -s -- --analyze
```

### 2. Resume Extraction & Installation Without Re-Downloading (`--resume`)
Reuses `/var/cache/sofia-crm-bootstrap/sofia-crm-latest.zip` (persistent across reboots on `/`, never lost to `/tmp` wipes!) — or jumps straight to `install.sh` if `/var/www/html/sofia` is already unpacked — with live extraction percentage & SSH keepalive:

```bash
wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh | sudo bash -s -- --resume
```

### 3. Instant 1-Line Manual Status Check (Uptime, Disk, Running Jobs, ZIP & Extracted Files)
Check everything in 1 second without running a full `unzip -tq` scan:

```bash
sudo bash -c 'uptime; df -h / /var/cache /tmp; echo "--- PROCESSES ---"; ps -ef | grep -E "wget|unzip|install\.sh" | grep -v grep || echo "None"; echo "--- ZIP & EXTRACTED ---"; ls -lh /var/cache/sofia-crm-bootstrap/ /tmp/sofia-crm-bootstrap/ 2>/dev/null || echo "No cached ZIP"; du -sh /var/cache/sofia-crm-bootstrap/extracted /var/www/html/sofia 2>/dev/null || true'
```

### 4. Test ZIP Corruption Only (`unzip -tq` + `sha256sum`)

```bash
sudo unzip -tq /var/cache/sofia-crm-bootstrap/sofia-crm-latest.zip && sudo sha256sum /var/cache/sofia-crm-bootstrap/sofia-crm-latest.zip
```

### 5. Post-Install Full Server & Telephony Health Audit
Run after `install.sh` completes to verify Apache, PHP-FPM, MySQL, Redis, Asterisk, Kamailio, systemd services, and permissions:

```bash
sudo bash /var/www/html/sofia/deploy/installer/install.sh --check
```

---

## What `install-sofia.sh` Automates

The bootstrapper is designed for completely fresh Ubuntu 24.04.x installations (even when Apache2, OpenSSH, and `unzip` are not installed yet):

1. **OS Update & Prerequisites (`[1/6]`)**  
   Runs `apt-get update` and installs `apache2`, `openssh-server`, `wget`, `curl`, `unzip`, `ca-certificates`, `gnupg`, and `lsb-release`, then enables `apache2` and `ssh`.
2. **API Key & Metadata Verification (`[2/6]`)**  
   Authenticates your Release API key against the distribution server via `HEAD` probe, verifies `HTTP 200`, and captures the exact file size (`Content-Length`) and expected `X-Release-SHA256` digest before downloading.
3. **Resumable Download with Live Percentage (`[3/6]`)**  
   Downloads `sofia-crm-latest.zip` via `wget --continue --show-progress`, displaying live progress percentage (`0% → 100%`), transfer speed, and ETA — with automatic resume if the connection drops.
4. **Multi-Layer Corruption & Integrity Verification (`[4/6]`)**  
   - Verifies exact byte length against `Content-Length`
   - Verifies ZIP magic header (`PK\x03\x04`) to reject HTML/JSON error pages
   - Verifies the **SHA-256 checksum** against `X-Release-SHA256`
   - Runs a full **`unzip -tq`** CRC32 integrity test across every file in the archive — automatically aborting if any file is corrupted
5. **Permissions & Clean Deployment to `/var/www/html/sofia` (`[5/6]`)**  
   Prepares `/var/www/html`, safely backs up any previous `/var/www/html/sofia`, extracts and moves the verified codebase into `/var/www/html/sofia`, sets `www-data:www-data` ownership, and applies executable permissions to all deployment scripts.
6. **Automatic Launch of Full SOFIA Installer (`[6/6]`)**  
   Automatically launches `sudo bash /var/www/html/sofia/deploy/installer/install.sh` attached to `/dev/tty` so the full interactive SOFIA CRM + Asterisk + Kamailio + Realtime Hub installer runs seamlessly.

---

## Command-Line Options

| Flag | Description |
| :--- | :--- |
| `--url "<URL>"` | Secured SOFIA Release API download URL (including `?token=<API_KEY>`) |
| `--token "<KEY>"` | Optional API key if not already included in `--url` |
| `--sha256 "<HASH>"` | Manually enforce a specific SHA-256 checksum (otherwise auto-read from `X-Release-SHA256`) |
| `--analyze`, `--check` | Diagnose disk space, active processes, downloaded ZIP integrity (`unzip -tq` + SHA-256), & `/var/www/html/sofia` status |
| `--resume` | Resume extraction & installation from the already-downloaded ZIP (no re-download) |
| `--local-zip "<PATH>"` | Verify, extract, and install from a specific local ZIP file |
| `--insecure`, `-k` | Allow self-signed TLS/HTTPS certificates on the distribution server |
| `--skip-installer` | Download, verify, and deploy to `/var/www/html/sofia` without launching `install.sh` |
| `--installer-args "..."` | Forward flags directly to `install.sh` (e.g. `--installer-args "--with-all"`) |
| `-h`, `--help` | Display usage instructions |

### Example: Unattended Full Stack Install

```bash
wget -qO- https://raw.githubusercontent.com/Jeven2000/CRM-INSTALLATION/main/install-sofia.sh \
  | sudo bash -s -- \
    --url "https://YOUR_PUBLIC_DOMAIN/sofia/api/release/download?token=YOUR_API_KEY" \
    --installer-args "--with-telephony"
```

---

## Security Architecture

- **No Public Archive Exposure:** Release ZIPs are stored in a protected directory blocked from direct HTTP access (`403 Forbidden`).
- **Level-9 Token Control:** Only SuperAdmin (Level 9) users can build packages, generate/rotate/revoke 256-bit API keys, set download limits or expiration dates, and audit download logs.
- **Sanitized Packaging:** Live `.env` credentials, TLS private keys, customer uploads, backups, logs, and runtime storage are excluded automatically during ZIP creation.
- **Brute-Force Protection:** Repeated invalid API key requests are automatically rate-limited (`HTTP 429`).

---

## Troubleshooting

| Symptom | Cause & Fix |
| :--- | :--- |
| `HTTP 401` / `HTTP 403` | API key is invalid, disabled, expired, or hit its max download limit. Generate or enable a key in **SuperAdmin → CRM Release & Installer**. |
| `HTTP 404` | The release archive has not been built yet on the source server. Click **Build / Rebuild ZIP** in **CRM Release & Installer**. |
| `HTTP 429` | Too many invalid key attempts from this IP. Wait 15 minutes and retry with a valid API key. |
| `SHA-256 MISMATCH` or `unzip -t failed` | Transfer was interrupted or corrupted. Re-run the installer command to fetch a clean copy. |
| Self-signed SSL certificate | Add `--insecure` to the command flags (the script also retries automatically if the initial TLS probe fails). |

---

## Contact & Licensing

- **Website:** [https://projectmata.com](https://projectmata.com)
- **Installer Bootstrapper License:** [Apache License 2.0](./LICENSE)
- **SOFIA CRM & Telephony Software:** Proprietary — exclusive to authorized ProjectMata deployments.
