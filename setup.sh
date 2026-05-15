#!/bin/bash
#
# setup.sh - Bootstrap K3s + K3s Manager on a fresh server
# Version: 1.0.0
#
# Usage:
#   sudo ./setup.sh
#
# Environment variables:
#   K3S_DISABLES      - Components to disable (default: "traefik")
#   K3S_EXTRA_ARGS    - Extra args for K3s server (default: "--write-kubeconfig-mode 644")
#   K3S_VERSION       - Specific K3s version (default: latest stable)
#   K3S_CHANNEL       - K3s release channel (default: stable)
#   K3S_NODE_NAME     - Custom node name
#   K3S_URL           - Server URL (for agents)
#   K3S_TOKEN         - Server token (for agents)

set -euo pipefail

# ============================================================
# Configuration
# ============================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANAGER_SCRIPT="${SCRIPT_DIR}/manager.sh"
GENERATE_SCRIPT="${SCRIPT_DIR}/generate_template.sh"
MODULES_DIR="${SCRIPT_DIR}/manager-modules"
APPS_DIR="${SCRIPT_DIR}/apps"
DATA_DIR="${SCRIPT_DIR}/.k3s-manager"
LOG_DIR="${DATA_DIR}/logs"
BACKUP_DIR="${DATA_DIR}/backups"
SNAPSHOT_DIR="${DATA_DIR}/snapshots"
SRV_DATA_DIR="/srv/myk3s"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# ============================================================
# Functions
# ============================================================
info()  { echo -e "${BLUE}[INFO]${NC} $1"; }
ok()    { echo -e "${GREEN}[OK]${NC} $1"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()   { echo -e "${RED}[ERROR]${NC} $1"; }

print_banner() {
    echo ""
    echo -e "${GREEN}╔══════════════════════════════════════════════╗${NC}"
    echo -e "${GREEN}║         K3s Manager - Server Setup          ║${NC}"
    echo -e "${GREEN}╚══════════════════════════════════════════════╝${NC}"
    echo ""
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        err "Script ini harus dijalankan sebagai root (sudo ./setup.sh)"
        exit 1
    fi
    ok "Root privileges confirmed"
}

detect_os() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        OS_NAME="$ID"
        OS_VERSION="$VERSION_ID"
    else
        OS_NAME="unknown"
        OS_VERSION="unknown"
    fi
    info "Detected OS: ${OS_NAME} ${OS_VERSION}"
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)  ARCH="amd64" ;;
        aarch64|arm64) ARCH="arm64"  ;;
        *)             ARCH="unknown" ;;
    esac
    info "Architecture: ${ARCH}"
    ok "System: $(uname -a | cut -d' ' -f1-3)"
}

install_deps() {
    local pkgs=""
    
    if ! command -v curl &>/dev/null; then
        pkgs+=" curl"
    fi
    
    if [[ -n "$pkgs" ]]; then
        info "Installing missing dependencies:${pkgs}"
        case "$OS_NAME" in
            ubuntu|debian)
                apt-get update -qq && apt-get install -y -qq $pkgs
                ;;
            centos|rhel|fedora|rocky|almalinux)
                yum install -y -q $pkgs
                ;;
            alpine)
                apk add --no-cache $pkgs
                ;;
            opensuse*|sles)
                zypper install -y $pkgs
                ;;
            *)
                warn "OS '${OS_NAME}' tidak dikenal. Install curl manual: ${pkgs}"
                ;;
        esac
        ok "Dependencies installed"
    else
        info "All dependencies already present"
    fi
}

