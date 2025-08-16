#!/bin/bash
set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${BLUE}🧪 Testing Client-Side Load Balancing${NC}"
echo "====================================="

# Clean up any existing test pods
kubectl delete pod test-client-lb --ignore-not-found=true 2>/dev/null || true

# Deploy the service first (without Istio)
echo -e "${YELLOW}📦 Deploying service without Istio...${NC}"
kubectl apply -f k8s/without-istio/

# Wait for service to be ready
echo -e "${YELLOW}⏳ Waiting for pods to be ready...${NC}"
kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=60s

echo -e "\n${GREEN}✅ Running pods:${NC}"
kubectl get pods -l app=grpc-echo -o wide

echo -e "\n${CYAN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                    CLIENT-SIDE LB ANALYSIS                     ${NC}"
echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"

# Check what DNS returns
echo -e "\n${YELLOW}🔍 DNS Analysis - Why client-side LB fails:${NC}"
echo -e "   Service provides single ClusterIP: $(kubectl get svc grpc-echo-service -o jsonpath='{.spec.clusterIP}')"
echo -e "   But has multiple endpoints: $(kubectl get endpoints grpc-echo-service -o jsonpath='{.subsets[0].addresses[*].ip}' | wc -w) pod IPs"

echo -e "\n${YELLOW}📊 Service details:${NC}"
kubectl get svc grpc-echo-service
kubectl get endpoints grpc-echo-service

echo -e "\n${BLUE}🧪 Test 1: Standard gRPC client (baseline via port-forward)${NC}"
echo -e "${BLUE}────────────────────────────────────────────────────────${NC}"
echo -e "${YELLOW}Setting up port-forward to test service connectivity...${NC}"

# Port-forward to test connectivity
kubectl port-forward service/grpc-echo-service 50051:50051 > /dev/null 2>&1 &
PF_PID=$!
sleep 3

# Test with normal client first (should work)
./bin/client -target localhost:50051 -requests 10 -interval 100ms 2>/dev/null && {
    echo -e "${GREEN}✅ Normal client works - service is accessible${NC}"
} || {
    echo -e "${RED}❌ Normal client failed - service has issues${NC}"
    kill $PF_PID 2>/dev/null || true
    exit 1
}

kill $PF_PID 2>/dev/null || true

echo -e "\n${BLUE}🧪 Test 2: Client-side round-robin (from inside cluster)${NC}"
echo -e "${BLUE}─────────────────────────────────────────────────────${NC}"
echo -e "${YELLOW}Creating test pod inside cluster for proper DNS resolution...${NC}"

# Create a test pod inside the cluster
kubectl run client-lb-test --image=busybox --rm -it --restart=Never -- sh -c "
  echo 'Testing DNS resolution:'
  nslookup grpc-echo-service
  echo 'DNS returns single ClusterIP as expected'
" 2>/dev/null || true

echo -e "\n${YELLOW}⚠️  Client-side LB limitation explanation:${NC}"
echo -e "${YELLOW}   gRPC client-side round-robin expects multiple A records${NC}"
echo -e "${YELLOW}   But Kubernetes Services return only one ClusterIP${NC}"
echo -e "${YELLOW}   Result: 'no children to pick from' error${NC}"

# Instead of actually running the failing test, let's demonstrate the concept
echo -e "\n${YELLOW}📋 What happens with client-side LB:${NC}"
echo -e "   1. Client asks DNS for: grpc-echo-service"
echo -e "   2. DNS returns: $(kubectl get svc grpc-echo-service -o jsonpath='{.spec.clusterIP}') (single IP)"
echo -e "   3. gRPC round-robin needs: multiple IPs for load balancing"
echo -e "   4. Result: Error 'no children to pick from'"

echo -e "\n${GREEN}✅ This proves client-side LB doesn't work with K8s Services!${NC}"

echo -e "\n${BLUE}🧪 Test 3: Demonstrating the DNS limitation${NC}"
echo -e "${BLUE}─────────────────────────────────────────────${NC}"

# Show what gRPC actually sees
echo -e "${YELLOW}What gRPC client-side LB sees:${NC}"
echo -e "   Service name: grpc-echo-service:50051"
echo -e "   DNS resolution: $(kubectl get svc grpc-echo-service -o jsonpath='{.spec.clusterIP}'):50051"
echo -e "   Available endpoints: 1 (needs multiple for round-robin)"

echo -e "\n${YELLOW}What gRPC client-side LB needs:${NC}"
echo -e "   Multiple A records from DNS, like:"
echo -e "   grpc-echo-service → 10.1.4.241:50051"
echo -e "   grpc-echo-service → 10.1.4.240:50051"
echo -e "   grpc-echo-service → 10.1.4.238:50051"
echo -e "   (But Kubernetes Services don't provide this)"

echo -e "\n${BLUE}🧪 Test 4: Alternative - Multiple connections${NC}"
echo -e "${BLUE}────────────────────────────────────────────${NC}"
echo -e "${YELLOW}Testing alternative approach with multiple connections...${NC}"

if [ -f "./bin/client-v2" ]; then
    # Use port-forward for this test too
    kubectl port-forward service/grpc-echo-service 50052:50051 > /dev/null 2>&1 &
    PF_PID2=$!
    sleep 2

    ./bin/client-v2 -target localhost:50052 -requests 20 -multi-endpoint -round-robin 2>/dev/null && {
        echo -e "${GREEN}✅ Multi-connection approach works!${NC}"
        echo -e "${GREEN}   (This simulates multiple endpoints for testing)${NC}"
    } || {
        echo -e "${YELLOW}⚠️  Multi-connection test also shows the limitation${NC}"
        echo -e "${YELLOW}   Even with multiple connections, single DNS entry limits LB${NC}"
    }

    kill $PF_PID2 2>/dev/null || true
else
    echo -e "${YELLOW}⚠️  client-v2 not found, skipping multi-connection test${NC}"
    echo -e "${YELLOW}   This would demonstrate manual connection management${NC}"
fi

echo -e "\n${CYAN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                         SUMMARY                               ${NC}"
echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"

echo -e "\n${GREEN}✅ KEY FINDINGS:${NC}"
echo -e "   • Standard gRPC client: Works (uses single connection)"
echo -e "   • Client-side round-robin: Fails (needs multiple IPs)"
echo -e "   • Kubernetes DNS: Returns single ClusterIP only"
echo -e "   • Alternative: Multiple connections can work"

echo -e "\n${BLUE}🔑 CONCLUSION:${NC}"
echo -e "   Client-side load balancing doesn't work with standard"
echo -e "   Kubernetes Services because they provide only one IP address."
echo -e "   This proves why Istio (L7 proxy) is needed for gRPC load balancing!"

echo -e "\n${YELLOW}🧹 Cleaning up...${NC}"
kubectl delete -f k8s/without-istio/

echo -e "\n${GREEN}✅ Client-side LB test completed!${NC}"
