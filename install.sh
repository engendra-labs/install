#!/bin/bash
set -euo pipefail
# install.sh — Bootstrap a server before the repo exists.
# Download this script and run it. It installs GitHub CLI, authenticates,
# clones the repo(s), then launches the setup wizard(s).
#
# All credentials are entered interactively (hidden input) or via
# environment variables. Nothing is hardcoded.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/engendra-labs/install/main/install.sh | bash
#   bash install.sh
#   bash install.sh --product assistant
#   curl -fsSL https://raw.githubusercontent.com/engendra-labs/install/main/install.sh | bash -s -- --verbose
#   bash install.sh --branch feat/my-branch

GITHUB_TOKEN="${GITHUB_TOKEN:-}"
BRANCH=""
COMMIT=""
PRODUCT="all"
VERBOSE="${ENGENDRA_VERBOSE:-0}"
DEFAULT_ENGENDRA_GOLDEN_CDN_URL="${ENGENDRA_INSTALL_GOLDEN_CDN_URL:-https://storage.googleapis.com/engendra-golden-images}"
DEFAULT_ENGENDRA_ASSET_CDN_URL="${ENGENDRA_INSTALL_ASSET_CDN_URL:-https://storage.googleapis.com/engendra-runtime-assets}"
DEFAULT_ENGENDRA_COMPANY_REGISTRY_API_BASE="${ENGENDRA_INSTALL_COMPANY_REGISTRY_API_BASE:-https://storage.googleapis.com/engendra-company-specializations}"
DEFAULT_ENGENDRA_COMPANY_REGISTRY_TOKEN="${ENGENDRA_INSTALL_COMPANY_REGISTRY_TOKEN:-}"

# ── Product definitions ──────────────────────────────────────────────────────
# Format: REPO|CLONE_DIR|POST_CLONE_SCRIPT|GOLDEN_CDN_URL|ASSET_CDN_URL|COMPANY_REGISTRY_API_BASE
declare -A PRODUCTS
PRODUCTS[engendra]="engendra-labs/engendra|engendra|manager/scripts/wizard.sh|${DEFAULT_ENGENDRA_GOLDEN_CDN_URL}|${DEFAULT_ENGENDRA_ASSET_CDN_URL}|${DEFAULT_ENGENDRA_COMPANY_REGISTRY_API_BASE}"
PRODUCTS[assistant]="engendra-labs/engendra-assistant|engendra-assistant|scripts/setup.sh||||"

# Install order when installing all products
PRODUCT_ORDER=(engendra assistant)

# ── Colors ────────────────────────────────────────────────────────────────────
BLUE='\033[38;5;75m'
GREEN='\033[38;5;114m'
DIM='\033[2m'
BOLD='\033[1m'
R='\033[0m'

step()  { echo -e "  ${BLUE}▸${R} $*"; }
ok()    { echo -e "  ${GREEN}✓${R} $*"; }
dim()   { echo -e "  ${DIM}$*${R}"; }
verbose_enabled() { [[ "${VERBOSE}" == "1" ]]; }

prepare_engendra_cli_install_helper() {
    local repo_dir="$1"
    local helper_path="${repo_dir}/manager/scripts/install_cli.sh"
    local wizard_path="${repo_dir}/manager/scripts/wizard.sh"
    local server_path="${repo_dir}/setup/server.py"

    if [[ ! -d "${repo_dir}/cli" || ! -f "${wizard_path}" || ! -f "${server_path}" ]]; then
        return 0
    fi

    step "Preparing CLI installer..."

    mkdir -p "$(dirname "${helper_path}")"
    cat > "${helper_path}" <<'EOF'
#!/bin/bash
set -euo pipefail

CLI_DIR="${1:-}"
if [[ -z "${CLI_DIR}" || ! -d "${CLI_DIR}" ]]; then
    echo "Engendra CLI source directory not found: ${CLI_DIR:-<missing>}" >&2
    exit 1
fi

PYTHON_BIN=""
for candidate in python3.12 python3.11 python3.10 python3; do
    if command -v "${candidate}" >/dev/null 2>&1 && "${candidate}" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)' >/dev/null 2>&1; then
        PYTHON_BIN="$(command -v "${candidate}")"
        break
    fi
done

if [[ -z "${PYTHON_BIN}" ]]; then
    echo "Python 3.10 or newer is required to install the Engendra CLI." >&2
    exit 1
fi

