# **K3s Manager**

A powerful, modular Kubernetes (K3s) management tool with automated deployment, backup/restore, and monitoring capabilities.

## **✨ Features**

### **🔄 Deployment & Management**
- **Declarative deployments** - Organize manifests in numbered order
- **Smart ordering** - Automatically applies manifests in sequence (01-, 02-, etc.)
- **Skip support** - Ignore files with `.skip.yaml` extension
- **Rollout monitoring** - Auto-wait for deployments to complete
- **Multi-app deployment** - Deploy multiple apps with one command

### **💾 Backup & Restore**
- **App data backup** - Backup persistent volumes per application
- **Split backup support** - Split large backups into manageable chunks
- **MD5 checksum verification** - Ensure backup integrity
- **Auto-cleanup** - Keep only last 5 backups automatically
- **Safety first** - Creates safety backup before restore

### **📊 Monitoring & Operations**
- **Cluster status** - Comprehensive cluster health overview
- **App-specific status** - Detailed per-application status
- **Log management** - Easy access to application logs
- **Scale operations** - Scale deployments up/down easily
- **Rollback support** - Revert to previous deployments

### **🔧 Developer Friendly**
- **Modular architecture** - Easy to extend with new modules
- **Dynamic help** - Auto-generated command documentation
- **Dry-run mode** - Test commands before execution
- **Debug mode** - Detailed output for troubleshooting
- **Color-coded output** - Easy-to-read terminal output

## **📁 Project Structure**

```
myk3s/
├── manager.sh                      # Main entry point
├── manager-modules/                # All functionality modules
│   ├── core.sh                     # Core utilities and logging
│   ├── deployment.sh               # Deployment operations
│   ├── app-data.sh                 # App data backup/restore
│   ├── scaling.sh                  # Scaling and lifecycle ops
│   └── backup.sh                   # Cluster backup/restore
├── apps/                           # Application manifests
│   ├── trilium/                    # Trilium Notes app
│   │   ├── 01-namespace.yaml      # Namespace definition
│   │   ├── 02-pvc.yaml            # Persistent volume claim
│   │   ├── 03-deployment.yaml     # Deployment spec
│   │   ├── 04-service.yaml        # Service definition
│   │   └── 05-ingress.yaml        # Ingress rules
│   ├── postgres/                   # PostgreSQL database
│   └── redis/                      # Redis cache
├── .k3s-manager/                   # Manager data
│   ├── logs/                       # Operation logs
│   ├── backups/                    # Cluster backups
│   └── snapshots/                  # Config snapshots
└── /srv/myk3s/                     # Persistent data (external)
    ├── trilium/
    │   ├── data/                   # App data
    │   └── backups/                # App backups
    └── postgres/
        ├── data/
        └── backups/
```

## **🚀 Quick Start**

### **1. Installation**

```bash
# Clone the repository
git clone https://github.com/yourusername/k3s-manager.git
cd k3s-manager

# Make executable
chmod +x manager.sh

# Create data directory
sudo mkdir -p /srv/myk3s
sudo chmod 755 /srv/myk3s
```

### **2. Create Your First App**

```bash
# Create app directory
mkdir -p apps/myapp

# Create manifests (in order)
cat > apps/myapp/01-namespace.yaml << EOF
apiVersion: v1
kind: Namespace
metadata:
  name: myapp
EOF

cat > apps/myapp/02-deployment.yaml << EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp
  namespace: myapp
spec:
  replicas: 1
  selector:
    matchLabels:
      app: myapp
  template:
    metadata:
      labels:
        app: myapp
    spec:
      containers:
      - name: myapp
        image: nginx:latest
        ports:
        - containerPort: 80
EOF

# Create data directory
sudo mkdir -p /srv/myk3s/myapp/{data,backups}
```

### **3. Basic Usage**

