# DrawingPad Kubernetes Deployment Guide

## Quick Start

### Prerequisites
- k3d cluster with nginx ingress controller and cert-manager installed
- Docker available for building the image
- kubectl configured for your k3d cluster

### Step 1: Build Docker Image

```bash
# Navigate to the DrawingPad directory
cd /home/yash/software/DrawingPad

# Build the Docker image
docker build -t drawingpad:latest .

# Import the image into your k3d cluster
k3d image import drawingpad:latest -c k3d-public
```

### Step 2: Ensure cert-manager is Installed

```bash
# Check if cert-manager is installed
kubectl get pods -n cert-manager

# If not installed, install it:
helm repo add jetstack https://charts.jetstack.io
helm repo update
helm install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --create-namespace \
  --set installCRDs=true
```

### Step 3: Deploy ClusterIssuer for Let's Encrypt

```bash
# Apply the cert-manager issuer configuration
kubectl apply -f k8s-cert-manager.yaml
```

### Step 4: Deploy the Application

```bash
# Apply the complete deployment manifest
kubectl apply -f k8s-deployment.yaml

# Verify the deployment
kubectl get pods -n drawingpad
kubectl get svc -n drawingpad
kubectl get ingress -n drawingpad
```

### Step 5: Verify Certificate Generation

```bash
# Wait for the certificate to be created (may take a few minutes)
kubectl get certificate -n drawingpad

# Check certificate status
kubectl describe certificate drawingpad-tls -n drawingpad

# View the secret
kubectl get secret drawingpad-tls -n drawingpad
```

### Step 6: Test Access

```bash
# Get the ingress IP/hostname (or use port-forward if testing locally)
kubectl get ingress -n drawingpad

# Via port-forward for local testing:
kubectl port-forward -n drawingpad svc/drawingpad 8080:80

# Then access: http://localhost:8080 or https://whiteboard.relics.devya.sh
```

## Configuration Details

### Memory Management
- **Limit**: 256MB
- **Behavior**: Pod is OOMKilled and automatically restarted when exceeding 256MB
- **Request**: 128MB (reserved for scheduling)

### Restart Policies

#### 1. **Automatic OOM Restart** (Memory Leak)
- Configured via `resources.limits.memory: 256Mi`
- Kubelet automatically restarts pod when OOM occurs
- No additional configuration needed

#### 2. **Every Other Day Restart**
- Configured via CronJob: `drawingpad-restart-every-other-day`
- Schedule: `0 2 */2 * *` (2 AM every other day)
- Deletes the pod to trigger a new deployment
- Requires `drawingpad-controller` ServiceAccount with pod deletion permissions

#### 3. **CPU-Based Restart (≥80% for 10 minutes)**
- Implemented via sidecar container `cpu-monitor`
- Monitors CPU usage using `top` command
- Kills the main process if CPU ≥ 80% for 10 consecutive minutes
- Sidecar automatically restarts with the pod

### Probes

#### Liveness Probe
- **Type**: HTTP GET
- **Endpoint**: `/` on port 8080
- **Purpose**: Restart pod if unresponsive
- **Interval**: Every 30 seconds
- **Failure threshold**: 3 consecutive failures

#### Readiness Probe
- **Type**: HTTP GET
- **Endpoint**: `/` on port 8080
- **Purpose**: Mark pod as ready to receive traffic
- **Interval**: Every 10 seconds

### SSL/TLS Configuration

#### Ingress
- **Domain**: `whiteboard.relics.devya.sh`
- **Issuer**: Let's Encrypt (Production)
- **TLS Secret**: `drawingpad-tls`
- **Auto-renewal**: cert-manager handles automatic renewal 30 days before expiry

#### DNS Requirements
- DNS A record for `whiteboard.relics.devya.sh` must point to your k3d ingress controller IP
- DNS propagation should be complete before applying the ingress

## Monitoring and Troubleshooting

### Check Pod Status
```bash
kubectl get pods -n drawingpad -o wide
kubectl describe pod <pod-name> -n drawingpad
kubectl logs <pod-name> -n drawingpad
kubectl logs <pod-name> -n drawingpad -c cpu-monitor
```

### Check Memory Usage
```bash
# Real-time memory monitoring
kubectl top pods -n drawingpad

# For details
kubectl get pod <pod-name> -n drawingpad -o json | jq '.status.containerStatuses[].state'
```

### Monitor CPU Sidecar
```bash
# View CPU monitor logs
kubectl logs <pod-name> -n drawingpad -c cpu-monitor -f
```