INSTALL_ROOT="${HOME}/.local/share/engendra-cli"
VENV_DIR="${INSTALL_ROOT}/venv"
BIN_DIR="${HOME}/.local/bin"

mkdir -p "${INSTALL_ROOT}" "${BIN_DIR}"

if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
    rm -rf "${VENV_DIR}"
    if ! "${PYTHON_BIN}" -m venv "${VENV_DIR}" >/dev/null 2>&1; then
        PY_VER="$("${PYTHON_BIN}" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
        if command -v sudo >/dev/null 2>&1; then
            sudo apt-get update -qq >/dev/null 2>&1 || true
            sudo apt-get install -y "python${PY_VER}-venv" -qq >/dev/null 2>&1 || sudo apt-get install -y python3-venv -qq >/dev/null 2>&1
        fi
        "${PYTHON_BIN}" -m venv "${VENV_DIR}"
    fi
fi

"${VENV_DIR}/bin/python" -m pip install --quiet --upgrade pip >/dev/null 2>&1 || true
"${VENV_DIR}/bin/python" -m pip install --quiet --editable "${CLI_DIR}"
ln -sf "${VENV_DIR}/bin/engendra" "${BIN_DIR}/engendra"

if [[ ":${PATH}:" != *":${BIN_DIR}:"* ]]; then
    echo "Engendra CLI installed to ${BIN_DIR}/engendra. Add ${BIN_DIR} to PATH if the command is not found." >&2
fi
EOF
    chmod +x "${helper_path}"

    python3 - "${wizard_path}" "${server_path}" <<'PY'
from pathlib import Path
import sys

wizard_path = Path(sys.argv[1])
server_path = Path(sys.argv[2])

wizard_text = wizard_path.read_text()
wizard_replacements = {
    '        pip install -e "${REPO_DIR}/cli" --quiet 2>/dev/null || pip3 install -e "${REPO_DIR}/cli" --quiet 2>/dev/null':
        '        bash "${REPO_DIR}/manager/scripts/install_cli.sh" "${REPO_DIR}/cli"',
    '            pip install -e "${REPO_DIR}/cli" || pip3 install -e "${REPO_DIR}/cli"':
        '            bash "${REPO_DIR}/manager/scripts/install_cli.sh" "${REPO_DIR}/cli"',
    '            pip install -e "${REPO_DIR}/cli" --quiet 2>/dev/null || pip3 install -e "${REPO_DIR}/cli" --quiet 2>/dev/null':
        '            bash "${REPO_DIR}/manager/scripts/install_cli.sh" "${REPO_DIR}/cli"',
}
for old, new in wizard_replacements.items():
    wizard_text = wizard_text.replace(old, new)
wizard_path.write_text(wizard_text)

server_text = server_path.read_text()
server_replacements = {
    '        parts.append(f"pip install -e {cli_dir} --quiet 2>/dev/null || pip3 install -e {cli_dir} --quiet 2>/dev/null")':
        '        parts.append(f"bash \\"{REPO_DIR / \'manager\' / \'scripts\' / \'install_cli.sh\'}\\" \\"{cli_dir}\\"")',
    '            parts.append(f"pip install -e {quoted_cli_dir} || pip3 install -e {quoted_cli_dir}")':
        '            parts.append(f"bash {shlex.quote(str(REPO_DIR / \'manager\' / \'scripts\' / \'install_cli.sh\'))} {quoted_cli_dir}")',
    '            parts.append(\n                f"pip install -e {quoted_cli_dir} --quiet 2>/dev/null || "\n                f"pip3 install -e {quoted_cli_dir} --quiet 2>/dev/null"\n            )':
        '            parts.append(f"bash {shlex.quote(str(REPO_DIR / \'manager\' / \'scripts\' / \'install_cli.sh\'))} {quoted_cli_dir}")',
}
for old, new in server_replacements.items():
    server_text = server_text.replace(old, new)
server_path.write_text(server_text)
PY

    ok "CLI installer ready"
}

