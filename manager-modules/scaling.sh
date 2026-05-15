#!/bin/bash

# Scaling Module - K3s Manager
# Module: scaling

# Command: restart
cmd_restart() {
    check_kubectl || return 1
    
    if [ $# -eq 0 ]; then
        log_error "Please specify services to restart or 'all'"
        help_restart
        return 1
    fi
    
    local services_to_restart=()
    
    # Handle "all" keyword
    if [ "$1" = "all" ]; then
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                services_to_restart+=("$(basename "${service_dir}")")
            fi
        done
    else
        services_to_restart=("$@")
    fi
    
    # Validate all services first
    if ! validate_services "${services_to_restart[@]}"; then
        return 1
    fi
    
    # Restart each service
    for service in "${services_to_restart[@]}"; do
        restart_service "${service}"
        echo ""
    done
    
    log_success "Restart completed for ${#services_to_restart[@]} service(s)"
}

# Restart a single service
restart_service() {
    local service=$1
    
    log_info "Restarting service: ${service}"
    namespace=$(basename "${service}")
    
    # Check if namespace exists
    if [ "${DRY_RUN}" != "true" ] && ! kubectl get namespace "${namespace}" &> /dev/null; then
        log_error "Namespace '${namespace}' not found. Service may not be deployed."
        return 1
    elif [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would check namespace: ${namespace}"
    fi
    
    # Get all deployments in the namespace
    deployments=$(kubectl get deployments -n "${namespace}" -o name 2>/dev/null || true)
    
    if [ -z "${deployments}" ]; then
        log_warning "No deployments found in namespace: ${namespace}"
        return
    fi
    
    log_info "Found $(echo "${deployments}" | wc -l) deployment(s)"
    
    # Restart each deployment
    for deployment in ${deployments}; do
        restart_deployment "${deployment}" "${namespace}"
    done
    
    # Wait for rollout
    if [ "${DRY_RUN}" != "true" ]; then
        wait_for_rollout "${service}"
    fi
    
    log_success "Successfully restarted service: ${service}"
}

# Restart a deployment
restart_deployment() {
    local deployment=$1
    local namespace=$2
    
    log_info "Restarting ${deployment}"
    
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would restart: ${deployment}"
        return
    fi
    
    # Method 1: Using kubectl rollout restart (Kubernetes 1.15+)
    if kubectl rollout restart "${deployment}" -n "${namespace}"; then
        log_success "Triggered restart for ${deployment}"
    else
        # Fallback method: Update annotation
        log_info "Using annotation update method for ${deployment}"
        kubectl patch "${deployment}" -n "${namespace}" \
            -p '{"spec":{"template":{"metadata":{"annotations":{"k3s-manager.restartedAt":"'$(date +%Y-%m-%dT%H:%M:%S)'"}}}}}'
        log_success "Updated annotation for ${deployment}"
    fi
}

# Command: scale
cmd_scale() {
    check_kubectl || return 1
    
    if [ $# -lt 2 ]; then
        log_error "Please specify service and replica count"
        help_scale
        return 1
    fi
    
    local service=$1
    local replicas=$2
    
    if ! validate_service "${service}"; then
        return 1
    fi
    
    if ! [[ "${replicas}" =~ ^[0-9]+$ ]]; then
        log_error "Replicas must be a positive integer"
        return 1
    fi
    
    scale_service "${service}" "${replicas}"
}

# Scale a service
scale_service() {
    local service=$1
    local replicas=$2
    
    log_info "Scaling service ${service} to ${replicas} replicas"
    namespace=$(basename "${service}")
    
    # Check if namespace exists
    if [ "${DRY_RUN}" != "true" ] && ! kubectl get namespace "${namespace}" &> /dev/null; then
        log_error "Namespace '${namespace}' not found. Service may not be deployed."
        return 1
    elif [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would check namespace: ${namespace}"
    fi
    
    # Get all deployments in the namespace
    deployments=$(kubectl get deployments -n "${namespace}" -o name 2>/dev/null || true)
    
    if [ -z "${deployments}" ]; then
        log_error "No deployments found in namespace: ${namespace}"
        return 1
    fi
    
    log_info "Found $(echo "${deployments}" | wc -l) deployment(s)"
    
    # Scale each deployment
    for deployment in ${deployments}; do
        scale_deployment "${deployment}" "${namespace}" "${replicas}"
    done
    
    # Wait for scaling to complete
    if [ "${DRY_RUN}" != "true" ]; then
        wait_for_rollout "${service}"
    fi
    
    log_success "Successfully scaled service ${service} to ${replicas} replicas"
}

# Scale a deployment
scale_deployment() {
    local deployment=$1
    local namespace=$2
    local replicas=$3
    
    log_info "Scaling ${deployment} to ${replicas} replicas"
    
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would scale: ${deployment} to ${replicas}"
        return
    fi
    
    # Get current replicas
    current_replicas=$(kubectl get "${deployment}" -n "${namespace}" -o jsonpath='{.spec.replicas}')
    
    if [ "${current_replicas}" = "${replicas}" ]; then
        log_info "${deployment} already has ${replicas} replicas"
        return
    fi
    
    log_info "Current replicas: ${current_replicas}, Desired: ${replicas}"
    
    if kubectl scale "${deployment}" -n "${namespace}" --replicas="${replicas}"; then
        log_success "Scaled ${deployment} to ${replicas} replicas"
    else
        log_error "Failed to scale ${deployment}"
    fi
}

# Command: logs
cmd_logs() {
    check_kubectl || return 1
    
    if [ $# -eq 0 ]; then
        log_error "Please specify service"
        help_logs
        return 1
    fi
    
    local service=$1
    local container=${2:-""}
    local tail_lines=${3:-"100"}
    local follow=${4:-""}
    
    if ! validate_service "${service}"; then
        return 1
    fi
    
    view_logs "${service}" "${container}" "${tail_lines}" "${follow}"
}

# View logs for a service
view_logs() {
    local service=$1
    local container=$2
    local tail_lines=$3
    local follow=$4
    
    namespace=$(basename "${service}")
    
    # Check if namespace exists
    if ! kubectl get namespace "${namespace}" &> /dev/null; then
        log_error "Namespace '${namespace}' not found. Service may not be deployed."
        return 1
    fi
    
    # Get pods in the namespace
    pods=$(kubectl get pods -n "${namespace}" -o name)
    
    if [ -z "${pods}" ]; then
        log_error "No pods found in namespace: ${namespace}"
        return 1
    fi
    
    log_info "Found $(echo "${pods}" | wc -l) pod(s) in ${namespace}"
    
    # Follow flag
    local follow_flag=""
    if [ "${follow}" = "--follow" ] || [ "${follow}" = "-f" ]; then
        follow_flag="-f"
        log_info "Following logs (Ctrl+C to stop)..."
    fi
    
    # Show logs for each pod
    for pod in ${pods}; do
        echo -e "${BLUE}=== Logs for ${pod} ===${NC}"
        
        if [ -z "${container}" ]; then
            kubectl logs "${pod}" -n "${namespace}" --tail="${tail_lines}" --timestamps ${follow_flag} || true
        else
            kubectl logs "${pod}" -n "${namespace}" -c "${container}" --tail="${tail_lines}" --timestamps ${follow_flag} || true
        fi
        
        echo ""
        
        # If following, break after first pod
        if [ -n "${follow_flag}" ]; then
            break
        fi
    done
    
    if [ -z "${follow_flag}" ]; then
        log_info "Use '--follow' flag to stream logs in real-time"
    fi
}

# Command: exec
cmd_exec() {
    check_kubectl || return 1
    
    if [ $# -lt 2 ]; then
        log_error "Please specify service and command"
        help_exec
        return 1
    fi
    
    local service=$1
    shift
    local command="$*"
    
    if ! validate_service "${service}"; then
        return 1
    fi
    
    exec_in_service "${service}" "${command}"
}

# Execute command in service pods
exec_in_service() {
    local service=$1
    local command=$2
    
    namespace=$(basename "${service}")
    
    # Check if namespace exists
    if ! kubectl get namespace "${namespace}" &> /dev/null; then
        log_error "Namespace '${namespace}' not found. Service may not be deployed."
        return 1
    fi
    
    # Get first pod in the namespace
    pod=$(kubectl get pods -n "${namespace}" -o name | head -1)
    
    if [ -z "${pod}" ]; then
        log_error "No pods found in namespace: ${namespace}"
        return 1
    fi
    
    log_info "Executing in ${pod}: ${command}"
    
    # Execute command
    kubectl exec -it "${pod}" -n "${namespace}" -- ${command}
}

# Help for restart command
help_restart() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh restart <service...|all> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Restarts all deployments in the specified services."
    echo "  Uses kubectl rollout restart or updates annotations."
    echo "  Waits for rollout completion after restart."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Service names to restart"
    echo "  all                      Restart all deployed services"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run                Simulate restart without making changes"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh restart traefik"
    echo "  ./manager.sh restart service1 service2"
    echo "  ./manager.sh restart all"
    echo "  ./manager.sh restart traefik --dry-run"
}

# Help for scale command
help_scale() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh scale <service> <replicas> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Scales all deployments in a service to the specified replica count."
    echo "  Waits for scaling to complete."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service    Service name to scale"
    echo "  replicas   Number of replicas (positive integer)"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run  Simulate scaling without making changes"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh scale traefik 3"
    echo "  ./manager.sh scale traefik 0  # Scale to zero"
    echo "  ./manager.sh scale traefik 1 --dry-run"
}

# Help for logs command
help_logs() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh logs <service> [container] [lines] [--follow]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Shows logs for all pods in a service."
    echo "  Can specify container name for multi-container pods."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service     Service name"
    echo "  container   Optional container name (for multi-container pods)"
    echo "  lines       Number of lines to show (default: 100)"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --follow, -f  Follow logs in real-time"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh logs traefik"
    echo "  ./manager.sh logs traefik traefik"
    echo "  ./manager.sh logs traefik '' 50"
    echo "  ./manager.sh logs traefik '' 100 --follow"
    echo "  ./manager.sh logs traefik -f  # Follow logs"
}

# Help for exec command
help_exec() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh exec <service> <command>"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Executes a command in the first pod of a service."
    echo "  Opens an interactive shell if no command is specified."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service    Service name"
    echo "  command    Command to execute (use quotes for complex commands)"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh exec traefik ls -la"
    echo "  ./manager.sh exec traefik \"ps aux\""
    echo "  ./manager.sh exec traefik /bin/sh  # Interactive shell"
    echo "  ./manager.sh exec traefik          # Default to /bin/sh"
}

# Register module
register_module "scaling" "Scaling and lifecycle operations"

# Register commands
register_command "restart" "Restart service deployments" "scaling"
register_command "scale" "Scale service replicas" "scaling"
register_command "logs" "View service logs" "scaling"
register_command "exec" "Execute command in service pod" "scaling"