### Force a Manual Restart
```bash
# Delete the pod (it will be recreated by the deployment)
kubectl delete pod <pod-name> -n drawingpad
```

### Check Scheduled Restarts
```bash
# View cronjob execution history
kubectl get jobs -n drawingpad -l cronjob-name=drawingpad-restart-every-other-day

# Manually trigger a cronjob for testing:
kubectl create job --from=cronjob/drawingpad-restart-every-other-day test-restart -n drawingpad
```

## Resource Leak Analysis

The DrawingPad application has the following memory leak issues:

### Primary Leak: SessionHost Queue Growth
**Location**: [include/Session.hxx](include/Session.hxx) and [source/Session.cxx](source/Session.cxx)

**Problem**:
- The `SessionHost::data` map stores `std::vector<std::string>` for each session
- Each drawing operation is appended to the vector via `dequeue()` method
- While the cron thread removes timed-out sessions, **active sessions accumulate unbounded memory** because:
  1. Queue data is never cleared/trimmed - only appended to
  2. The vector just keeps growing with each drawing action
  3. No mechanism to limit individual session data size

**Impact**: Long-lived sessions will cause memory to grow continuously until OOM

### Secondary Leak: RAMFS File Cache
**Location**: [include/RAMFS.hxx](include/RAMFS.hxx)

**Problem**:
- The `ramfs::filesystem` caches files indefinitely in `std::unordered_map<std::string, std::string>`
- `get_file_autocache()` method loads files into cache on first access
- **No eviction policy** - files are cached forever in memory
- For a long-running instance, this wastes memory on static assets

**Impact**: Memory usage grows as more unique files are accessed

### Tertiary Issue: Detached Cron Thread
**Location**: [source/Session.cxx](source/Session.cxx) constructor

**Problem**:
- `cron_thread = std::thread(&SessionHost::cron, this)` - thread is created but **never joined**
- If SessionHost is destroyed, the detached thread continues running
- The cron thread is an infinite loop with no exit condition

**Impact**: Thread resource leak; cleanup is never called on destruction

## Why the 256MB Limit Will Help

With these leaks, the application will eventually hit the 256MB memory limit and be restarted. The automatic restart mechanism ensures:
1. **Memory is freed** when pod is killed and recreated
2. **Session history is lost** (fresh start each time)
3. **File cache is cleared** when the process restarts

The every-other-day restart and CPU-based restart provide additional safety mechanisms to prevent the app from consuming excessive resources during normal operation.

## Customization

### Change Restart Schedule
Edit the CronJob schedule in `k8s-deployment.yaml`:
```yaml
schedule: "0 2 */2 * *"  # Change this to your preferred schedule
```

Common schedules:
- Daily at 2 AM: `0 2 * * *`
- Every 12 hours: `0 */12 * * *`
- Every 6 hours: `0 */6 * * *`

### Adjust CPU Threshold
Edit the ConfigMap in `k8s-deployment.yaml`:
```bash
THRESHOLD=80  # Change this percentage (0-100)
DURATION=600  # Change this duration in seconds
```

### Increase Memory Limit
Edit the Deployment resources in `k8s-deployment.yaml`:
```yaml
limits:
  memory: "512Mi"  # Increase as needed
```

## Production Checklist

- [ ] Email in Let's Encrypt issuer is set to a valid address
- [ ] DNS propagation verified for `whiteboard.relics.devya.sh`
- [ ] cert-manager installed and running
- [ ] Docker image built and imported to k3d
- [ ] All YAML files applied in correct order
- [ ] Certificate successfully generated (check with `kubectl get certificate`)
- [ ] Application accessible at `https://whiteboard.relics.devya.sh`
- [ ] Pod status is Running/Ready
- [ ] Logs show no errors

## Rollback/Cleanup

```bash
# Stop the deployment
kubectl delete -f k8s-deployment.yaml
kubectl delete -f k8s-cert-manager.yaml

# Remove the namespace
kubectl delete namespace drawingpad

# Remove images from k3d
k3d image rm drawingpad:latest -c k3d-public
```

## Notes

- The CPU monitoring sidecar uses `top` which has some overhead. Monitor resource usage accordingly.
- Adjust `CHECK_INTERVAL` and `DURATION` in the CPU monitor script for different sensitivity levels.
- For production use, consider using proper log aggregation (ELK, Loki, etc.) instead of relying on kubectl logs.
- The liveness probe uses HTTP GET - ensure your application properly responds to HTTP requests.
- SSL certificates auto-renew; cert-manager handles this automatically.
