#!/bin/bash
# Quick deployment script for DrawingPad on k3d

set -e

CLUSTER_NAME="${1:-k3d-public}"
IMAGE_NAME="drawingpad:latest"

echo "==== DrawingPad k3d Deployment Script ===="
echo "Cluster: $CLUSTER_NAME"
echo ""

# Step 1: Build image
echo "[1/5] Building Docker image..."
docker build -t $IMAGE_NAME -f Dockerfile .

# Step 2: Import to k3d
echo "[2/5] Importing image to k3d cluster..."
k3d image import $IMAGE_NAME -c "$CLUSTER_NAME"

# Step 3: Apply cert-manager issuer
echo "[3/5] Applying cert-manager ClusterIssuer..."
kubectl apply -f k8s-cert-manager.yaml

# Step 4: Wait for cert-manager to be ready
echo "[4/5] Waiting for cert-manager (60s)..."
sleep 2

# Step 5: Deploy application
echo "[5/5] Deploying application..."
kubectl apply -f k8s-deployment.yaml

echo ""
echo "==== Deployment Complete ===="
echo ""
echo "Checking status..."
kubectl get pods -n drawingpad
echo ""
echo "Waiting for certificate generation (this may take 1-2 minutes)..."
sleep 5
kubectl get certificate -n drawingpad

echo ""
echo "Access your application at: https://whiteboard.relics.devya.sh"
echo ""
echo "Useful commands:"
echo "  kubectl get pods -n drawingpad"
echo "  kubectl logs -n drawingpad -l app=drawingpad -f"
echo "  kubectl logs -n drawingpad -l app=drawingpad -c cpu-monitor -f"
echo "  kubectl top pods -n drawingpad"
echo "  kubectl port-forward -n drawingpad svc/drawingpad 8080:80"
echo ""
