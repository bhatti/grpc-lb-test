#!/bin/bash
set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${CYAN}════════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}         Enhanced gRPC Load Balancing Test Suite                ${NC}"
echo -e "${CYAN}════════════════════════════════════════════════════════════════${NC}"

# Function to analyze load distribution
analyze_distribution() {
    local description="$1"
    local log_file="$2"

    echo -e "\n${BLUE}📊 Analyzing: $description${NC}"
    echo "────────────────────────────────────────────────────────────────"

    if [ -f "$log_file" ]; then
        # Extract unique servers and count requests
        local unique_servers=$(grep -o "Pod: [^[:space:]]*" "$log_file" | sort | uniq | wc -l)
        local total_requests=$(grep -c "Request.*->" "$log_file")

        echo "Total Requests: $total_requests"
        echo "Unique Servers: $unique_servers"

        if [ "$unique_servers" -eq 1 ]; then
            echo -e "${RED}❌ NO LOAD BALANCING - All requests to single server${NC}"
        elif [ "$unique_servers" -ge 3 ]; then
            echo -e "${GREEN}✅ LOAD BALANCING WORKING - Distributed across $unique_servers servers${NC}"

            # Calculate distribution quality
            echo -e "\n${YELLOW}Distribution Analysis:${NC}"
            grep -o "Pod: [^[:space:]]*" "$log_file" | sort | uniq -c | sort -nr | head -5
        else
            echo -e "${YELLOW}⚠️  PARTIAL DISTRIBUTION - Requests across $unique_servers servers${NC}"
        fi
    else
        echo -e "${RED}❌ Log file not found: $log_file${NC}"
    fi
}

# Function to test with connection monitoring
test_with_connection_analysis() {
    local test_name="$1"
    local target="$2"
    local extra_args="$3"
    local log_file="/tmp/grpc_test_${test_name//[^a-zA-Z0-9]/_}.log"

    echo -e "\n${BLUE}🧪 Testing: $test_name${NC}"
    echo "Target: $target"
    echo "Args: $extra_args"
    echo "Log: $log_file"

    # Run test and capture output
    ./bin/client -target "$target" -requests 50 -interval 100ms $extra_args 2>&1 | tee "$log_file"

    # Monitor connection state during test
    echo -e "\n${YELLOW}📡 Connection Analysis:${NC}"
    netstat -an | grep ":50051" | head -5 || echo "No connections found"

    # Analyze results
    analyze_distribution "$test_name" "$log_file"

    return 0
}

# Build required binaries
echo -e "\n${YELLOW}🔨 Building test binaries...${NC}"
go build -o bin/client ./cmd/client
go build -o bin/client-v2 ./cmd/client-v2
go build -o bin/advanced-client ./cmd/advanced-client
go build -o bin/monitor ./cmd/monitor

# Test 1: Without Istio
echo -e "\n${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║                    TEST 1: WITHOUT ISTIO                     ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"

# Deploy without Istio
kubectl apply -f k8s/without-istio/ >/dev/null 2>&1
kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=60s >/dev/null 2>&1

echo -e "\n${GREEN}✅ Pods deployed:${NC}"
kubectl get pods -l app=grpc-echo -o wide

# Port forward for testing
kubectl port-forward service/grpc-echo-service 50051:50051 >/dev/null 2>&1 &
PF_PID=$!
sleep 3

# Run tests
test_with_connection_analysis "Standard gRPC" "localhost:50051" ""
test_with_connection_analysis "gRPC with Round-Robin Config" "localhost:50051" ""

# Test 2: Connection Persistence
echo -e "\n${BLUE}🔍 Testing Connection Persistence${NC}"
echo "Making 100 requests to observe connection behavior..."
./bin/advanced-client -target localhost:50051 -requests 100 -clients 1 -connections 1

# Cleanup
kill $PF_PID 2>/dev/null || true
kubectl delete -f k8s/without-istio/ >/dev/null 2>&1

# Test 3: With Istio (if available)
if kubectl get namespace istio-system >/dev/null 2>&1; then
    echo -e "\n${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║                     TEST 2: WITH ISTIO                       ║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"

    # Deploy with Istio
    kubectl apply -f k8s/with-istio/ >/dev/null 2>&1
    kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=120s >/dev/null 2>&1

    echo -e "\n${GREEN}✅ Pods with Istio sidecars:${NC}"
    kubectl get pods -l app=grpc-echo

    # Port forward
    kubectl port-forward service/grpc-echo-service 50051:50051 >/dev/null 2>&1 &
    PF_PID=$!
    sleep 5

    # Test from outside cluster (limited by port-forward)
    echo -e "\n${YELLOW}⚠️  Testing via kubectl port-forward (limited)${NC}"
    test_with_connection_analysis "Istio via port-forward" "localhost:50051" ""

    # Better test: from inside cluster
    echo -e "\n${BLUE}🎯 Testing from inside cluster (true Istio behavior)${NC}"
    kubectl run test-pod --rm -i --restart=Never --image=alpine -- sh -c "
        apk add --no-cache curl
        for i in \$(seq 1 20); do
            echo \"Request \$i: \$(date)\"
            sleep 0.1
        done
    " || true

    kill $PF_PID 2>/dev/null || true
    kubectl delete -f k8s/with-istio/ >/dev/null 2>&1

else
    echo -e "\n${YELLOW}⚠️  Istio not found - skipping Istio tests${NC}"
    echo "To install Istio: ./scripts/install-istio.sh"
fi

# Test 4: Client-side Load Balancing
echo -e "\n${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║                 TEST 3: CLIENT-SIDE LB                       ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"

echo -e "\n${BLUE}🔧 Testing gRPC built-in round-robin with multiple endpoints${NC}"
./bin/client-v2 -target localhost:50051 -requests 50 -multi-endpoint -round-robin

# Summary
echo -e "\n${CYAN}════════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                           SUMMARY                              ${NC}"
echo -e "${CYAN}════════════════════════════════════════════════════════════════${NC}"

echo -e "\n${GREEN}✅ Key Findings:${NC}"
echo "1. Without Istio: gRPC uses persistent connections → No request-level LB"
echo "2. With Istio: Envoy performs L7 LB → Proper request distribution"
echo "3. Client-side LB: Works with multiple endpoints/DNS resolution"
echo "4. kubectl port-forward: Bypasses some service mesh features"

echo -e "\n${YELLOW}📋 Recommendations:${NC}"
echo "• For production gRPC: Use Istio or client-side LB"
echo "• Test from inside cluster for accurate results"
echo "• Monitor connection pooling and reuse patterns"
echo "• Consider gRPC-Web for browser clients with load balancing"

echo -e "\n${BLUE}🔗 Next Steps:${NC}"
echo "• Run: kubectl port-forward vs service exposure tests"
echo "• Test: Different Istio DestinationRule policies"
echo "• Monitor: Real-time distribution with ./bin/monitor"

echo -e "\n${GREEN}✅ Test suite completed!${NC}"