```bash
# Show help
./manager.sh help

# List all apps
./manager.sh list

# Deploy an app
./manager.sh deploy myapp

# Check status
./manager.sh status myapp

# Backup app data
./manager.sh backup-app myapp

# Scale the app
./manager.sh scale myapp 3

# View logs
./manager.sh logs myapp

# Restart app
./manager.sh restart myapp

# Delete app
./manager.sh delete myapp
```

## **📚 Command Reference**

### **App Management**
| Command | Description | Example |
|---------|-------------|---------|
| `list` | List all apps | `./manager.sh list` |
| `deploy` | Deploy app(s) | `./manager.sh deploy myapp` |
| `delete` | Delete app(s) | `./manager.sh delete myapp` |
| `status` | Show status | `./manager.sh status [app]` |
| `restart` | Restart app(s) | `./manager.sh restart myapp` |
| `scale` | Scale deployment | `./manager.sh scale myapp 3` |

### **Data Management**
| Command | Description | Example |
|---------|-------------|---------|
| `backup-app` | Backup app data | `./manager.sh backup-app myapp` |
| `restore-app` | Restore app data | `./manager.sh restore-app myapp latest` |
| `verify-backup` | Verify backup integrity | `./manager.sh verify-backup myapp latest` |
| `list-app-backups` | List backups | `./manager.sh list-app-backups [app]` |
| `cleanup-app-backups` | Clean old backups | `./manager.sh cleanup-app-backups myapp 30` |

### **Cluster Operations**
| Command | Description | Example |
|---------|-------------|---------|
| `backup` | Backup cluster config | `./manager.sh backup` |
| `restore` | Restore cluster | `./manager.sh restore backup.tar.gz` |
| `snapshot` | Create config snapshot | `./manager.sh snapshot` |
| `list-backups` | List cluster backups | `./manager.sh list-backups` |

### **Development & Debug**
| Command | Description | Example |
|---------|-------------|---------|
| `validate` | Validate manifests | `./manager.sh validate myapp` |
| `diff` | Show config differences | `./manager.sh diff myapp` |
| `modules` | Show loaded modules | `./manager.sh modules` |
| `version` | Show version info | `./manager.sh version` |

## **🔧 Advanced Features**

### **Split Backup Support**
```bash
# Backup with 50MB chunks
SPLIT_SIZE=50M ./manager.sh backup-app myapp

# Backup with 1GB chunks  
SPLIT_SIZE=1G ./manager.sh backup-app all

# Disable split backup
SPLIT_SIZE=0 ./manager.sh backup-app myapp
```

### **Dry-run Mode**
```bash
# Test deployment
./manager.sh deploy myapp --dry-run

# Test backup
./manager.sh backup-app myapp --dry-run

# Test restore
./manager.sh restore-app myapp latest --dry-run
```

### **Debug Mode**
```bash
# Enable debug output
./manager.sh --debug deploy myapp

# Combined flags
./manager.sh --debug --dry-run deploy myapp
```

## **📦 App Manifest Structure**

### **File Naming Convention**
```
apps/myapp/
├── 01-namespace.yaml      # Namespace (required)
├── 02-pvc.yaml           # Persistent volumes (optional)
├── 03-configmap.yaml     # ConfigMaps (optional)
├── 04-secret.yaml        # Secrets (optional)
├── 05-deployment.yaml    # Deployment (required)
├── 06-service.yaml       # Service (optional)
├── 07-ingress.yaml       # Ingress (optional)
└── 08-skip-me.skip.yaml  # Will be ignored
```

### **Example PVC with HostPath**
```yaml
# apps/myapp/02-pvc.yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: myapp-pv
spec:
  capacity:
    storage: 10Gi
  accessModes:
    - ReadWriteOnce
  hostPath:
    path: /srv/myk3s/myapp/data  # Data location
    type: DirectoryOrCreate
```

## **⏰ Automation Examples**