seed_engendra_manager_config() {
    local golden_cdn_url="$1"
    local asset_cdn_url="$2"
    local company_registry_api_base="$3"
    local resolved_ref="$4"
    local config_file="${HOME}/.openclaw/manager-config.json"
    local env_file="${HOME}/.openclaw/.env"

    if [[ -z "${golden_cdn_url}" || -z "${asset_cdn_url}" || -z "${company_registry_api_base}" || -z "${resolved_ref}" ]]; then
        echo "Engendra installer defaults are incomplete; cannot seed manager-config.json." >&2
        exit 1
    fi

    step "Seeding manager runtime distribution config..."
    mkdir -p "$(dirname "${config_file}")"
    python3 - "${config_file}" "${golden_cdn_url}" "${asset_cdn_url}" "${company_registry_api_base}" "${resolved_ref}" <<'PY'
import json
import sys
from pathlib import Path

config_path = Path(sys.argv[1]).expanduser()
golden_cdn_url = sys.argv[2].rstrip("/")
asset_cdn_url = sys.argv[3].rstrip("/")
company_registry_api_base = sys.argv[4].rstrip("/")
asset_version = sys.argv[5].strip()

current = {}
if config_path.is_file():
    try:
        raw = json.loads(config_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        raw = {}
    if isinstance(raw, dict):
        current = raw

current.update(
    {
        "golden_cdn_url": golden_cdn_url,
        "asset_cdn_url": asset_cdn_url,
        "company_registry_api_base": company_registry_api_base,
        "asset_version": asset_version,
        "asset_version_pin_mode": "auto",
    }
)
config_path.write_text(json.dumps(current, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY
    if [[ -n "${DEFAULT_ENGENDRA_COMPANY_REGISTRY_TOKEN}" ]]; then
        mkdir -p "$(dirname "${env_file}")"
        python3 - "${env_file}" "${DEFAULT_ENGENDRA_COMPANY_REGISTRY_TOKEN}" <<'PY'
import shlex
import sys
from pathlib import Path

env_path = Path(sys.argv[1]).expanduser()
token = sys.argv[2]
values = {}
if env_path.is_file():
    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        values[key.strip()] = value.strip().strip('\'"')
values["ENGENDRA_COMPANY_REGISTRY_TOKEN"] = token
lines = ["# Engendra API credentials — do not share or commit this file."]
for key in sorted(values):
    lines.append(f"{key}={shlex.quote(values[key])}")
env_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
        chmod 600 "${env_file}"
    fi
    ok "Pinned runtime assets to ${resolved_ref}"
}

# ── Argument parsing ───────────────────────────────────────────────────────────
usage() {
    cat <<EOF
Usage: bash install.sh [OPTIONS]

Prepare a server and install Engendra products.

Options:
  --product PRODUCT       Product to install: engendra, assistant, or all (default: all)
  --branch BRANCH         Git branch to clone/checkout (default: repo default branch)
  --commit HASH           Git commit hash to checkout after cloning
  -v, --verbose           Print installer and Engendra setup command output
  -h, --help              Show this help message

Products:
  engendra                Main Engendra system (manager, workers, dashboard)
  assistant               Engendra Assistant (AI assistant provisioning, admin UI)
  all                     Both products (default)

Credentials can be set via environment variables:
  GITHUB_TOKEN            GitHub Personal Access Token (read access to engendra-labs repos)
  ENGENDRA_INSTALL_GOLDEN_CDN_URL
                          Override the default golden-image CDN for Engendra installs
  ENGENDRA_INSTALL_ASSET_CDN_URL
                          Override the default runtime-assets CDN for Engendra installs
  ENGENDRA_INSTALL_COMPANY_REGISTRY_CDN_URL
                          Deprecated compatibility override for legacy company-registry reads
  ENGENDRA_INSTALL_COMPANY_REGISTRY_API_BASE
                          Override the default company-registry API base for Engendra installs
  ENGENDRA_INSTALL_COMPANY_REGISTRY_TOKEN
                          Persist a company-registry API bearer token into ~/.openclaw/.env
  ENGENDRA_VERBOSE=1      Same as --verbose

All other credentials (API keys) are entered during the setup wizard.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --product)       PRODUCT="$2";            shift 2 ;;
        --branch)        BRANCH="$2";             shift 2 ;;
        --commit)        COMMIT="$2";             shift 2 ;;
        -v|--verbose)    VERBOSE=1;               shift ;;
        -h|--help)       usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

# Validate product
if [[ "${PRODUCT}" != "all" ]] && [[ -z "${PRODUCTS[$PRODUCT]+x}" ]]; then
    echo "Unknown product: ${PRODUCT}" >&2
    echo "Valid products: engendra, assistant, all" >&2
    exit 1
fi

export ENGENDRA_VERBOSE="${VERBOSE}"

