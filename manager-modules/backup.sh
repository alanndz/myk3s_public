#!/bin/bash

# Backup Module - K3s Manager
# Module: backup

# Command: backup
cmd_backup() {
    local timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_file="${BACKUP_DIR}/backup_${timestamp}.tar.gz"
    
    log_info "Creating backup..."
    
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would create backup: ${backup_file}"
        log_dry_run "Would backup cluster resources and service definitions"
        return 0
    fi
    
    # Create temporary directory
    local temp_dir=$(mktemp -d)
    trap "rm -rf ${temp_dir}" EXIT
    
    # Backup cluster resources
    log_info "Backing up cluster resources..."
    
    # Get all namespaces
    kubectl get namespaces -o json > "${temp_dir}/namespaces.json" 2>/dev/null || true
    
    # Backup all resources by namespace
    namespaces=$(kubectl get namespaces -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)
    
    for ns in ${namespaces}; do
        log_debug "Backing up namespace: ${ns}"
        mkdir -p "${temp_dir}/namespaces/${ns}"
        
        # Backup each resource type
        for resource in $(kubectl api-resources --namespaced=true -o name 2>/dev/null || true); do
            kubectl get "${resource}" -n "${ns}" -o json > "${temp_dir}/namespaces/${ns}/${resource//\//_}.json" 2>/dev/null || true
        done
    done
    
    # Backup cluster-scoped resources
    log_info "Backing up cluster-scoped resources..."
    mkdir -p "${temp_dir}/cluster"
    
    for resource in $(kubectl api-resources --namespaced=false -o name 2>/dev/null || true); do
        kubectl get "${resource}" -o json > "${temp_dir}/cluster/${resource//\//_}.json" 2>/dev/null || true
    done
    
    # Backup service definitions
    log_info "Backing up service definitions..."
    cp -r "${SERVICES_DIR}" "${temp_dir}/services" 2>/dev/null || true
    
    # Create metadata file
    cat > "${temp_dir}/metadata.json" << EOF
{
  "backup_date": "$(date -Iseconds)",
  "manager_version": "1.1.0",
  "kubernetes_version": "$(kubectl version --short 2>/dev/null | tr '\n' '; ' || echo 'unknown')",
  "cluster_name": "$(kubectl config view --minify -o jsonpath='{.clusters[0].name}' 2>/dev/null || echo 'unknown')",
  "namespaces": $(echo "${namespaces}" | wc -w),
  "services": $(find "${SERVICES_DIR}" -maxdepth 1 -type d | wc -l)
}
EOF
    
    # Create archive
    log_info "Creating archive..."
    tar -czf "${backup_file}" -C "${temp_dir}" .
    
    # Calculate size
    local size=$(du -h "${backup_file}" | cut -f1)
    
    log_success "Backup created: ${backup_file} (${size})"
    
    # Show backup info
    echo ""
    echo -e "${CYAN}Backup Information:${NC}"
    cat "${temp_dir}/metadata.json" | jq '.' 2>/dev/null || cat "${temp_dir}/metadata.json"
    
    # List recent backups
    echo ""
    list_backups
}

