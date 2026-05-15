#!/bin/bash

# Core Module - K3s Manager
# Module: core

# Logging functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_debug() {
    if [ "${DEBUG}" = "true" ]; then
        echo -e "[DEBUG] $1"
    fi
}

log_dry_run() {
    if [ "${DRY_RUN}" = "true" ]; then
        echo -e "${PURPLE}[DRY-RUN]${NC} $1"
    fi
}

# Dry run executor
dry_run_exec() {
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would execute: $*"
    else
        "$@"
    fi
}

# List all services
list_services() {
    if [ ! -d "${SERVICES_DIR}" ]; then
        log_error "Services directory not found"
        return 1
    fi
    
    echo -e "${GREEN}Available Services:${NC}"
    echo ""
    
    local service_count=0
    for service_dir in "${SERVICES_DIR}"/*/; do
        if [ -d "${service_dir}" ]; then
            service_name=$(basename "${service_dir}")
            yaml_files=$(find "${service_dir}" -name "*.yaml" -type f | grep -v ".skip.yaml$" | sort -V)
            yaml_count=$(echo "${yaml_files}" | wc -l)
            skip_count=$(find "${service_dir}" -name "*.skip.yaml" -type f | wc -l)
            
            echo -e "  ${CYAN}${service_name}${NC}:"
            echo "    Path: ${service_dir}"
            echo "    Active manifests: ${yaml_count}"
            echo "    Skipped manifests: ${skip_count}"
            
            # Show manifest files
            if [ "${DEBUG}" = "true" ] && [ ${yaml_count} -gt 0 ]; then
                echo "    Files:"
                for yaml_file in ${yaml_files}; do
                    echo "      - $(basename "${yaml_file}")"
                done
            fi
            
            # Show deployment status if kubectl is available
            if command -v kubectl &> /dev/null && [ "${DRY_RUN}" != "true" ]; then
                namespace=$(basename "${service_dir}")
                if kubectl get namespace "${namespace}" &> /dev/null; then
                    echo -e "    Status: ${GREEN}Deployed${NC}"
                    
                    # Get pods status
                    pods=$(kubectl get pods -n "${namespace}" --no-headers 2>/dev/null || true)
                    if [ -n "${pods}" ]; then
                        running_pods=$(echo "${pods}" | grep -c "Running" || true)
                        total_pods=$(echo "${pods}" | wc -l || true)
                        echo "    Pods: ${running_pods}/${total_pods} running"
                    fi
                else
                    echo -e "    Status: ${YELLOW}Not Deployed${NC}"
                fi
            fi
            echo ""
            service_count=$((service_count + 1))
        fi
    done
    
    if [ ${service_count} -eq 0 ]; then
        echo -e "${YELLOW}No services found in ${SERVICES_DIR}${NC}"
        echo ""
        echo "To add a service:"
        echo "  1. Create a folder in ${SERVICES_DIR}/"
        echo "  2. Add Kubernetes manifests with .yaml extension"
        echo "  3. Number them in order (01-, 02-, etc.)"
        echo "  4. Use .skip.yaml extension to skip files"
    fi
    
    return 0
}

# Brief list of services
list_services_brief() {
    for service_dir in "${SERVICES_DIR}"/*/; do
        if [ -d "${service_dir}" ]; then
            service_name=$(basename "${service_dir}")
            echo "  ${service_name}"
        fi
    done
}

# Get YAML files for a service in numerical order
get_service_yamls() {
    local service_name=$1
    local service_dir="${SERVICES_DIR}/${service_name}"
    
    if [ ! -d "${service_dir}" ]; then
        log_error "Service directory not found: ${service_dir}"
        return 1
    fi
    
    # Find all YAML files, exclude skip files, sort by number
    find "${service_dir}" -name "*.yaml" -type f | \
        grep -v ".skip.yaml$" | \
        sort -V
}

# Get all YAML files for multiple services
get_all_service_yamls() {
    local services=("$@")
    local all_yamls=""
    
    for service in "${services[@]}"; do
        if validate_service "${service}"; then
            service_yamls=$(get_service_yamls "${service}")
            all_yamls="${all_yamls}${service_yamls}"$'\n'
        fi
    done
    
    echo "${all_yamls}" | sort -V | uniq
}

# Check if kubectl is available
check_kubectl() {
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Skipping kubectl check in dry-run mode"
        return 0
    fi
    
    if ! command -v kubectl &> /dev/null; then
        log_error "kubectl is not installed or not in PATH"
        return 1
    fi
    
    # Test kubectl connection
    if ! kubectl cluster-info &> /dev/null; then
        log_error "Cannot connect to Kubernetes cluster"
        return 1
    fi
    
    return 0
}

# Validate service name
validate_service() {
    local service_name=$1
    
    if [ -z "${service_name}" ]; then
        log_error "Service name is required"
        return 1
    fi
    
    if [ ! -d "${SERVICES_DIR}/${service_name}" ]; then
        log_error "Service not found: ${service_name}"
        log_error "Available services:"
        list_services_brief
        return 1
    fi
    
    return 0
}

# Validate multiple services
validate_services() {
    local services=("$@")
    local valid=true
    
    for service in "${services[@]}"; do
        if ! validate_service "${service}"; then
            valid=false
        fi
    done
    
    [ "${valid}" = "true" ]
}