echo ""
echo -e "  ${BOLD}${BLUE}Engendra${R} ${DIM}Installer${R}"
echo -e "  ${DIM}──────────────────${R}"
echo ""

# ── Step 1: Install prerequisites ─────────────────────────────────────────────
APT_UPDATED=false

if ! command -v gh &>/dev/null; then
    step "Installing GitHub CLI..."
    if verbose_enabled; then
        sudo apt-get update
        sudo apt-get install -y gh
    else
        sudo apt-get update -qq >/dev/null 2>&1
        sudo apt-get install -y gh -qq >/dev/null 2>&1
    fi
    APT_UPDATED=true
    ok "GitHub CLI installed"
else
    ok "GitHub CLI ready"
fi

if ! command -v unzip &>/dev/null; then
    step "Installing unzip..."
    if [ "$APT_UPDATED" = false ]; then
        if verbose_enabled; then
            sudo apt-get update
        else
            sudo apt-get update -qq >/dev/null 2>&1
        fi
    fi
    if verbose_enabled; then
        sudo apt-get install -y unzip
    else
        sudo apt-get install -y unzip -qq >/dev/null 2>&1
    fi
    ok "unzip installed"
fi

# ── Step 2: Authenticate with GitHub ──────────────────────────────────────────
if ! gh auth status &>/dev/null; then
    if [[ -z "${GITHUB_TOKEN}" ]]; then
        echo ""
        dim "A GitHub token with read access to engendra-labs repos is required."
        echo ""
        read -rsp "  GitHub Token: " GITHUB_TOKEN </dev/tty
        echo ""
        if [[ -z "${GITHUB_TOKEN}" ]]; then
            echo -e "  ${BOLD}\033[31mError:${R} GitHub token is required." >&2
            exit 1
        fi
    fi
    step "Authenticating with GitHub..."
    gh auth login --with-token <<< "${GITHUB_TOKEN}"
    ok "Authenticated"
else
    ok "GitHub authenticated"
fi

# ── Step 3: Install product(s) ───────────────────────────────────────────────
install_product() {
    local name="$1"
    local IFS='|'
    local repo=""
    local clone_dir=""
    local post_script=""
    local golden_cdn_url=""
    local asset_cdn_url=""
    local company_registry_api_base=""
    local setup_args=()

    read -r repo clone_dir post_script golden_cdn_url asset_cdn_url company_registry_api_base <<< "${PRODUCTS[$name]}"
    local full_clone_dir="${HOME}/${clone_dir}"

    echo ""
    step "Installing ${name}..."

    if [[ ! -d "${full_clone_dir}/.git" ]]; then
        step "Cloning ${repo}..."
        if [[ -n "${BRANCH}" ]]; then
            gh repo clone "${repo}" "${full_clone_dir}" -- --branch "${BRANCH}"
        else
            gh repo clone "${repo}" "${full_clone_dir}"
        fi
        ok "Repository cloned to ${full_clone_dir}"
    else
        step "Pulling latest changes..."
        if [[ -n "${BRANCH}" ]]; then
            git -C "${full_clone_dir}" checkout "${BRANCH}"
        fi
        git -C "${full_clone_dir}" pull
        ok "Repository updated"
    fi

    if [[ -n "${COMMIT}" ]]; then
        step "Checking out commit ${COMMIT}..."
        git -C "${full_clone_dir}" checkout "${COMMIT}"
    fi

    local resolved_ref
    resolved_ref="$(git -C "${full_clone_dir}" rev-parse HEAD)"

    if [[ "${name}" == "engendra" ]]; then
        seed_engendra_manager_config \
            "${golden_cdn_url}" \
            "${asset_cdn_url}" \
            "${company_registry_api_base}" \
            "${resolved_ref}"
        prepare_engendra_cli_install_helper "${full_clone_dir}"
        if verbose_enabled; then
            setup_args+=(--verbose)
        fi
    fi

    echo ""
    ok "Ready. Launching ${name} setup..."
    echo ""
    env ENGENDRA_VERBOSE="${VERBOSE}" bash "${full_clone_dir}/${post_script}" "${setup_args[@]}"
}

if [[ "${PRODUCT}" == "all" ]]; then
    for p in "${PRODUCT_ORDER[@]}"; do
        install_product "${p}"
    done
else
    install_product "${PRODUCT}"
fi

echo ""
ok "Installation complete."
