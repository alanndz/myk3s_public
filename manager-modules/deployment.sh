#!/bin/bash

# Deployment Module - K3s Manager
# Module: deployment

# Command: deploy
cmd_deploy() {
    check_kubectl || return 1
    
    if [ $# -eq 0 ]; then
        log_error "Please specify services to deploy or 'all'"
        help_deploy
        return 1
    fi
    
    local services_to_deploy=()
    
    # Handle "all" keyword
    if [ "$1" = "all" ]; then
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                services_to_deploy+=("$(basename "${service_dir}")")
            fi
        done
        
        if [ ${#services_to_deploy[@]} -eq 0 ]; then
            log_error "No services found in ${SERVICES_DIR}"
            return 1
        fi
        
        log_info "Deploying all services: ${services_to_deploy[*]}"
    else
        services_to_deploy=("$@")
    fi
    
    # Validate all services first
    if ! validate_services "${services_to_deploy[@]}"; then
        return 1
    fi
    
    # Deploy each service
    for service in "${services_to_deploy[@]}"; do
        deploy_service "${service}"
        echo ""
    done
    
    log_success "Deployment completed for ${#services_to_deploy[@]} service(s)"
}

# Deploy a single service
deploy_service() {
    local service=$1
    
    log_info "Deploying service: ${service}"
    
    # Get YAML files in order
    yaml_files=$(get_service_yamls "${service}")
    
    if [ -z "${yaml_files}" ]; then
        log_warning "No YAML files found for service: ${service}"
        return
    fi
    
    # Apply each YAML file
    local failed=0
    local applied_count=0
    
    for yaml_file in ${yaml_files}; do
        local filename=$(basename "${yaml_file}")
        log_debug "Processing: ${filename}"
        
        if [ "${DRY_RUN}" = "true" ]; then
            log_dry_run "Would apply: ${filename}"
            applied_count=$((applied_count + 1))
        else
            # Remove deprecated --record flag
            if kubectl apply -f "${yaml_file}"; then
                log_success "Applied: ${filename}"
                applied_count=$((applied_count + 1))
            else
                log_error "Failed to apply: ${filename}"
                failed=1
                break
            fi
        fi
    done
    
    if [ ${failed} -eq 0 ] && [ ${applied_count} -gt 0 ]; then
        if [ "${DRY_RUN}" != "true" ]; then
            wait_for_rollout "${service}"
        fi
        log_success "Successfully deployed service: ${service} (${applied_count} manifests)"
    elif [ ${applied_count} -eq 0 ]; then
        log_warning "No manifests applied for service: ${service}"
    else
        log_error "Failed to deploy service: ${service}"
    fi
}

# Wait for rollout to complete
wait_for_rollout() {
    local service=$1
    local namespace=$(basename "${service}")
    
    log_info "Waiting for rollout to complete for ${service}..."
    
    # Find deployments in the namespace
    deployments=$(kubectl get deployments -n "${namespace}" -o name 2>/dev/null || true)
    
    if [ -z "${deployments}" ]; then
        log_warning "No deployments found in namespace: ${namespace}"
        return
    fi
    
    for deployment in ${deployments}; do
        log_info "Checking rollout for ${deployment}"
        
        if kubectl rollout status "${deployment}" -n "${namespace}" --timeout=300s; then
            log_success "Rollout completed for ${deployment}"
            
            # Show pod status
            pods=$(kubectl get pods -n "${namespace}" -l app="${deployment#deployment.apps/}" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)
            if [ -n "${pods}" ]; then
                log_info "Pods: ${pods}"
                
                # Show pod readiness
                for pod in ${pods}; do
                    pod_status=$(kubectl get pod "${pod}" -n "${namespace}" -o jsonpath='{.status.phase}')
                    pod_ready=$(kubectl get pod "${pod}" -n "${namespace}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
                    log_info "  ${pod}: ${pod_status} (Ready: ${pod_ready})"
                done
            fi
        else
            log_error "Rollout failed for ${deployment}"
            
            # Show detailed information
            kubectl describe "${deployment}" -n "${namespace}"
            
            # Show pod events
            log_info "Recent pod events:"
            kubectl get events -n "${namespace}" --field-selector involvedObject.name="${pods}" --sort-by='.lastTimestamp' | tail -10
            
            # Show pod logs if available
            for pod in ${pods}; do
                log_info "Logs for ${pod}:"
                kubectl logs "${pod}" -n "${namespace}" --tail=20 || true
            done
        fi
    done
}

# Command: delete
cmd_delete() {
    check_kubectl || return 1
    
    if [ $# -eq 0 ]; then
        log_error "Please specify services to delete or 'all'"
        help_delete
        return 1
    fi
    
    local services_to_delete=()
    
    # Handle "all" keyword
    if [ "$1" = "all" ]; then
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                services_to_delete+=("$(basename "${service_dir}")")
            fi
        done
    else
        services_to_delete=("$@")
    fi
    
    # Validate all services first
    if ! validate_services "${services_to_delete[@]}"; then
        return 1
    fi
    
    # Show what will be deleted
    echo -e "${YELLOW}The following services will be deleted:${NC}"
    for service in "${services_to_delete[@]}"; do
        echo "  - ${service}"
        
        # Show resources that will be deleted
        if [ "${DEBUG}" = "true" ]; then
            namespace=$(basename "${service}")
            if kubectl get namespace "${namespace}" &> /dev/null; then
                echo "    Namespace: ${namespace} (will be deleted)"
                resources=$(kubectl api-resources --namespaced=true --verbs=delete -o name | xargs -I {} sh -c "kubectl get {} -n ${namespace} --no-headers 2>/dev/null | head -5" || true)
                if [ -n "${resources}" ]; then
                    echo "    Resources in namespace:"
                    echo "${resources}" | sed 's/^/      - /'
                fi
            fi
        fi
    done
    
    # Confirm deletion
    echo ""
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Dry-run mode: Skipping deletion confirmation"
    else
        read -p "Are you sure you want to delete these services? (y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            log_info "Deletion cancelled"
            return 0
        fi
    fi
    
    # Delete each service
    for service in "${services_to_delete[@]}"; do
        delete_service "${service}"
        echo ""
    done
    
    log_success "Deletion completed for ${#services_to_delete[@]} service(s)"
}

# Delete a single service
delete_service() {
    local service=$1
    
    log_info "Deleting service: ${service}"
    
    # Get YAML files in reverse order
    yaml_files=$(get_service_yamls "${service}" | sort -rV)
    
    # Delete each YAML file
    local deleted_count=0
    
    for yaml_file in ${yaml_files}; do
        local filename=$(basename "${yaml_file}")
        
        if [ "${DRY_RUN}" = "true" ]; then
            log_dry_run "Would delete: ${filename}"
            deleted_count=$((deleted_count + 1))
        else
            if kubectl delete -f "${yaml_file}" --ignore-not-found --wait=false; then
                log_success "Deleted: ${filename}"
                deleted_count=$((deleted_count + 1))
            else
                log_warning "Failed to delete: ${filename}"
            fi
        fi
    done
    
    # Delete namespace if it exists
    namespace=$(basename "${service}")
    if [ "${DRY_RUN}" != "true" ] && kubectl get namespace "${namespace}" &> /dev/null; then
        log_info "Deleting namespace: ${namespace}"
        if kubectl delete namespace "${namespace}" --ignore-not-found --wait=false; then
            log_success "Deleted namespace: ${namespace}"
        fi
    elif [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would delete namespace: ${namespace}"
    fi
    
    if [ ${deleted_count} -gt 0 ] || [ "${DRY_RUN}" = "true" ]; then
        log_success "Successfully deleted service: ${service}"
    else
        log_warning "No resources found for service: ${service}"
    fi
}

# Command: validate
cmd_validate() {
    if [ $# -eq 0 ]; then
        log_error "Please specify services to validate or 'all'"
        help_validate
        return 1
    fi
    
    local services_to_validate=()
    
    # Handle "all" keyword
    if [ "$1" = "all" ]; then
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                services_to_validate+=("$(basename "${service_dir}")")
            fi
        done
    else
        services_to_validate=("$@")
    fi
    
    # Validate all services
    local all_valid=true
    
    for service in "${services_to_validate[@]}"; do
        if validate_service "${service}"; then
            log_success "✓ Service directory exists: ${service}"
            
            # Check YAML files
            yaml_files=$(get_service_yamls "${service}")
            if [ -z "${yaml_files}" ]; then
                log_warning "  No YAML files found (excluding .skip.yaml)"
            else
                log_info "  Found $(echo "${yaml_files}" | wc -l) YAML files"
                
                # Validate each YAML file syntax
                local yaml_valid=true
                for yaml_file in ${yaml_files}; do
                    if [ "${DRY_RUN}" != "true" ] && command -v kubectl &> /dev/null; then
                        if kubectl apply -f "${yaml_file}" --dry-run=client --validate=true &> /dev/null; then
                            log_debug "    ✓ $(basename "${yaml_file}")"
                        else
                            log_error "    ✗ $(basename "${yaml_file}") - Invalid syntax"
                            yaml_valid=false
                        fi
                    else
                        log_dry_run "    Would validate: $(basename "${yaml_file}")"
                    fi
                done
                
                if [ "${yaml_valid}" = "true" ]; then
                    log_success "  All YAML files are valid"
                else
                    log_error "  Some YAML files have errors"
                    all_valid=false
                fi
            fi
        else
            all_valid=false
        fi
        echo ""
    done
    
    if [ "${all_valid}" = "true" ]; then
        log_success "All services are valid!"
        return 0
    else
        log_error "Some services have validation errors"
        return 1
    fi
}

# Command: update
cmd_update() {
    check_kubectl || return 1
    
    if [ $# -eq 0 ]; then
        log_error "Please specify services to update or 'all'"
        help_update
        return 1
    fi
    
    local services_to_update=()
    
    # Handle "all" keyword
    if [ "$1" = "all" ]; then
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                services_to_update+=("$(basename "${service_dir}")")
            fi
        done
    else
        services_to_update=("$@")
    fi
    
    # Validate all services first
    if ! validate_services "${services_to_update[@]}"; then
        return 1
    fi
    
    # Update each service
    for service in "${services_to_update[@]}"; do
        update_service "${service}"
        echo ""
    done
    
    log_success "Update completed for ${#services_to_update[@]} service(s)"
}

# Update a single service
update_service() {
    local service=$1
    
    log_info "Updating service: ${service}"
    
    # Get YAML files in order
    yaml_files=$(get_service_yamls "${service}")
    
    if [ -z "${yaml_files}" ]; then
        log_warning "No YAML files found for service: ${service}"
        return
    fi
    
    # Apply each YAML file with replace strategy
    local failed=0
    local updated_count=0
    
    for yaml_file in ${yaml_files}; do
        local filename=$(basename "${yaml_file}")
        log_debug "Processing: ${filename}"
        
        if [ "${DRY_RUN}" = "true" ]; then
            log_dry_run "Would update: ${filename}"
            updated_count=$((updated_count + 1))
        else
            # Use kubectl apply for updates
            if kubectl apply -f "${yaml_file}"; then
                log_success "Updated: ${filename}"
                updated_count=$((updated_count + 1))
            else
                log_error "Failed to update: ${filename}"
                failed=1
                break
            fi
        fi
    done
    
    if [ ${failed} -eq 0 ] && [ ${updated_count} -gt 0 ]; then
        if [ "${DRY_RUN}" != "true" ]; then
            wait_for_rollout "${service}"
        fi
        log_success "Successfully updated service: ${service} (${updated_count} manifests)"
    elif [ ${updated_count} -eq 0 ]; then
        log_warning "No manifests updated for service: ${service}"
    else
        log_error "Failed to update service: ${service}"
    fi
}

# Command: diff
cmd_diff() {
    check_kubectl || return 1
    
    if [ $# -eq 0 ]; then
        log_error "Please specify services to diff or 'all'"
        help_diff
        return 1
    fi
    
    local services_to_diff=()
    
    # Handle "all" keyword
    if [ "$1" = "all" ]; then
        for service_dir in "${SERVICES_DIR}"/*/; do
            if [ -d "${service_dir}" ]; then
                services_to_diff+=("$(basename "${service_dir}")")
            fi
        done
    else
        services_to_diff=("$@")
    fi
    
    # Validate all services first
    if ! validate_services "${services_to_diff[@]}"; then
        return 1
    fi
    
    # Diff each service
    for service in "${services_to_diff[@]}"; do
        diff_service "${service}"
        echo ""
    done
}

# Diff a single service
diff_service() {
    local service=$1
    
    log_info "Diff for service: ${service}"
    
    # Get YAML files in order
    yaml_files=$(get_service_yamls "${service}")
    
    if [ -z "${yaml_files}" ]; then
        log_warning "No YAML files found for service: ${service}"
        return
    fi
    
    # Show diff for each YAML file
    for yaml_file in ${yaml_files}; do
        local filename=$(basename "${yaml_file}")
        log_info "File: ${filename}"
        
        if [ "${DRY_RUN}" != "true" ] && command -v kubectl &> /dev/null; then
            # Try kubectl diff (available in kubectl 1.18+)
            if kubectl diff -f "${yaml_file}" 2>/dev/null; then
                echo ""
            else
                # Fallback to showing the content
                log_info "Content of ${filename}:"
                cat "${yaml_file}" | head -50
                if [ $(wc -l < "${yaml_file}") -gt 50 ]; then
                    echo "... (truncated)"
                fi
                echo ""
            fi
        else
            log_dry_run "Would show diff for: ${filename}"
        fi
    done
}

# Help for deploy command
help_deploy() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh deploy <service...|all> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Deploys Kubernetes manifests for the specified services."
    echo "  Manifests are applied in numerical order (01-, 02-, etc.)."
    echo "  Files with .skip.yaml extension are ignored."
    echo "  Waits for rollout completion after deployment."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Service names to deploy"
    echo "  all                      Deploy all available services"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run                Simulate deployment without making changes"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh deploy traefik"
    echo "  ./manager.sh deploy service1 service2"
    echo "  ./manager.sh deploy all"
    echo "  ./manager.sh deploy traefik --dry-run"
}

# Help for delete command
help_delete() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh delete <service...|all> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Deletes Kubernetes resources for the specified services."
    echo "  Resources are deleted in reverse numerical order."
    echo "  Requires confirmation before deletion."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Service names to delete"
    echo "  all                      Delete all deployed services"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run                Simulate deletion without making changes"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh delete traefik"
    echo "  ./manager.sh delete service1 service2"
    echo "  ./manager.sh delete all"
    echo "  ./manager.sh delete traefik --dry-run"
}

# Help for validate command
help_validate() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh validate <service...|all>"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Validates service directories and YAML files."
    echo "  Checks for syntax errors in Kubernetes manifests."
    echo "  Useful before deployment to catch errors early."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Service names to validate"
    echo "  all                      Validate all available services"
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Service directory existence"
    echo "  • YAML file count (excluding .skip.yaml)"
    echo "  • YAML syntax validation"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh validate traefik"
    echo "  ./manager.sh validate service1 service2"
    echo "  ./manager.sh validate all"
}

# Help for update command
help_update() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh update <service...|all> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Updates existing deployments with new manifests."
    echo "  Similar to deploy but specifically for updates."
    echo "  Waits for rollout completion after update."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Service names to update"
    echo "  all                      Update all deployed services"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run                Simulate update without making changes"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh update traefik"
    echo "  ./manager.sh update service1 service2"
    echo "  ./manager.sh update all"
    echo "  ./manager.sh update traefik --dry-run"
}

# Help for diff command
help_diff() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh diff <service...|all>"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Shows differences between local manifests and cluster state."
    echo "  Useful to see what will change before deploying."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  service1, service2, ...  Service names to diff"
    echo "  all                      Diff all available services"
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Differences for each YAML file"
    echo "  • Changes that will be applied"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh diff traefik"
    echo "  ./manager.sh diff service1 service2"
    echo "  ./manager.sh diff all"
}

# Register module
register_module "deployment" "Deployment operations (apply, delete, validate, update, diff)"

# Register commands
register_command "deploy" "Deploy services to Kubernetes" "deployment"
register_command "delete" "Delete services from Kubernetes" "deployment"
register_command "validate" "Validate service manifests" "deployment"
register_command "update" "Update existing deployments" "deployment"
register_command "diff" "Show differences between local and cluster" "deployment"

# Command: cleanup
cmd_cleanup() {
    check_kubectl || return 1
    
    local namespace=$1
    
    if [ -z "${namespace}" ]; then
        log_error "Please specify namespace to cleanup"
        help_cleanup
        return 1
    fi
    
    cleanup_namespace "${namespace}"
}

# Cleanup a namespace
cleanup_namespace() {
    local namespace=$1
    
    log_info "Cleaning up namespace: ${namespace}"
    
    # Check if namespace exists
    if ! kubectl get namespace "${namespace}" &> /dev/null; then
        log_error "Namespace '${namespace}' not found"
        return 1
    fi
    
    # List all resources in namespace
    log_info "Resources in namespace ${namespace}:"
    kubectl api-resources --namespaced=true --verbs=list -o name | \
        xargs -I {} sh -c "echo '  {}:' && kubectl get {} -n ${namespace} --no-headers 2>/dev/null | wc -l"
    
    # Confirm cleanup
    echo ""
    read -p "Are you sure you want to cleanup namespace ${namespace}? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Cleanup cancelled"
        return 0
    fi
    
    # Delete all resources in namespace (except namespace itself)
    log_info "Deleting all resources in namespace..."
    
    # Get all resource types in namespace
    for resource in $(kubectl api-resources --namespaced=true --verbs=delete -o name); do
        log_debug "Deleting ${resource}..."
        kubectl delete "${resource}" --all -n "${namespace}" --ignore-not-found --wait=false
    done
    
    log_success "Cleanup completed for namespace: ${namespace}"
}

# Help for cleanup command
help_cleanup() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh cleanup <namespace>"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Cleans up all resources in a namespace (except the namespace itself)."
    echo "  Useful for removing orphaned resources."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  namespace    Namespace name to cleanup"
    echo ""
    echo -e "${CYAN}Warning:${NC}"
    echo "  This will delete ALL resources in the namespace!"
    echo "  Requires confirmation."
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh cleanup default"
    echo "  ./manager.sh cleanup traefik"
}

# Tambahkan ke register_command:
register_command "cleanup" "Cleanup all resources in a namespace" "deployment"