# Command: list
cmd_list() {
    log_info "Listing all services..."
    list_services
}

# Help for list command
help_list() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh list"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Lists all available services in the services directory."
    echo "  Shows deployment status, manifest counts, and pod status."
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Service name and path"
    echo "  • Number of active and skipped manifests"
    echo "  • Deployment status (if kubectl is available)"
    echo "  • Pod status (if deployed)"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh list"
    echo "  ./manager.sh list --debug  # Show detailed file list"
}

# Command: status
cmd_status() {
    check_kubectl || return 1
    
    echo -e "${GREEN}Cluster Status:${NC}"
    echo ""
    
    # Get cluster info
    log_info "Cluster Information:"
    kubectl cluster-info
    echo ""
    
    # Get nodes
    log_info "Nodes:"
    kubectl get nodes -o wide
    echo ""
    
    # Get all namespaces
    log_info "Namespaces:"
    kubectl get namespaces
    echo ""
    
    # If specific services requested
    if [ $# -gt 0 ]; then
        for service in "$@"; do
            if validate_service "${service}"; then
                echo -e "${BLUE}Service: ${service}${NC}"
                namespace=$(basename "${service}")
                
                # Check if namespace exists
                if kubectl get namespace "${namespace}" &> /dev/null; then
                    # Get all resources in namespace
                    kubectl get all -n "${namespace}"
                    echo ""
                    
                    # Get configmaps and secrets
                    kubectl get configmap,secret -n "${namespace}"
                    echo ""
                    
                    # Get events
                    log_info "Recent Events:"
                    kubectl get events -n "${namespace}" --sort-by='.lastTimestamp' | tail -10
                    echo ""
                else
                    echo -e "${YELLOW}Namespace '${namespace}' not found${NC}"
                    echo ""
                fi
            fi
        done
    else
        # Show pods from all namespaces
        log_info "All Pods:"
        kubectl get pods --all-namespaces -o wide
    fi
}

# Help for status command
help_status() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh status [service1] [service2] ..."
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Shows Kubernetes cluster status and service-specific information."
    echo "  Without arguments, shows general cluster status."
    echo "  With service names, shows detailed information for each service."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Optional service names to show details"
    echo ""
    echo -e "${CYAN}Output Includes:${NC}"
    echo "  • Cluster information"
    echo "  • Node status"
    echo "  • Namespace list"
    echo "  • Pod status (all or service-specific)"
    echo "  • Service resources"
    echo "  • Recent events"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh status"
    echo "  ./manager.sh status traefik"
    echo "  ./manager.sh status traefik service_lain"
}

# Command: version
cmd_version() {
    echo -e "${GREEN}K3s Manager${NC}"
    echo "Version: 1.1.0"
    echo "Modules Loaded: ${#MODULE_DESCRIPTIONS[@]}"
    echo "Commands Available: ${#COMMANDS[@]}"
    
    if command -v kubectl &> /dev/null; then
        echo ""
        echo -e "${CYAN}Kubernetes Info:${NC}"
        kubectl version --short 2>/dev/null || echo "  Unable to get Kubernetes version"
    fi
}

# Help for version command
help_version() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh version"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Shows version information for K3s Manager and Kubernetes."
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Manager version"
    echo "  • Number of loaded modules"
    echo "  • Number of available commands"
    echo "  • Kubernetes version (if available)"
}

# Command: modules
cmd_modules() {
    echo -e "${GREEN}Loaded Modules:${NC}"
    echo ""
    
    for module in $(echo "${!MODULE_DESCRIPTIONS[@]}" | tr ' ' '\n' | sort); do
        echo -e "${CYAN}${module}${NC}"
        echo "  Description: ${MODULE_DESCRIPTIONS[$module]}"
        
        # Count commands in this module
        local cmd_count=0
        for cmd in "${!COMMAND_MODULES[@]}"; do
            if [ "${COMMAND_MODULES[$cmd]}" = "${module}" ]; then
                cmd_count=$((cmd_count + 1))
            fi
        done
        echo "  Commands: ${cmd_count}"
        
        # List commands
        if [ ${cmd_count} -gt 0 ]; then
            echo "  Command List:"
            for cmd in $(echo "${!COMMAND_MODULES[@]}" | tr ' ' '\n' | sort); do
                if [ "${COMMAND_MODULES[$cmd]}" = "${module}" ]; then
                    echo "    - ${cmd}"
                fi
            done
        fi
        echo ""
    done
    
    echo -e "${GREEN}Module Files:${NC}"
    for module_file in "${MODULES_DIR}"/*.sh; do
        if [ -f "${module_file}" ]; then
            echo "  $(basename "${module_file}")"
        fi
    done
}

# Help for modules command
help_modules() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh modules"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Shows all loaded modules and their commands."
    echo "  Useful for debugging module loading."
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Module names and descriptions"
    echo "  • Number of commands per module"
    echo "  • List of commands per module"
    echo "  • Module files in manager-modules/"
}

# Initialize module registration
register_module "core" "Core functions and utilities"

# Register core commands
register_command "list" "List all available services" "core"
register_command "status" "Show cluster/service status" "core"
register_command "version" "Show version information" "core"
register_command "modules" "Show loaded modules" "core"
