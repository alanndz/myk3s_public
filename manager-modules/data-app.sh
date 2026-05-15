#!/bin/bash

# App Data Module - K3s Manager
# Module: app-data
# Backup/Restore data per app with checksum and split support

# Configuration
DATA_ROOT="/srv/myk3s"  # Root directory untuk semua data apps
SPLIT_SIZE=${SPLIT_SIZE:-"0"}  # Default: no split. Contoh: "50M", "100M", "1G"

# Command: backup-app
cmd_backup-app() {
    if [ $# -eq 0 ]; then
        log_error "Please specify app name or 'all'"
        help_backup-app
        return 1
    fi
    
    local app_name=$1
    
    # Show split info jika enabled
    if [ "${SPLIT_SIZE}" != "0" ] && [ "${SPLIT_SIZE}" != "" ]; then
        log_info "Split backup enabled: ${SPLIT_SIZE} per file"
    fi
    
    if [ "${app_name}" = "all" ]; then
        backup_all_apps
    else
        backup_single_app "${app_name}"
    fi
}

# Backup single app - FIXED SPLIT VERSION
backup_single_app() {
    local app=$1
    local timestamp=$(date +%Y%m%d_%H%M%S)
    local data_dir="${DATA_ROOT}/${app}/data"
    local backup_dir="${DATA_ROOT}/${app}/backups"
    local backup_base="${backup_dir}/${app}_${timestamp}"
    
    # Validate app data directory
    if [ ! -d "${data_dir}" ]; then
        log_error "App data directory not found: ${data_dir}"
        echo "Available apps:"
        list_available_apps
        return 1
    fi
    
    # Check if data directory has files
    if [ ! "$(ls -A "${data_dir}" 2>/dev/null)" ]; then
        log_warning "App data directory is empty: ${data_dir}"
        return 0
    fi
    
    log_info "Backing up app: ${app}"
    log_info "Data source: ${data_dir}"
    
    # Create backup directory if not exists
    mkdir -p "${backup_dir}"
    
    # Calculate total size
    local total_size
    total_size=$(du -sb "${data_dir}" 2>/dev/null | cut -f1 || echo "0")
    log_info "Total data size: $(bytes_to_human "${total_size}")"
    
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would create backup: ${backup_base}.tar.gz"
        log_dry_run "Would backup from: ${data_dir}"
        if [ "${SPLIT_SIZE}" != "0" ]; then
            log_dry_run "Would split into: ${SPLIT_SIZE} chunks"
        fi
        return 0
    fi
    
    # Create temporary directory for processing
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf ${temp_dir}" EXIT
    
    # Step 1: Create tar archive (to temp location)
    log_info "Creating archive..."
    local tar_file="${temp_dir}/data.tar"
    if ! tar -cf "${tar_file}" -C "${data_dir}" . >/dev/null 2>&1; then
        log_error "Failed to create tar archive"
        return 1
    fi
    
    # Step 2: Create checksum of tar file
    log_info "Calculating checksum..."
    local checksum
    checksum=$(md5sum "${tar_file}" 2>/dev/null | awk '{print $1}')
    if [ -z "${checksum}" ]; then
        log_error "Failed to calculate checksum"
        return 1
    fi
    
    # Step 3: Compress and optionally split
    local backup_files=()
    
    if [ "${SPLIT_SIZE}" != "0" ] && [ "${SPLIT_SIZE}" != "" ]; then
        # Split backup - FIXED VERSION
        log_info "Splitting backup (${SPLIT_SIZE} per file)..."
        
        # Split TAR file dulu (uncompressed)
        if ! split -b "${SPLIT_SIZE}" "${tar_file}" "${temp_dir}/data_part_"; then
            log_error "Failed to split tar file"
            return 1
        fi
        
        # Compress each part individually
        local part_count=0
        for part in "${temp_dir}"/data_part_*; do
            [ -e "${part}" ] || continue
            local part_num
            part_num=$(printf "%03d" ${part_count})
            local part_file="${backup_base}.part${part_num}.tar.gz"
            
            # Compress each part
            if ! gzip -c "${part}" > "${part_file}"; then
                log_error "Failed to compress part ${part_num}"
                return 1
            fi
            
            backup_files+=("${part_file}")
            part_count=$((part_count + 1))
        done
        
        if [ ${part_count} -eq 0 ]; then
            log_error "No backup parts created"
            return 1
        fi
        
        log_info "Created ${part_count} part(s)"
        
    else
        # Normal single file backup
        log_info "Compressing backup..."
        local backup_file="${backup_base}.tar.gz"
        
        if ! gzip -c "${tar_file}" > "${backup_file}" 2>/dev/null; then
            log_error "Failed to compress backup"
            return 1
        fi
        
        backup_files+=("${backup_file}")
    fi
    
    # Step 4: Create metadata and checksum files
    create_backup_metadata "${app}" "${backup_base}" "${data_dir}" "${checksum}" "${backup_files[@]}"
    
    # Step 5: Verify backup integrity
    log_info "Verifying backup integrity..."
    if verify_backup "${backup_base}"; then
        log_success "✓ Backup created and verified successfully"
    else
        log_error "Backup verification failed!"
        return 1
    fi
    
    # Step 6: Auto-cleanup old backups (keep last 5)
    cleanup_old_backups "${app}" 5
    
    # Show summary
    show_backup_summary "${app}" "${backup_base}" "${backup_files[@]}"
    
    return 0
}

# Create backup metadata
create_backup_metadata() {
    local app=$1
    local backup_base=$2
    local data_dir=$3
    local checksum=$4
    shift 4
    local backup_files=("$@")
    
    local metadata_file="${backup_base}.meta"
    local checksum_file="${backup_base}.md5"
    
    # Get file count and size
    local file_count
    file_count=$(find "${data_dir}" -type f 2>/dev/null | wc -l)
    local total_size
    total_size=$(du -sb "${data_dir}" 2>/dev/null | cut -f1 || echo "0")
    
    # Metadata file
    cat > "${metadata_file}" << EOF
app: ${app}
backup_date: $(date -Iseconds)
backup_timestamp: $(date +%s)
source_dir: ${data_dir}
total_files: ${file_count}
total_size: ${total_size}
compression: gzip
split_size: ${SPLIT_SIZE}
part_count: ${#backup_files[@]}
md5_checksum: ${checksum}
created_by: k3s-manager
version: 2.0
EOF
    
    # List backup files
    echo "backup_files:" >> "${metadata_file}"
    for file in "${backup_files[@]}"; do
        local size
        size=$(stat -c%s "${file}" 2>/dev/null || echo "0")
        echo "  - $(basename "${file}"):${size}" >> "${metadata_file}"
    done
    
    # Checksum file (for verification)
    echo "${checksum}  data.tar" > "${checksum_file}"
    
    # Create file list for restoration (optional)
    local filelist="${backup_base}.files"
    find "${data_dir}" -type f 2>/dev/null | sort > "${filelist}" 2>/dev/null || true
}

# Verify backup integrity - UPDATED FOR NEW FORMAT
verify_backup() {
    local backup_base=$1
    local metadata_file="${backup_base}.meta"
    
    if [ ! -f "${metadata_file}" ]; then
        log_error "Metadata file not found: ${metadata_file}"
        return 1
    fi
    
    # Check if all parts exist (for split backup)
    local part_count
    part_count=$(grep "part_count:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    local split_size
    split_size=$(grep "split_size:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    
    local all_good=true
    
    if [ "${split_size}" != "0" ] && [ "${split_size}" != "" ] && [ "${part_count}" -gt 1 ] 2>/dev/null; then
        # Verify split parts
        local i
        for i in $(seq 0 $((part_count - 1)) 2>/dev/null); do
            local part_num
            part_num=$(printf "%03d" "${i}")
            local part_file="${backup_base}.part${part_num}.tar.gz"
            
            if [ ! -f "${part_file}" ]; then
                log_error "Missing backup part: $(basename "${part_file}")"
                all_good=false
                continue
            fi
            
            # Verify each part is readable
            if ! gzip -t "${part_file}" >/dev/null 2>&1; then
                log_error "Corrupted backup part: $(basename "${part_file}")"
                all_good=false
            else
                log_debug "✓ Part ${part_num}: $(basename "${part_file}")"
            fi
        done
        
        if [ "${all_good}" = "true" ]; then
            log_info "✓ All ${part_count} backup parts verified"
        fi
    else
        # Verify single file
        local backup_file="${backup_base}.tar.gz"
        if [ ! -f "${backup_file}" ]; then
            log_error "Backup file not found: $(basename "${backup_file}")"
            all_good=false
        else
            if ! gzip -t "${backup_file}" >/dev/null 2>&1; then
                log_error "Corrupted backup file: $(basename "${backup_file}")"
                all_good=false
            else
                log_info "✓ Backup file verified"
            fi
        fi
    fi
    
    [ "${all_good}" = "true" ]
}

# Backup all apps
backup_all_apps() {
    log_info "Backing up ALL apps..."
    echo ""
    
    local success_count=0
    local fail_count=0
    local skipped_count=0
    
    # Get all apps from data root
    local app_dir
    for app_dir in "${DATA_ROOT}"/*/; do
        if [ -d "${app_dir}" ]; then
            local app
            app=$(basename "${app_dir}")
            local data_dir="${app_dir}/data"
            
            # Check if this is a valid app (has data directory)
            if [ -d "${data_dir}" ] && [ "$(ls -A "${data_dir}" 2>/dev/null)" ]; then
                echo "→ App: ${app}"
                if backup_single_app "${app}"; then
                    success_count=$((success_count + 1))
                else
                    fail_count=$((fail_count + 1))
                fi
                echo ""
            else
                skipped_count=$((skipped_count + 1))
            fi
        fi
    done
    
    # Summary
    echo "================================"
    log_success "Backup completed!"
    log_info "Successful: ${success_count}"
    log_info "Failed: ${fail_count}"
    log_info "Skipped (no data): ${skipped_count}"
    
    if [ ${success_count} -eq 0 ] && [ ${fail_count} -eq 0 ]; then
        log_warning "No apps found with data to backup"
        echo ""
        echo "Make sure apps are deployed and data directory exists:"
        echo "  ${DATA_ROOT}/<app>/data/"
    fi
}

# Cleanup old backups
cleanup_old_backups() {
    local app=$1
    local keep_count=${2:-5}
    local backup_dir="${DATA_ROOT}/${app}/backups"
    
    if [ ! -d "${backup_dir}" ]; then
        return
    fi
    
    # Get unique backup bases (group by timestamp) - handle split backups
    local backup_bases
    backup_bases=$(find "${backup_dir}" -name "*.meta" -type f 2>/dev/null | \
        xargs -I {} basename {} .meta 2>/dev/null | sort -u)
    
    local total_backups
    total_backups=$(echo "${backup_bases}" | wc -l)
    local to_delete=$((total_backups - keep_count))
    
    if [ ${to_delete} -gt 0 ]; then
        log_info "Cleaning up ${to_delete} old backup set(s) for ${app}..."
        
        echo "${backup_bases}" | head -"${to_delete}" | while read -r base; do
            log_info "Removing backup set: ${base}"
            
            # Remove all files related to this backup
            find "${backup_dir}" -name "${base}*" -type f -delete 2>/dev/null
            
            log_debug "Removed: ${base}.*"
        done
    fi
}

# Command: restore-app
cmd_restore-app() {
    if [ $# -lt 2 ]; then
        log_error "Please specify app name and backup file"
        help_restore-app
        return 1
    fi
    
    local app=$1
    local backup_pattern=$2
    
    restore_single_app "${app}" "${backup_pattern}"
}

# Restore single app dengan support split backup
restore_single_app() {
    local app=$1
    local backup_pattern=$2
    
    local data_dir="${DATA_ROOT}/${app}/data"
    local backup_dir="${DATA_ROOT}/${app}/backups"
    
    # Find backup berdasarkan pattern
    local backup_base
    backup_base=$(find_backup_by_pattern "${app}" "${backup_pattern}")
    if [ -z "${backup_base}" ]; then
        log_error "Backup not found for pattern: ${backup_pattern}"
        echo ""
        echo "Available backups for ${app}:"
        list_app_backups "${app}"
        return 1
    fi
    
    local metadata_file="${backup_base}.meta"
    if [ ! -f "${metadata_file}" ]; then
        log_error "Metadata file not found. Backup might be corrupted."
        return 1
    fi
    
    log_info "Restoring app: ${app}"
    log_info "Backup: $(basename "${backup_base}")"
    log_info "Target: ${data_dir}"
    
    # Read metadata
    local backup_date
    backup_date=$(grep "backup_date:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2-)
    local part_count
    part_count=$(grep "part_count:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    local split_size
    split_size=$(grep "split_size:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    local original_md5
    original_md5=$(grep "md5_checksum:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    
    log_info "Backup date: ${backup_date}"
    if [ "${split_size}" != "0" ] && [ "${split_size}" != "" ]; then
        log_info "Split: ${split_size} (${part_count} part(s))"
    fi
    
    # Verify backup sebelum restore
    log_info "Verifying backup integrity..."
    if ! verify_backup "${backup_base}"; then
        log_error "Backup verification failed. Cannot restore."
        return 1
    fi
    
    # Confirm restore
    if [ "${DRY_RUN}" = "true" ]; then
        log_dry_run "Would restore from: $(basename "${backup_base}")"
        log_dry_run "Would restore to: ${data_dir}"
        log_dry_run "Would verify checksum: ${original_md5}"
        return 0
    fi
    
    echo -e "${YELLOW}WARNING: This will overwrite existing data!${NC}"
    read -p "Are you sure? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Restore cancelled"
        return 0
    fi
    
    # Stop app if running
    log_info "Stopping app ${app}..."
    stop_app_for_restore "${app}"
    
    # Safety backup
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local safety_backup="${backup_dir}/${app}_pre_restore_${timestamp}.tar.gz"
    
    if [ -d "${data_dir}" ] && [ "$(ls -A "${data_dir}" 2>/dev/null)" ]; then
        log_info "Creating safety backup..."
        tar -czf "${safety_backup}" -C "${data_dir}" . >/dev/null 2>&1 || true
        log_info "Safety backup: $(basename "${safety_backup}")"
    fi
    
    # Create temporary directory for restoration
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf ${temp_dir}" EXIT
    
    log_info "Restoring data..."
    
    # Reassemble TAR file from parts
    local reassembled_tar="${temp_dir}/reassembled.tar"
    
    if [ "${split_size}" != "0" ] && [ "${split_size}" != "" ] && [ "${part_count}" -gt 1 ] 2>/dev/null; then
        # Reassemble from split parts
        log_info "Reassembling ${part_count} backup parts..."
        
        # Decompress and concatenate all parts
        for i in $(seq 0 $((part_count - 1)) 2>/dev/null); do
            local part_num
            part_num=$(printf "%03d" "${i}")
            local part_file="${backup_base}.part${part_num}.tar.gz"
            
            if [ -f "${part_file}" ]; then
                log_debug "Processing part ${part_num}"
                # Decompress part and append to reassembled tar
                gzip -dc "${part_file}" >> "${reassembled_tar}" 2>/dev/null
            else
                log_error "Missing part: ${part_num}"
                return 1
            fi
        done
    else
        # Single file backup
        local backup_file="${backup_base}.tar.gz"
        if [ ! -f "${backup_file}" ]; then
            log_error "Backup file not found: $(basename "${backup_file}")"
            return 1
        fi
        # Decompress to temp location
        gzip -dc "${backup_file}" > "${reassembled_tar}" 2>/dev/null
    fi
    
    # Verify checksum of reassembled tar
    log_info "Verifying checksum..."
    local current_md5
    current_md5=$(md5sum "${reassembled_tar}" 2>/dev/null | awk '{print $1}')
    
    if [ "${current_md5}" != "${original_md5}" ]; then
        log_error "Checksum verification failed!"
        log_error "Expected: ${original_md5}"
        log_error "Got: ${current_md5}"
        log_error "Backup might be corrupted during reassembly."
        
        # Restore from safety backup
        if [ -f "${safety_backup}" ]; then
            log_info "Restoring from safety backup..."
            restore_from_tar "${safety_backup}" "${data_dir}"
        fi
        
        return 1
    fi
    log_success "✓ Checksum verified: ${current_md5}"
    
    # Clear target directory
    if [ -d "${data_dir}" ]; then
        rm -rf "${data_dir:?}"/*
    else
        mkdir -p "${data_dir}"
    fi
    
    # Extract
    log_info "Extracting files..."
    if ! tar -xf "${reassembled_tar}" -C "${data_dir}" >/dev/null 2>&1; then
        log_error "Failed to extract backup"
        return 1
    fi
    
    # Fix permissions
    chmod -R 755 "${data_dir}" 2>/dev/null || true
    
    # Start app
    log_info "Starting app ${app}..."
    start_app_after_restore "${app}"
    
    # Verify restored files
    local restored_count
    restored_count=$(find "${data_dir}" -type f 2>/dev/null | wc -l)
    local expected_count
    expected_count=$(grep "total_files:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2 || echo "0")
    
    log_success "✓ Restore completed successfully"
    log_info "Restored files: ${restored_count}/${expected_count}"
    log_info "Directory: ${data_dir}"
    
    return 0
}

# Helper function to restore from tar.gz
restore_from_tar() {
    local tar_file=$1
    local target_dir=$2
    
    if [ -d "${target_dir}" ]; then
        rm -rf "${target_dir:?}"/*
    else
        mkdir -p "${target_dir}"
    fi
    
    tar -xzf "${tar_file}" -C "${target_dir}" >/dev/null 2>&1
}

# Find backup by pattern (name, date, latest)
find_backup_by_pattern() {
    local app=$1
    local pattern=$2
    local backup_dir="${DATA_ROOT}/${app}/backups"
    
    if [ ! -d "${backup_dir}" ]; then
        return 1
    fi
    
    case "${pattern}" in
        latest|last|newest)
            # Find latest backup
            find "${backup_dir}" -name "*.meta" -type f 2>/dev/null | sort -r | head -1 | sed 's/\.meta$//'
            ;;
        [0-9]*)
            # Pattern is date/number, find matching backup
            find "${backup_dir}" -name "*${pattern}*.meta" -type f 2>/dev/null | sort -r | head -1 | sed 's/\.meta$//'
            ;;
        *)
            # Exact or partial filename
            find "${backup_dir}" -name "*${pattern}*.meta" -type f 2>/dev/null | sort -r | head -1 | sed 's/\.meta$//'
            ;;
    esac
}

# Show backup summary
show_backup_summary() {
    local app=$1
    local backup_base=$2
    shift 2
    local backup_files=("$@")
    
    echo ""
    echo "========================================"
    echo "  BACKUP SUMMARY - ${app}"
    echo "========================================"
    
    local metadata_file="${backup_base}.meta"
    if [ -f "${metadata_file}" ]; then
        local backup_date
        backup_date=$(grep 'backup_date:' "${metadata_file}" 2>/dev/null | cut -d' ' -f2-)
        local total_size
        total_size=$(grep 'total_size:' "${metadata_file}" 2>/dev/null | cut -d' ' -f2 || echo "0")
        local total_files
        total_files=$(grep 'total_files:' "${metadata_file}" 2>/dev/null | cut -d' ' -f2 || echo "0")
        local checksum
        checksum=$(grep 'md5_checksum:' "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
        local split_size
        split_size=$(grep 'split_size:' "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
        
        echo "Backup Date: ${backup_date}"
        echo "Total Size: $(bytes_to_human "${total_size}")"
        echo "Total Files: ${total_files}"
        echo "Checksum: ${checksum}"
        if [ "${split_size}" != "0" ] && [ "${split_size}" != "" ]; then
            echo "Split: ${split_size}"
            echo "Parts: $(grep 'part_count:' "${metadata_file}" 2>/dev/null | cut -d' ' -f2)"
        fi
    fi
    
    echo ""
    echo "Backup Files:"
    for file in "${backup_files[@]}"; do
        local size
        size=$(du -h "${file}" 2>/dev/null | cut -f1 || echo "0B")
        echo "  📦 $(basename "${file}") (${size})"
    done
    
    echo ""
    echo "Verification Command:"
    local backup_id
    backup_id=$(basename "${backup_base}" | sed 's/_[^_]*$//' 2>/dev/null || echo "latest")
    echo "  ./manager.sh verify-backup ${app} ${backup_id}"
    echo ""
    echo "Restore Command:"
    echo "  ./manager.sh restore-app ${app} ${backup_id}"
    echo "========================================"
}

# Command: verify-backup
cmd_verify-backup() {
    if [ $# -lt 2 ]; then
        log_error "Please specify app name and backup identifier"
        help_verify-backup
        return 1
    fi
    
    local app=$1
    local backup_pattern=$2
    
    verify_backup_integrity "${app}" "${backup_pattern}"
}

# Verify backup integrity
verify_backup_integrity() {
    local app=$1
    local backup_pattern=$2
    
    local backup_base
    backup_base=$(find_backup_by_pattern "${app}" "${backup_pattern}")
    if [ -z "${backup_base}" ]; then
        log_error "Backup not found: ${backup_pattern}"
        return 1
    fi
    
    echo -e "${GREEN}Verifying backup: $(basename "${backup_base}")${NC}"
    echo ""
    
    local metadata_file="${backup_base}.meta"
    if [ ! -f "${metadata_file}" ]; then
        log_error "❌ Metadata file missing"
        return 1
    fi
    
    # Show metadata
    echo "Backup Information:"
    echo "-------------------"
    grep -E "^(app:|backup_date:|total_files:|total_size:|md5_checksum:)" "${metadata_file}" 2>/dev/null | \
        sed 's/^/  /'
    echo ""
    
    # Verify files exist
    echo "Checking backup files..."
    local part_count
    part_count=$(grep "part_count:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    local split_size
    split_size=$(grep "split_size:" "${metadata_file}" 2>/dev/null | cut -d' ' -f2)
    
    local all_files_ok=true
    
    if [ "${split_size}" != "0" ] && [ "${split_size}" != "" ] && [ "${part_count}" -gt 1 ] 2>/dev/null; then
        # Check split parts
        local i
        for i in $(seq 0 $((part_count - 1)) 2>/dev/null); do
            local part_num
            part_num=$(printf "%03d" "${i}")
            local part_file="${backup_base}.part${part_num}.tar.gz"
            
            if [ -f "${part_file}" ]; then
                if gzip -t "${part_file}" >/dev/null 2>&1; then
                    local size
                    size=$(du -h "${part_file}" 2>/dev/null | cut -f1 || echo "0B")
                    echo "  ✓ Part ${part_num}: $(basename "${part_file}") (${size})"
                else
                    echo "  ✗ Part ${part_num}: $(basename "${part_file}") - CORRUPTED"
                    all_files_ok=false
                fi
            else
                echo "  ✗ Part ${part_num}: MISSING"
                all_files_ok=false
            fi
        done
    else
        # Check single file
        local backup_file="${backup_base}.tar.gz"
        if [ -f "${backup_file}" ]; then
            if gzip -t "${backup_file}" >/dev/null 2>&1; then
                local size
                size=$(du -h "${backup_file}" 2>/dev/null | cut -f1 || echo "0B")
                echo "  ✓ Backup file: $(basename "${backup_file}") (${size})"
            else
                echo "  ✗ Backup file: CORRUPTED"
                all_files_ok=false
            fi
        else
            echo "  ✗ Backup file: MISSING"
            all_files_ok=false
        fi
    fi
    
    echo ""
    
    if [ "${all_files_ok}" = "true" ]; then
        log_success "✅ Backup integrity: PASSED"
        return 0
    else
        log_error "❌ Backup integrity: FAILED"
        return 1
    fi
}

# Command: list-app-backups
cmd_list-app-backups() {
    if [ $# -eq 0 ]; then
        list_all_backups
    else
        list_app_backups "$1"
    fi
}

# List backups for specific app
list_app_backups() {
    local app=$1
    local backup_dir="${DATA_ROOT}/${app}/backups"
    
    echo -e "${GREEN}Backups for app: ${app}${NC}"
    echo ""
    
    if [ ! -d "${backup_dir}" ]; then
        echo "  No backup directory found"
        return
    fi
    
    local backups
    backups=$(ls -1 "${backup_dir}"/*.meta 2>/dev/null | wc -l)
    
    if [ "${backups}" -eq 0 ]; then
        echo "  No backups found"
        echo ""
        echo "To create backup:"
        echo "  ./manager.sh backup-app ${app}"
        return
    fi
    
    echo "Backup directory: ${backup_dir}"
    echo "Total backups: ${backups}"
    echo ""
    
    # List backups with details
    ls -lt "${backup_dir}"/*.meta 2>/dev/null | while read -r line; do
        local meta_file
        meta_file=$(echo "${line}" | awk '{print $9}')
        local backup_base="${meta_file%.meta}"
        local filename
        filename=$(basename "${backup_base}")
        local size=""
        local parts=""
        
        # Check if split backup
        if compgen -G "${backup_base}.part*.gz" >/dev/null 2>&1; then
            # Split backup
            local part_count
            part_count=$(ls "${backup_base}".part*.gz 2>/dev/null | wc -l)
            local total_size=0
            local part
            for part in "${backup_base}".part*.gz; do
                local part_size
                part_size=$(stat -c%s "${part}" 2>/dev/null || echo "0")
                total_size=$((total_size + part_size))
            done
            size=$(bytes_to_human "${total_size}")
            parts=" (${part_count} parts)"
        elif [ -f "${backup_base}.tar.gz" ]; then
            # Single file backup
            size=$(du -h "${backup_base}.tar.gz" 2>/dev/null | cut -f1 || echo "0B")
        fi
        
        local date
        date=$(echo "${line}" | awk '{print $6 " " $7 " " $8}')
        
        echo "  📦 ${filename}"
        echo "     Date: ${date}"
        if [ -n "${size}" ]; then
            echo "     Size: ${size}${parts}"
        fi
        
        # Show info from metadata
        if [ -f "${meta_file}" ]; then
            local file_count
            file_count=$(grep "total_files:" "${meta_file}" 2>/dev/null | cut -d' ' -f2)
            if [ -n "${file_count}" ]; then
                echo "     Files: ${file_count}"
            fi
        fi
        echo ""
    done
    
    # Show total size
    local total_size
    total_size=$(du -sh "${backup_dir}" 2>/dev/null | cut -f1 || echo "0B")
    echo "Total storage used: ${total_size}"
}

# List all apps backups
list_all_backups() {
    echo -e "${GREEN}Backups for ALL apps${NC}"
    echo ""
    
    local total_backups=0
    local apps_with_backups=0
    
    local app_dir
    for app_dir in "${DATA_ROOT}"/*/; do
        if [ -d "${app_dir}" ]; then
            local app
            app=$(basename "${app_dir}")
            local backup_dir="${app_dir}/backups"
            
            if [ -d "${backup_dir}" ]; then
                local backups
                backups=$(ls -1 "${backup_dir}"/*.meta 2>/dev/null | wc -l)
                
                if [ "${backups}" -gt 0 ]; then
                    apps_with_backups=$((apps_with_backups + 1))
                    total_backups=$((total_backups + backups))
                    
                    local latest
                    latest=$(ls -t "${backup_dir}"/*.meta 2>/dev/null | head -1)
                    local latest_date
                    latest_date=$(stat -c%y "${latest}" 2>/dev/null | cut -d' ' -f1 || echo "unknown")
                    local total_size
                    total_size=$(du -sh "${backup_dir}" 2>/dev/null | cut -f1 || echo "0B")
                    
                    echo "  📁 ${app}:"
                    echo "     Backups: ${backups}"
                    echo "     Latest: ${latest_date}"
                    echo "     Size: ${total_size}"
                    echo ""
                fi
            fi
        fi
    done
    
    if [ "${apps_with_backups}" -eq 0 ]; then
        echo "  No backups found for any app"
        echo ""
        echo "To create backups:"
        echo "  ./manager.sh backup-app <app>"
        echo "  ./manager.sh backup-app all"
        return
    fi
    
    echo "================================"
    echo "Summary:"
    echo "  Apps with backups: ${apps_with_backups}"
    echo "  Total backup files: ${total_backups}"
    echo "  Backup location: ${DATA_ROOT}/*/backups/"
}

# List available apps (from data directory)
list_available_apps() {
    local app_dir
    for app_dir in "${DATA_ROOT}"/*/; do
        if [ -d "${app_dir}" ]; then
            local app
            app=$(basename "${app_dir}")
            local data_dir="${app_dir}/data"
            
            if [ -d "${data_dir}" ]; then
                echo "  - ${app}"
            fi
        fi
    done
}

# Command: cleanup-app-backups
cmd_cleanup-app-backups() {
    if [ $# -eq 0 ]; then
        log_error "Please specify app name or 'all'"
        help_cleanup-app-backups
        return 1
    fi
    
    local app=$1
    local days=${2:-30}  # Default: 30 days
    
    if [ "${app}" = "all" ]; then
        cleanup_all_old_backups "${days}"
    else
        cleanup_app_old_backups "${app}" "${days}"
    fi
}

# Cleanup old backups for specific app
cleanup_app_old_backups() {
    local app=$1
    local days=$2
    local backup_dir="${DATA_ROOT}/${app}/backups"
    
    if [ ! -d "${backup_dir}" ]; then
        log_warning "No backup directory for app: ${app}"
        return 0
    fi
    
    # Special case: days=0 means delete ALL backups
    if [ "${days}" -eq 0 ]; then
        log_info "Deleting ALL backups for app: ${app}"
        
        if [ "${DRY_RUN}" = "true" ]; then
            log_dry_run "Would delete ALL backups in: ${backup_dir}"
            find "${backup_dir}" -maxdepth 1 -type f -exec echo "[DRY-RUN] Would delete: {}" \;
            return 0
        else
            local file_count
            file_count=$(find "${backup_dir}" -maxdepth 1 -type f | wc -l)
            find "${backup_dir}" -maxdepth 1 -type f -delete
            log_success "Deleted ${file_count} backup file(s) for ${app}"
            return 0
        fi
    fi
    
    log_info "Cleaning up backups older than ${days} days for app: ${app}"
    
    if [ "${DRY_RUN}" = "true" ]; then
        # Find and show what would be deleted
        local count=0
        find "${backup_dir}" -name "*.meta" -type f -mtime "+${days}" 2>/dev/null | while read -r meta_file; do
            local backup_base="${meta_file%.meta}"
            local base_name=$(basename "${backup_base}")
            
            echo "[DRY-RUN] Backup set: ${base_name}"
            
            find "${backup_dir}" -name "${base_name}*" -type f 2>/dev/null | while read -r file; do
                echo "  Would delete: $(basename "${file}")"
            done
            
            count=$((count + 1))
        done
        
        if [ ${count} -eq 0 ]; then
            log_info "No backups older than ${days} days would be deleted"
        fi
        
    else
        local deleted_sets=0
        local deleted_files=0
        
        # Find metadata files older than specified days
        find "${backup_dir}" -name "*.meta" -type f -mtime "+${days}" 2>/dev/null | while read -r meta_file; do
            local backup_base="${meta_file%.meta}"
            local base_name=$(basename "${backup_base}")
            
            log_info "Deleting backup set: ${base_name}"
            
            # Delete all files with this base name
            local set_file_count=0
            find "${backup_dir}" -name "${base_name}*" -type f 2>/dev/null | while read -r file; do
                rm -f "${file}"
                deleted_files=$((deleted_files + 1))
                set_file_count=$((set_file_count + 1))
                log_debug "  Deleted: $(basename "${file}")"
            done
            
            log_info "  Deleted ${set_file_count} file(s) for this set"
            deleted_sets=$((deleted_sets + 1))
        done
        
        if [ ${deleted_sets} -gt 0 ]; then
            log_success "Cleaned up ${deleted_sets} backup set(s), ${deleted_files} file(s) for ${app}"
        else
            log_info "No backups older than ${days} days found for ${app}"
        fi
    fi
    
    return 0
}

# Cleanup old backups for all apps
cleanup_all_old_backups() {
    local days=$1
    
    log_info "Cleaning up old backups (older than ${days} days) for ALL apps..."
    echo ""
    
    local app_dir
    for app_dir in "${DATA_ROOT}"/*/; do
        if [ -d "${app_dir}" ]; then
            local app
            app=$(basename "${app_dir}")
            cleanup_app_old_backups "${app}" "${days}"
        fi
    done
}

# Helper: Convert bytes to human readable
bytes_to_human() {
    local bytes=$1
    local units=("B" "KB" "MB" "GB" "TB")
    local unit=0
    
    while [ "${bytes}" -ge 1024 ] && [ "${unit}" -lt 4 ]; do
        bytes=$((bytes / 1024))
        unit=$((unit + 1))
    done
    
    echo "${bytes}${units[${unit}]}"
}

# Stop app for restore (optional)
stop_app_for_restore() {
    local app=$1
    
    if command -v kubectl &> /dev/null; then
        # Scale down deployments in namespace (namespace = app name)
        if kubectl get namespace "${app}" &> /dev/null; then
            kubectl scale deployment -n "${app}" --replicas=0 --all 2>/dev/null || true
            sleep 2
            log_info "App scaled down to 0 replicas"
        fi
    fi
}

# Start app after restore
start_app_after_restore() {
    local app=$1
    
    if command -v kubectl &> /dev/null; then
        if kubectl get namespace "${app}" &> /dev/null; then
            kubectl scale deployment -n "${app}" --replicas=1 --all 2>/dev/null || true
            log_info "App scaled up to 1 replica"
        fi
    fi
}

# Help functions
help_backup-app() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh backup-app <app|all> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Backs up app data with integrity checks and optional splitting."
    echo ""
    echo -e "${CYAN}Features:${NC}"
    echo "  • MD5 checksum verification"
    echo "  • Split backup support (set SPLIT_SIZE=50M)"
    echo "  • Auto-cleanup (keeps last 5 backups)"
    echo "  • Metadata tracking"
    echo "  • Integrity verification"
    echo ""
    echo -e "${CYAN}Environment Variables:${NC}"
    echo "  SPLIT_SIZE    Split backup into chunks (e.g., '50M', '100M', '1G')"
    echo "                Set to 0 or empty for single file backup"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  # Normal backup"
    echo "  ./manager.sh backup-app trilium"
    echo ""
    echo "  # Split backup (50MB chunks)"
    echo "  SPLIT_SIZE=50M ./manager.sh backup-app postgres"
    echo ""
    echo "  # Split backup (1GB chunks)"
    echo "  SPLIT_SIZE=1G ./manager.sh backup-app all"
    echo ""
    echo "  # Dry-run test"
    echo "  SPLIT_SIZE=10M ./manager.sh backup-app trilium --dry-run"
}

help_restore-app() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh restore-app <app> <backup-id> [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Restores app data with checksum verification."
    echo "  Automatically handles split backups."
    echo ""
    echo -e "${CYAN}Backup Identifier:${NC}"
    echo "  • 'latest' - Most recent backup"
    echo "  • '20231215' - Date pattern"
    echo "  • 'trilium_20231215_143022' - Exact base name"
    echo "  • Partial filename"
    echo ""
    echo -e "${CYAN}Safety Features:${NC}"
    echo "  • Creates safety backup before restore"
    echo "  • MD5 checksum verification"
    echo "  • Split backup reassembly"
    echo "  • Requires confirmation"
    echo "  • Stops/starts app if deployed"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh restore-app trilium latest"
    echo "  ./manager.sh restore-app postgres 20231215"
    echo "  ./manager.sh restore-app redis redis_20231215_143022"
    echo "  ./manager.sh restore-app trilium latest --dry-run"
}

help_verify-backup() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh verify-backup <app> <backup-id>"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Verifies backup integrity without restoring."
    echo "  Checks file existence, compression, and metadata."
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh verify-backup trilium latest"
    echo "  ./manager.sh verify-backup postgres 20231215"
}

help_list-app-backups() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh list-app-backups [app]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Lists app backups."
    echo "  Without argument, lists backups for all apps."
    echo "  With app name, lists backups for that app only."
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh list-app-backups"
    echo "  ./manager.sh list-app-backups trilium"
    echo "  ./manager.sh list-app-backups postgres"
}

help_cleanup-app-backups() {
    echo -e "${CYAN}Usage:${NC} ./manager.sh cleanup-app-backups <app|all> [days] [--dry-run]"
    echo ""
    echo -e "${CYAN}Description:${NC}"
    echo "  Cleans up old app backups."
    echo "  Default: Delete backups older than 30 days."
    echo ""
    echo -e "${CYAN}Arguments:${NC}"
    echo "  app     App name or 'all'"
    echo "  days    Delete backups older than X days (default: 30)"
    echo ""
    echo -e "${CYAN}Examples:${NC}"
    echo "  ./manager.sh cleanup-app-backups trilium"
    echo "  ./manager.sh cleanup-app-backups all 90"
    echo "  ./manager.sh cleanup-app-backups postgres 30 --dry-run"
}

# Register module and commands
register_module "app-data" "App data backup and restore operations"

register_command "backup-app" "Backup app data" "app-data"
register_command "restore-app" "Restore app data" "app-data"
register_command "verify-backup" "Verify backup integrity" "app-data"
register_command "list-app-backups" "List app backups" "app-data"
register_command "cleanup-app-backups" "Cleanup old app backups" "app-data"