# Command: restore
cmd_restore() {
    if [ $# -eq 0 ]; then
        log_error "Please specify backup file"
        help_restore
        return 1
    fi
    
    local backup_file=$1
    
    # If backup file is relative, check in backup directory
    if [ ! -f "${backup_file}" ]; then
        backup_file="${BACKUP_DIR}/${backup_file}"
    fi
    
    if [ ! -f "${backup_file}" ]; then
        log_error "Backup file not found: ${backup_file}"
        echo ""
        echo -e "${CYAN}Available backups:${NC}"
        list_backups
        return 1
    fi
    
    # Confirm restoration
    echo -e "${YELLOW}Warning: This will restore the cluster from backup${NC}"
    echo -e "${YELLOW}This may overwrite existing resources${NC}"
    echo ""
    echo -e "${CYAN}Backup file:${NC} ${backup_file}"
    
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Dry-run mode: Would restore from ${backup_file}"
        return 0
    fi
    
    read -p "Are you sure you want to restore? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Restoration cancelled"
        return 0
    fi
    
    restore_backup "${backup_file}"
}

# Restore from backup
restore_backup() {
    local backup_file=$1
    
    log_info "Restoring from backup: ${backup_file}"
    
    # Create temporary directory
    local temp_dir=$(mktemp -d)
    trap "rm -rf ${temp_dir}" EXIT
    
    # Extract backup
    log_info "Extracting backup..."
    tar -xzf "${backup_file}" -C "${temp_dir}"
    
    # Read metadata
    if [ -f "${temp_dir}/metadata.json" ]; then
        log_info "Backup metadata:"
        cat "${temp_dir}/metadata.json" | jq '.' 2>/dev/null || cat "${temp_dir}/metadata.json"
        echo ""
    fi
    
    # Restore cluster-scoped resources
    if [ -d "${temp_dir}/cluster" ]; then
        log_info "Restoring cluster-scoped resources..."
        for resource_file in "${temp_dir}/cluster"/*.json; do
            if [ -f "${resource_file}" ]; then
                resource_name=$(basename "${resource_file}" .json)
                log_debug "Restoring: ${resource_name}"
                kubectl apply -f "${resource_file}" --dry-run=client && \
                kubectl apply -f "${resource_file}" || log_warning "Failed to restore ${resource_name}"
            fi
        done
    fi
    
    # Restore namespaced resources
    if [ -d "${temp_dir}/namespaces" ]; then
        log_info "Restoring namespaced resources..."
        for ns_dir in "${temp_dir}/namespaces"/*/; do
            if [ -d "${ns_dir}" ]; then
                ns=$(basename "${ns_dir}")
                log_info "Restoring namespace: ${ns}"
                
                # Create namespace if it doesn't exist
                kubectl create namespace "${ns}" --dry-run=client -o yaml | kubectl apply -f - || true
                
                # Restore resources in namespace
                for resource_file in "${ns_dir}"/*.json; do
                    if [ -f "${resource_file}" ]; then
                        resource_name=$(basename "${resource_file}" .json)
                        log_debug "Restoring: ${ns}/${resource_name}"
                        kubectl apply -f "${resource_file}" --dry-run=client && \
                        kubectl apply -f "${resource_file}" || log_warning "Failed to restore ${ns}/${resource_name}"
                    fi
                done
            fi
        done
    fi
    
    # Restore service definitions
    if [ -d "${temp_dir}/services" ]; then
        log_info "Restoring service definitions..."
        rsync -av "${temp_dir}/services/" "${SERVICES_DIR}/" --delete
    fi
    
    log_success "Restoration completed"
    
    # Show cluster status
    echo ""
    cmd_status
}

# Command: snapshot
cmd_snapshot() {
    local timestamp=$(date +%Y%m%d_%H%M%S)
    local snapshot_file="${SNAPSHOT_DIR}/snapshot_${timestamp}.yaml"
    
    log_info "Creating snapshot..."
    
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would create snapshot: ${snapshot_file}"
        log_dry_run "Would snapshot cluster state"
        return 0
    fi
    
    # Get all resources
    {
        # Cluster information
        echo "# K3s Manager Snapshot"
        echo "# Created: $(date)"
        echo "# Cluster: $(kubectl config current-context 2>/dev/null || echo 'unknown')"
        echo ""
        
        # Namespaces
        echo "---"
        echo "# Namespaces"
        kubectl get namespaces -o yaml
        
        # Cluster-scoped resources (excluding secrets for safety)
        for resource in $(kubectl api-resources --namespaced=false --verbs=list -o name 2>/dev/null | grep -v secret); do
            echo "---"
            echo "# ${resource}"
            kubectl get "${resource}" -o yaml 2>/dev/null || true
        done
        
        # Namespaced resources by namespace
        namespaces=$(kubectl get namespaces -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)
        for ns in ${namespaces}; do
            echo "---"
            echo "# Namespace: ${ns}"
            
            for resource in $(kubectl api-resources --namespaced=true --verbs=list -o name 2>/dev/null | grep -v secret); do
                resources=$(kubectl get "${resource}" -n "${ns}" --no-headers 2>/dev/null || true)
                if [ -n "${resources}" ]; then
                    echo "---"
                    echo "# ${resource} in ${ns}"
                    kubectl get "${resource}" -n "${ns}" -o yaml 2>/dev/null || true
                fi
            done
        done
    } > "${snapshot_file}"
    
    # Calculate size
    local size=$(du -h "${snapshot_file}" | cut -f1)
    local lines=$(wc -l < "${snapshot_file}")
    
    log_success "Snapshot created: ${snapshot_file}"
    log_info "Size: ${size}, Lines: ${lines}"
    
    # List recent snapshots
    echo ""
    list_snapshots
}

# List backups
list_backups() {
    echo -e "${CYAN}Recent Backups:${NC}"
    if [ -d "${BACKUP_DIR}" ] && [ -n "$(ls -A ${BACKUP_DIR} 2>/dev/null)" ]; then
        ls -lh "${BACKUP_DIR}"/*.tar.gz 2>/dev/null | sort -r | head -10 | while read line; do
            echo "  ${line}"
        done
    else
        echo "  No backups found"
    fi
}

# List snapshots
list_snapshots() {
    echo -e "${CYAN}Recent Snapshots:${NC}"
    if [ -d "${SNAPSHOT_DIR}" ] && [ -n "$(ls -A ${SNAPSHOT_DIR} 2>/dev/null)" ]; then
        ls -lh "${SNAPSHOT_DIR}"/*.yaml 2>/dev/null | sort -r | head -10 | while read line; do
            echo "  ${line}"
        done
    else
        echo "  No snapshots found"
    fi
}

# Command: list-backups
cmd_list_backups() {
    list_backups
}

# Command: list-snapshots
cmd_list_snapshots() {
    list_snapshots
}

# Help for backup command
help_backup() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh backup [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Creates a comprehensive backup of the Kubernetes cluster."
    echo "  Backs up all resources, service definitions, and metadata."
    echo "  Backup is stored in: ${BACKUP_DIR}/"
    echo ""
    echo -e "${CYAN}Backup Includes:${NC}"
    echo "  • All namespaced resources"
    echo "  • Cluster-scoped resources"
    echo "  • Service definitions"
    echo "  • Metadata (version, date, cluster info)"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run  Simulate backup without creating files"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh backup"
    echo "  ./manager.sh backup --dry-run"
}

# Help for restore command
help_restore() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh restore <backup-file> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Restores a Kubernetes cluster from backup."
    echo "  Requires confirmation before restoration."
    echo "  May overwrite existing resources."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  backup-file  Backup file name or full path"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run    Simulate restoration without making changes"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh restore backup_20231215_143022.tar.gz"
    echo "  ./manager.sh restore ${BACKUP_DIR}/backup_20231215_143022.tar.gz"
    echo "  ./manager.sh restore backup_20231215_143022.tar.gz --dry-run"
}

# Help for snapshot command
help_snapshot() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh snapshot [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Creates a YAML snapshot of the entire cluster state."
    echo "  Useful for debugging and documentation."
    echo "  Snapshot is stored in: ${SNAPSHOT_DIR}/"
    echo ""
    echo -e "${CYAN}Snapshot Includes:${NC}"
    echo "  • All resources (excluding secrets)"
    echo "  • Organized by namespace"
    echo "  • Human-readable YAML format"
    echo ""
    echo -e "${CYAN}Options:${NC}"
    echo "  --dry-run  Simulate snapshot without creating files"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh snapshot"
    echo "  ./manager.sh snapshot --dry-run"
}

# Help for list-backups command
help_list_backups() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh list-backups"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Lists all available backups."
    echo "  Shows file size and modification date."
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Backup file names"
    echo "  • File sizes"
    echo "  • Modification dates"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh list-backups"
}

# Help for list-snapshots command
help_list_snapshots() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh list-snapshots"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Lists all available snapshots."
    echo "  Shows file size and modification date."
    echo ""
    echo -e "${CYAN}Output:${NC}"
    echo "  • Snapshot file names"
    echo "  • File sizes"
    echo "  • Modification dates"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh list-snapshots"
}

# Register module
register_module "backup" "Backup and restore operations"

# Register commands
register_command "backup" "Create cluster backup" "backup"
register_command "restore" "Restore cluster from backup" "backup"
register_command "snapshot" "Create cluster snapshot" "backup"
register_command "list-backups" "List available backups" "backup"
register_command "list-snapshots" "List available snapshots" "backup"
