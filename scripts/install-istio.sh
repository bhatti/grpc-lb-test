#!/bin/bash
set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}🚀 Installing Istio Properly${NC}"
echo "============================"

# Check if istioctl exists
if ! command -v istioctl &> /dev/null; then
    echo -e "${YELLOW}📥 Installing istioctl...${NC}"
    curl -L https://istio.io/downloadIstio | ISTIO_VERSION=1.20.0 TARGET_ARCH=x86_64 sh -
    export PATH="$PWD/istio-1.20.0/bin:$PATH"
    
    # Add to current session
    echo -e "${GREEN}✅ istioctl installed${NC}"
    echo -e "${YELLOW}Run this to add to PATH: export PATH=\"$PWD/istio-1.20.0/bin:\$PATH\"${NC}"
fi

# Check current Istio status
echo -e "\n${YELLOW}📊 Current Istio status:${NC}"
istioctl version || true

# Uninstall any broken installation
echo -e "\n${YELLOW}🧹 Cleaning up any existing Istio installation...${NC}"
istioctl uninstall --purge -y || true
kubectl delete namespace istio-system --ignore-not-found=true

# Wait for cleanup
echo -e "${YELLOW}⏳ Waiting for cleanup...${NC}"
sleep 10

# Install Istio with demo profile
echo -e "\n${YELLOW}📦 Installing Istio with demo profile...${NC}"
istioctl install --set profile=demo -y

# Wait for Istio components
echo -e "\n${YELLOW}⏳ Waiting for Istio components to be ready...${NC}"
kubectl -n istio-system rollout status deployment/istiod
kubectl -n istio-system rollout status deployment/istio-ingressgateway
kubectl -n istio-system rollout status deployment/istio-egressgateway

# Verify installation
echo -e "\n${GREEN}✅ Verifying Istio installation:${NC}"
kubectl get pods -n istio-system

# Enable injection for default namespace
echo -e "\n${YELLOW}🔧 Enabling sidecar injection for default namespace...${NC}"
kubectl label namespace default istio-injection=enabled --overwrite

# Verify
echo -e "\n${GREEN}✅ Installation complete! Verification:${NC}"
#istioctl validate