install_k3s() {
    if command -v k3s &>/dev/null; then
        warn "K3s sudah terinstall:"
        warn "  $(k3s --version 2>/dev/null | head -1)"
        warn "Lewati instalasi K3s."
        return 0
    fi

    info "Menginstall K3s..."
    info "  Disable: ${K3S_DISABLES:-traefik}"
    [[ -n "${K3S_EXTRA_ARGS:-}" ]] && info "  Extra: ${K3S_EXTRA_ARGS}"
    [[ -n "${K3S_VERSION:-}" ]] && info "  Version: ${K3S_VERSION}"
    echo ""

    # Build INSTALL_K3S_EXEC arguments
    local install_args=""
    for component in ${K3S_DISABLES:-traefik}; do
        install_args+=" --disable ${component}"
    done
    install_args+=" ${K3S_EXTRA_ARGS:---write-kubeconfig-mode 644}"

    # Set env vars for K3s installer
    export INSTALL_K3S_EXEC="${install_args}"
    [[ -n "${K3S_VERSION:-}" ]] && export INSTALL_K3S_VERSION="${K3S_VERSION}"
    [[ -n "${K3S_CHANNEL:-}" ]] && export INSTALL_K3S_CHANNEL="${K3S_CHANNEL}"
    [[ -n "${K3S_NODE_NAME:-}" ]] && export K3S_NODE_NAME="${K3S_NODE_NAME}"

    # Install K3s
    if ! curl -sfL https://get.k3s.io | sh -; then
        err "Gagal menginstall K3s. Cek log di atas."
        exit 1
    fi

    if command -v k3s &>/dev/null; then
        ok "K3s installed: $(k3s --version 2>/dev/null | head -1)"
    else
        err "K3s tidak terdeteksi setelah instalasi."
        exit 1
    fi
}

wait_for_cluster() {
    info "Menunggu cluster siap (maks 3 menit)..."
    
    # Wait for kubectl to work
    local max_retries=36
    local retry=0
    while ! kubectl cluster-info &>/dev/null; do
        if [[ $retry -ge $max_retries ]]; then
            err "Cluster tidak siap dalam 3 menit."
            err "Cek: journalctl -u k3s --no-pager | tail -30"
            exit 1
        fi
        sleep 5
        retry=$((retry + 1))
    done

    # Wait for node to be Ready
    retry=0
    while ! kubectl get nodes --no-headers 2>/dev/null | grep -q Ready; do
        if [[ $retry -ge 12 ]]; then
            warn "Node belum Ready dalam 1 menit. Lanjutkan..."
            break
        fi
        sleep 5
        retry=$((retry + 1))
    done

    ok "Cluster siap!"
    echo ""
    kubectl get nodes -o wide
    echo ""
}

setup_kubeconfig() {
    info "Menyiapkan kubeconfig..."

    local target_user="${SUDO_USER:-root}"
    local target_home
    target_home="$(eval echo ~"$target_user")"

    local kube_dir="${target_home}/.kube"
    local kubeconfig="${kube_dir}/config"

    mkdir -p "$kube_dir"

    if [[ -f /etc/rancher/k3s/k3s.yaml ]]; then
        cp /etc/rancher/k3s/k3s.yaml "$kubeconfig"
        chown "$target_user:$target_user" "$kubeconfig"
        chmod 600 "$kubeconfig"
        ok "kubeconfig -> ${kubeconfig}"
    else
        warn "File kubeconfig tidak ditemukan di /etc/rancher/k3s/k3s.yaml"
        return
    fi

    # Detect shell and add KUBECONFIG
    local shell_config=""
    if [[ "$target_user" = "root" ]]; then
        shell_config="${target_home}/.bashrc"
    else
        case "${SHELL##*/}" in
            zsh)  shell_config="${target_home}/.zshrc" ;;
            bash) shell_config="${target_home}/.bashrc" ;;
            *)    shell_config="${target_home}/.profile" ;;
        esac
    fi

    if [[ -f "$shell_config" ]] && grep -qx "export KUBECONFIG=.*" "$shell_config" 2>/dev/null; then
        warn "KUBECONFIG sudah ada di ${shell_config}"
    else
        local shell_content=""
        shell_content+="\n# K3s\n"
        shell_content+="export KUBECONFIG=\"${kubeconfig}\"\n"
        printf "%b" "$shell_content" >> "$shell_config"
        ok "KUBECONFIG ditambahkan ke ${shell_config}"
    fi

    export KUBECONFIG="$kubeconfig"
}

create_dirs() {
    info "Membuat direktori manager..."

    mkdir -p "$LOG_DIR"
    mkdir -p "$BACKUP_DIR"
    mkdir -p "$SNAPSHOT_DIR"
    mkdir -p "$SRV_DATA_DIR"

    chmod 755 "$SRV_DATA_DIR"

    ok "  ${DATA_DIR}"
    ok "  ${LOG_DIR}"
    ok "  ${BACKUP_DIR}"
    ok "  ${SNAPSHOT_DIR}"
    ok "  ${SRV_DATA_DIR}"
}