### **Cron Jobs for Automated Backups**
```bash
# Backup all apps daily at 2 AM
0 2 * * * /path/to/myk3s/manager.sh backup-app all

# Backup critical app every 6 hours
0 */6 * * * /path/to/myk3s/manager.sh backup-app trilium

# Cleanup old backups weekly
0 3 * * 0 /path/to/myk3s/manager.sh cleanup-app-backups all 30

# Verify backups monthly
0 4 1 * * /path/to/myk3s/manager.sh verify-backup all latest
```

### **Git Integration**
```bash
#!/bin/bash
# git-sync.sh - Auto-commit manifest changes

cd /path/to/myk3s

# Commit manifest changes
if ! git diff --quiet -- apps/; then
    git add apps/
    git commit -m "Update app manifests: $(date)"
    git push origin main
fi

# Backup cluster config
./manager.sh snapshot
```

## **🔐 Security Considerations**

### **Data Protection**
- **App data isolation**: Each app has separate `/srv/myk3s/<app>/data/`
- **Backup encryption**: Consider encrypting backup files for sensitive data
- **Access control**: Restrict access to `/srv/myk3s/` directory

### **Kubernetes Security**
```yaml
# Example security context in deployment
securityContext:
  runAsNonRoot: true
  runAsUser: 1000
  allowPrivilegeEscalation: false
  capabilities:
    drop:
      - ALL
```

## **🐛 Troubleshooting**

### **Common Issues**

1. **"kubectl not found"**
   ```bash
   # Install kubectl
   curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
   sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
   ```

2. **"Permission denied" on /srv/myk3s/**
   ```bash
   # Fix permissions (adjust user as needed)
   sudo chown -R $(whoami):$(whoami) /srv/myk3s
   sudo chmod -R 755 /srv/myk3s
   ```

3. **Backup verification fails**
   ```bash
   # Check disk space
   df -h /srv/myk3s/
   
   # Manually verify backup
   gzip -t /srv/myk3s/myapp/backups/myapp_*.tar.gz
   ```

### **Debug Commands**
```bash
# Enable debug output
DEBUG=true ./manager.sh deploy myapp

# Check module loading
./manager.sh modules

# View manager logs
tail -f .k3s-manager/logs/*.log
```

## **📈 Performance Tips**

### **For Large Deployments**
```bash
# Use split backups for large datasets
SPLIT_SIZE=100M ./manager.sh backup-app large-app

# Schedule backups during low-traffic periods
0 1 * * * /path/to/manager.sh backup-app all  # 1 AM daily

# Cleanup old backups regularly
0 3 * * 0 /path/to/manager.sh cleanup-app-backups all 14  # Keep 2 weeks
```

### **Optimize Manifest Order**
```
apps/large-app/
├── 01-namespace.yaml      # First - creates namespace
├── 02-storage.yaml        # Early - PVCs can be provisioning
├── 03-configs.yaml        # Before deployments
├── 04-db.yaml            # Databases before apps
├── 05-backend.yaml       # Backend services
├── 06-frontend.yaml      # Frontend last
└── 07-ingress.yaml       # Routing last
```

## **🤝 Contributing**

### **Adding New Modules**
1. Create `manager-modules/new-feature.sh`
2. Implement your commands
3. Register module and commands
4. Update README.md

### **Module Template**
```bash
#!/bin/bash
# manager-modules/template.sh

# Register module
register_module "template" "Description of your module"

# Register commands
register_command "new-command" "Description" "template"

# Implement command
cmd_new-command() {
    # Your implementation here
    log_info "New command executed"
}

# Help function
help_new-command() {
    echo "Usage: ./manager.sh new-command"
    echo "Description of new command"
}
```

## **📄 License**

MIT License - see [LICENSE](LICENSE) file for details.

## **🙏 Acknowledgments**

- [K3s](https://k3s.io/) - Lightweight Kubernetes
- [Kubernetes](https://kubernetes.io/) - Container orchestration
- All contributors and users


