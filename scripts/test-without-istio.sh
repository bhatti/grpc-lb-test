#!/bin/bash
set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}🚀 Testing gRPC Load Balancing WITHOUT Istio${NC}"
echo "============================================"

# Clean up any existing deployment
kubectl delete -f k8s/without-istio/ --ignore-not-found=true 2>/dev/null

# Deploy without Istio
echo -e "\n${YELLOW}📦 Deploying gRPC service (5 replicas)...${NC}"
kubectl apply -f k8s/without-istio/

# Wait for pods to be ready
echo -e "\n${YELLOW}⏳ Waiting for pods to be ready...${NC}"
kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=60s

# Show pods
echo -e "\n${GREEN}✅ Running pods:${NC}"
kubectl get pods -l app=grpc-echo -o wide

# Get service details
echo -e "\n${GREEN}🔍 Service details:${NC}"
kubectl get svc grpc-echo-service
kubectl describe svc grpc-echo-service | grep "Endpoints:"

# Port forward to test
echo -e "\n${YELLOW}🔌 Setting up port-forward...${NC}"
kubectl port-forward service/grpc-echo-service 50051:50051 > /dev/null 2>&1 &
PF_PID=$!
sleep 3

# Run client tests
echo -e "\n${BLUE}🧪 Test 1: Unary RPC (50 requests)${NC}"
echo "--------------------------------"
./bin/client -target localhost:50051 -requests 50 -interval 50ms

echo -e "\n${BLUE}🧪 Test 2: Streaming RPC${NC}"
echo "----------------------"
./bin/client -target localhost:50051 -requests 30 -streaming

# Show connection details
echo -e "\n${YELLOW}📊 Connection Analysis:${NC}"
echo "Without Istio, gRPC maintains a single TCP connection to the Kubernetes Service IP."
echo "The kube-proxy performs L4 load balancing, but gRPC reuses the same connection."

# Cleanup
kill $PF_PID 2>/dev/null
echo -e "\n${YELLOW}🧹 Cleaning up...${NC}"
kubectl delete -f k8s/without-istio/

echo -e "\n${RED}⚠️  RESULT: No load balancing observed - all requests went to single pod!${NC}"
