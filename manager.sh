#!/bin/bash

# K3s Manager - Main Script
# Version: 1.1.0

set -e

# Configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_DIR="${SCRIPT_DIR}/manager-modules"
SERVICES_DIR="${SCRIPT_DIR}/apps"
DATA_DIR="${SCRIPT_DIR}/.k3s-manager"
LOG_DIR="${DATA_DIR}/logs"
BACKUP_DIR="${DATA_DIR}/backups"
SNAPSHOT_DIR="${DATA_DIR}/snapshots"
CONFIG_FILE="${DATA_DIR}/config"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Global variables
declare -A COMMANDS
declare -A COMMAND_DESCRIPTIONS
declare -A COMMAND_MODULES
declare -A MODULE_DESCRIPTIONS

# Load all modules
load_modules() {
    if [ ! -d "${MODULES_DIR}" ]; then
        echo -e "${RED}Error: Modules directory not found: ${MODULES_DIR}${NC}"
        exit 1
    fi

    # Clear command registry
    COMMANDS=()
    COMMAND_DESCRIPTIONS=()
    COMMAND_MODULES=()
    MODULE_DESCRIPTIONS=()

    # Source core module first
    if [ -f "${MODULES_DIR}/core.sh" ]; then
        source "${MODULES_DIR}/core.sh"
        register_module "core" "Core functions and utilities"
    else
        echo -e "${RED}Error: Core module not found${NC}"
        exit 1
    fi

    # Source other modules
    for module in "${MODULES_DIR}"/*.sh; do
        if [ -f "${module}" ] && [ "${module}" != "${MODULES_DIR}/core.sh" ]; then
            module_name=$(basename "${module}" .sh)
            source "${module}"
            log_debug "Loaded module: ${module_name}"
        fi
    done
}

# Register a command
register_command() {
    local cmd_name=$1
    local description=$2
    local module=$3
    
    COMMANDS["${cmd_name}"]=1
    COMMAND_DESCRIPTIONS["${cmd_name}"]="${description}"
    COMMAND_MODULES["${cmd_name}"]="${module}"
}

# Register a module
register_module() {
    local module_name=$1
    local description=$2
    
    MODULE_DESCRIPTIONS["${module_name}"]="${description}"
}

# Initialize directories
init_directories() {
    mkdir -p "${DATA_DIR}"
    mkdir -p "${LOG_DIR}"
    mkdir -p "${BACKUP_DIR}"
    mkdir -p "${SNAPSHOT_DIR}"
    mkdir -p "${SERVICES_DIR}"
}

# Show dynamic help
show_help() {
    echo -e "${GREEN}╔══════════════════════════════════════════════════════╗${NC}"
    echo -e "${GREEN}║              K3s Manager - Dynamic Help              ║${NC}"
    echo -e "${GREEN}╚══════════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "${CYAN}Usage:${NC} ./manager.sh <command> [apps1] [apps2] ..."
    echo ""
    
    # Group commands by module
    echo -e "${CYAN}Available Commands (Grouped by Module):${NC}"
    echo ""
    
    # First, show core module commands
    if [ -n "${MODULE_DESCRIPTIONS[core]}" ]; then
        echo -e "${YELLOW}› ${MODULE_DESCRIPTIONS[core]}${NC}"
        for cmd in $(echo "${!COMMAND_MODULES[@]}" | tr ' ' '\n' | sort); do
            if [ "${COMMAND_MODULES[$cmd]}" = "core" ]; then
                printf "  ${GREEN}%-20s${NC} %s\n" "${cmd}" "${COMMAND_DESCRIPTIONS[$cmd]}"
            fi
        done
        echo ""
    fi
    
    # Then show other modules
    for module in $(echo "${!MODULE_DESCRIPTIONS[@]}" | tr ' ' '\n' | sort); do
        if [ "${module}" != "core" ]; then
            echo -e "${YELLOW}› ${MODULE_DESCRIPTIONS[$module]}${NC}"
            for cmd in $(echo "${!COMMAND_MODULES[@]}" | tr ' ' '\n' | sort); do
                if [ "${COMMAND_MODULES[$cmd]}" = "${module}" ]; then
                    printf "  ${GREEN}%-20s${NC} %s\n" "${cmd}" "${COMMAND_DESCRIPTIONS[$cmd]}"
                fi
            done
            echo ""
        fi
    done
    
    # Show examples
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh help                      Show this help"
    echo "  ./manager.sh list                      List all available apps"
    echo "  ./manager.sh deploy traefik           Deploy traefik apps"
    echo "  ./manager.sh deploy all               Deploy all apps"
    echo "  ./manager.sh delete traefik           Delete traefik apps"
    echo "  ./manager.sh status                   Show cluster status"
    echo "  ./manager.sh restart traefik          Restart traefik apps"
    echo "  ./manager.sh scale traefik 3          Scale traefik to 3 replicas"
    echo "  ./manager.sh logs traefik             View traefik logs"
    echo "  ./manager.sh backup                   Create backup"
    echo "  ./manager.sh snapshot                 Create snapshot"
    echo ""
    
    # Show available apps
    if [ -d "${SERVICES_DIR}" ] && [ -n "$(ls -A ${SERVICES_DIR} 2>/dev/null)" ]; then
        echo -e "${CYAN}Available Services:${NC}"
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                service_name=$(basename "${service_dir}")
                yaml_count=$(find "${service_dir}" -name "*.yaml" -type f | wc -l)
                skip_count=$(find "${service_dir}" -name "*.skip.yaml" -type f | wc -l)
                active_count=$((yaml_count - skip_count))
                echo "  ${service_name} (${active_count} manifest$( [ ${active_count} -ne 1 ] && echo s))"
            fi
        done
        echo ""
    fi
    
    echo -e "${CYAN}Additional Options:${NC}"
    echo "  Use --debug flag for verbose output"
    echo "  Use --dry-run flag to simulate commands"
    echo ""
    
    # Show quick reference
    echo -e "${CYAN}Quick Reference:${NC}"
    echo "  Manager Version: 1.1.0"
    echo "  Modules Loaded: ${#MODULE_DESCRIPTIONS[@]}"
    echo "  Commands Available: ${#COMMANDS[@]}"
    echo "  Services Directory: ${SERVICES_DIR}"
}

# Show command-specific help
show_command_help() {
    local cmd=$1
    
    if [ -z "${COMMANDS[$cmd]}" ]; then
        echo -e "${RED}Error: Unknown command '${cmd}'${NC}"
        echo "Use './manager.sh help' to see all commands"
        return 1
    fi
    
    echo -e "${GREEN}Command: ${cmd}${NC}"
    echo -e "${CYAN}Description:${NC} ${COMMAND_DESCRIPTIONS[$cmd]}"
    echo -e "${CYAN}Module:${NC} ${COMMAND_MODULES[$cmd]}"
    echo ""
    
    # Get command help from module if available
    local help_func="help_${cmd}"
    if command -v "${help_func}" &> /dev/null; then
        "${help_func}"
    else
        echo -e "${YELLOW}No detailed help available for this command.${NC}"
        echo ""
        echo -e "${CYAN}Basic Usage:${NC}"
        echo "  ./manager.sh ${cmd} [arguments]"
    fi
    
    # Show related commands from same module
    echo ""
    echo -e "${CYAN}Related Commands:${NC}"
    local module="${COMMAND_MODULES[$cmd]}"
    for related_cmd in $(echo "${!COMMAND_MODULES[@]}" | tr ' ' '\n' | sort); do
        if [ "${COMMAND_MODULES[$related_cmd]}" = "${module}" ] && [ "${related_cmd}" != "${cmd}" ]; then
            echo "  ${related_cmd}: ${COMMAND_DESCRIPTIONS[$related_cmd]}"
        fi
    done
}

# Main execution
main() {
    # Parse global flags
    local debug_mode=false
    local dry_run=false
    
    while [[ $# -gt 0 ]]; do
        case $1 in
            --debug)
                debug_mode=true
                shift
                ;;
            --dry-run)
                dry_run=true
                shift
                ;;
            *)
                break
                ;;
        esac
    done
    
    # Set debug mode
    if [ "${debug_mode}" = "true" ]; then
        DEBUG="true"
        export DEBUG
    fi
    
    # Set dry run mode
    if [ "${dry_run}" = "true" ]; then
        DRY_RUN="true"
        export DRY_RUN
    fi
    
    # Initialize
    init_directories
    
    # Load modules
    load_modules
    
    # Check if no arguments provided
    if [ $# -eq 0 ]; then
        show_help
        exit 0
    fi
    
    COMMAND=$1
    shift
    SERVICES=("$@")
    
    # Execute command
    case "${COMMAND}" in
        help|--help|-h)
            if [ $# -ge 1 ]; then
                show_command_help "$1"
            else
                show_help
            fi
            ;;
        *)
            # Check if command exists
            if [ -n "${COMMANDS[$COMMAND]}" ]; then
                if command -v "cmd_${COMMAND}" &> /dev/null; then
                    "cmd_${COMMAND}" "${SERVICES[@]}"
                else
                    echo -e "${RED}Error: Command '${COMMAND}' is registered but not implemented${NC}"
                    exit 1
                fi
            else
                echo -e "${RED}Error: Unknown command '${COMMAND}'${NC}"
                echo -e "Use '${GREEN}./manager.sh help${NC}' to see available commands"
                exit 1
            fi
            ;;
    esac
}

# Run main function
main "$@"