setup_manager() {
    info "Menyiapkan manager script..."

    if [[ -f "$MANAGER_SCRIPT" ]]; then
        chmod +x "$MANAGER_SCRIPT"
        ok "  ${MANAGER_SCRIPT}"

        # Symlink to /usr/local/bin
        if [[ ! -f /usr/local/bin/k3s-manager ]]; then
            ln -sf "$MANAGER_SCRIPT" /usr/local/bin/k3s-manager
            ok "  Symlink: /usr/local/bin/k3s-manager -> ${MANAGER_SCRIPT}"
        fi
    fi

    if [[ -f "$GENERATE_SCRIPT" ]]; then
        chmod +x "$GENERATE_SCRIPT"
        ok "  ${GENERATE_SCRIPT}"
    fi

    if [[ -d "$MODULES_DIR" ]]; then
        chmod +x "$MODULES_DIR"/*.sh 2>/dev/null || true
        ok "  Modules: ${MODULES_DIR}"
    fi

    if [[ -d "$APPS_DIR" ]]; then
        ok "  Apps: ${APPS_DIR}"
    fi
}

show_alias_hint() {
    local target_user="${SUDO_USER:-root}"
    local target_home
    target_home="$(eval echo ~"$target_user")"
    local shell_config=""

    case "${SHELL##*/}" in
        zsh)  shell_config="${target_home}/.zshrc" ;;
        bash) shell_config="${target_home}/.bashrc" ;;
        *)    shell_config="${target_home}/.profile" ;;
    esac

    if ! grep -q "k3s-manager" "$shell_config" 2>/dev/null; then
        echo ""
        warn "Optional alias (bisa jalanin dari mana aja):"
        echo "  echo 'alias m=\"k3s-manager\"' >> ${shell_config}"
        echo "  source ${shell_config}"
        echo "  m help"
    fi
}

print_summary() {
    local target_user="${SUDO_USER:-root}"
    echo ""
    echo -e "${GREEN}╔══════════════════════════════════════════════╗${NC}"
    echo -e "${GREEN}║          Setup Complete!                     ║${NC}"
    echo -e "${GREEN}╚══════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "${CYAN}OS:${NC}         ${OS_NAME} ${OS_VERSION}"
    echo -e "${CYAN}Arch:${NC}        ${ARCH}"
    echo -e "${CYAN}K3s:${NC}         $(k3s --version 2>/dev/null | head -1 || echo 'unknown')"
    echo -e "${CYAN}Nodes:${NC}       $(kubectl get nodes --no-headers 2>/dev/null | wc -l || echo '0')"
    echo -e "${CYAN}Disable:${NC}     ${K3S_DISABLES:-traefik}"
    echo ""
    echo -e "${CYAN}Manager:${NC}"
    echo "  k3s-manager help              # Lihat semua command"
    echo "  k3s-manager list              # List apps"
    echo "  k3s-manager status            # Cek cluster"
    echo ""
    echo -e "${CYAN}Data:${NC}"
    echo "  ${SRV_DATA_DIR}/              # Persistent data"
    echo "  ${DATA_DIR}/                  # Manager runtime"
    echo ""
    echo -e "${YELLOW}Next steps:${NC}"
    echo "  1. Source shell config: source ${target_home}/.bashrc"
    echo "  2. Deploy app:          k3s-manager deploy traefik"
    echo "  3. Cek status:          k3s-manager status"
    echo ""
}

# ============================================================
# Main
# ============================================================
main() {
    print_banner
    require_root
    detect_os
    detect_arch
    echo ""

    info "Phase 1/5: System dependencies"
    install_deps
    echo ""

    info "Phase 2/5: Install K3s"
    install_k3s
    echo ""

    info "Phase 3/5: Wait for cluster"
    wait_for_cluster
    echo ""

    info "Phase 4/5: Kubeconfig & directories"
    setup_kubeconfig
    create_dirs
    echo ""

    info "Phase 5/5: Manager setup"
    setup_manager
    echo ""

    print_summary
    show_alias_hint
}

main "$@"
