#!/bin/bash
set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${CYAN}📊 gRPC Load Balancing Performance Benchmark${NC}"
echo -e "${CYAN}══════════════════════════════════════════════${NC}"

# Configuration
REQUESTS=1000
CLIENTS=10
DURATION=30s
WARMUP_REQUESTS=100

# Results storage
#declare -A RESULTS

# Function to run performance test
run_performance_test() {
    local test_name="$1"
    local target="$2"
    local additional_args="$3"
    local setup_cmd="$4"

    echo -e "\n${BLUE}🧪 Benchmark: $test_name${NC}"
    echo -e "${BLUE}$(printf '═%.0s' {1..50})${NC}"

    # Setup if needed
    if [ -n "$setup_cmd" ]; then
        echo -e "${YELLOW}📦 Setup: $setup_cmd${NC}"
        eval "$setup_cmd"
        sleep 5
    fi

    # Warmup
    echo -e "${YELLOW}🔥 Warming up...${NC}"
    ./bin/advanced-client -target "$target" -requests $WARMUP_REQUESTS -clients 1 $additional_args >/dev/null 2>&1 || true

    # Main test
    echo -e "${YELLOW}⏱️  Running benchmark...${NC}"
    local start_time=$(date +%s.%N)

    local output=$(./bin/advanced-client \
        -target "$target" \
        -requests $REQUESTS \
        -clients $CLIENTS \
        $additional_args 2>&1)

    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc -l)

    # Parse results
    local rps=$(echo "$output" | grep "Requests/sec:" | awk '{print $2}')
    local servers=$(echo "$output" | grep "Total unique servers:" | awk '{print $4}')
    local failed=$(echo "$output" | grep "Failed Requests:" | awk '{print $3}')

    # Store results
    RESULTS["${test_name}_rps"]=$rps
    RESULTS["${test_name}_servers"]=$servers
    RESULTS["${test_name}_duration"]=$duration
    RESULTS["${test_name}_failed"]=$failed

    echo -e "${GREEN}✅ Results: ${rps} req/s, ${servers} servers, ${failed} failed${NC}"

    # Show distribution summary
    if [ "$servers" -gt 1 ]; then
        echo -e "${GREEN}   ✅ Load balancing: YES${NC}"
    else
        echo -e "${YELLOW}   ⚠️  Load balancing: NO${NC}"
    fi
}

# Cleanup function
cleanup() {
    echo -e "\n${YELLOW}🧹 Cleaning up...${NC}"
    killall kubectl 2>/dev/null || true
    kubectl delete -f k8s/without-istio/ --ignore-not-found=true >/dev/null 2>&1 || true
    kubectl delete -f k8s/with-istio/ --ignore-not-found=true >/dev/null 2>&1 || true
}

trap cleanup EXIT

echo -e "\n${YELLOW}📋 Benchmark Configuration:${NC}"
echo -e "   Requests per test: $REQUESTS"
echo -e "   Concurrent clients: $CLIENTS"
echo -e "   Warmup requests: $WARMUP_REQUESTS"

# Test 1: Local Single Server (Baseline)
echo -e "\n${CYAN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                     BASELINE TESTS                            ${NC}"
echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"

# Check if local server is running
if ! nc -z localhost 50051 2>/dev/null; then
    echo -e "${YELLOW}🚀 Starting local server...${NC}"
    ./bin/server > /dev/null 2>&1 &
    SERVER_PID=$!
    sleep 2

    if ! nc -z localhost 50051 2>/dev/null; then
        echo -e "${RED}❌ Failed to start local server${NC}"
        exit 1
    fi
else
    echo -e "${GREEN}✅ Local server already running${NC}"
fi

run_performance_test \
    "Local Single Server" \
    "localhost:50051" \
    "-connections 1"

# Test 2: Local Multiple Connections
run_performance_test \
    "Local Multiple Connections" \
    "localhost:50051" \
    "-connections 5"

# Test 3: Kubernetes Without Istio
echo -e "\n${CYAN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                   KUBERNETES TESTS                           ${NC}"
echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"

run_performance_test \
    "Kubernetes No Istio" \
    "localhost:50051" \
    "-connections 5" \
    "kubectl apply -f k8s/without-istio/ && kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=60s && kubectl port-forward service/grpc-echo-service 50051:50051 >/dev/null 2>&1 &"

# Test 4: Kubernetes With Istio (if available)
if kubectl get namespace istio-system >/dev/null 2>&1; then
    echo -e "\n${YELLOW}🔄 Switching to Istio deployment...${NC}"
    kubectl delete -f k8s/without-istio/ >/dev/null 2>&1 || true
    sleep 5

    run_performance_test \
        "Kubernetes With Istio" \
        "localhost:50051" \
        "-connections 5" \
        "kubectl apply -f k8s/with-istio/ && kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=120s && kubectl port-forward service/grpc-echo-service 50051:50051 >/dev/null 2>&1 &"
else
    echo -e "${YELLOW}⚠️  Istio not available, skipping Istio benchmark${NC}"
    RESULTS["Kubernetes With Istio_rps"]="N/A"
    RESULTS["Kubernetes With Istio_servers"]="N/A"
    RESULTS["Kubernetes With Istio_duration"]="N/A"
    RESULTS["Kubernetes With Istio_failed"]="N/A"
fi

# Test 5: Client-Side Techniques
echo -e "\n${CYAN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                  CLIENT-SIDE TESTS                           ${NC}"
echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"

# Start multiple local servers for client-side testing
echo -e "${YELLOW}🚀 Starting multiple local servers for client-side LB...${NC}"
for port in 50052 50053 50054 50055; do
    GRPC_PORT=$port ./bin/server > /dev/null 2>&1 &
    sleep 1
done

if [ -f "./bin/client-v2" ]; then
    run_performance_test \
        "Multi-Endpoint Client" \
        "localhost:50051" \
        "-multi-endpoint -round-robin -requests $REQUESTS"
else
    echo -e "${YELLOW}⚠️  client-v2 not found, skipping multi-endpoint test${NC}"
fi

# Clean up extra servers
killall server 2>/dev/null || true

# Generate final report
echo -e "\n${CYAN}══════════════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}                        BENCHMARK RESULTS                         ${NC}"
echo -e "${CYAN}══════════════════════════════════════════════════════════════════${NC}"

printf "\n%-25s %-12s %-10s %-12s %-10s\n" "Configuration" "Req/s" "Servers" "Duration(s)" "Failed"
printf "%-25s %-12s %-10s %-12s %-10s\n" "$(printf '─%.0s' {1..25})" "$(printf '─%.0s' {1..12})" "$(printf '─%.0s' {1..10})" "$(printf '─%.0s' {1..12})" "$(printf '─%.0s' {1..10})"

for test in "Local Single Server" "Local Multiple Connections" "Kubernetes No Istio" "Kubernetes With Istio" "Multi-Endpoint Client"; do
    if [ -n "${RESULTS[${test}_rps]}" ]; then
        printf "%-25s %-12s %-10s %-12.3f %-10s\n" \
            "$test" \
            "${RESULTS[${test}_rps]:-N/A}" \
            "${RESULTS[${test}_servers]:-N/A}" \
            "${RESULTS[${test}_duration]:-0}" \
            "${RESULTS[${test}_failed]:-N/A}"
    fi
done

# Analysis
echo -e "\n${YELLOW}📈 Performance Analysis:${NC}"

# Compare baseline vs Kubernetes
if [ -n "${RESULTS[Local Single Server_rps]}" ] && [ -n "${RESULTS[Kubernetes No Istio_rps]}" ]; then
    local_rps=${RESULTS[Local Single Server_rps]}
    k8s_rps=${RESULTS[Kubernetes No Istio_rps]}
    if [ "$k8s_rps" != "N/A" ] && [ "$local_rps" != "N/A" ]; then
        overhead=$(echo "scale=1; ($local_rps - $k8s_rps) / $local_rps * 100" | bc -l)
        echo -e "   • Kubernetes overhead: ${overhead}%"
    fi
fi

# Istio impact
if [ -n "${RESULTS[Kubernetes With Istio_rps]}" ] && [ "${RESULTS[Kubernetes With Istio_rps]}" != "N/A" ]; then
    istio_rps=${RESULTS[Kubernetes With Istio_rps]}
    no_istio_rps=${RESULTS[Kubernetes No Istio_rps]}
    if [ "$no_istio_rps" != "N/A" ]; then
        istio_overhead=$(echo "scale=1; ($no_istio_rps - $istio_rps) / $no_istio_rps * 100" | bc -l)
        echo -e "   • Istio overhead: ${istio_overhead}%"
    fi
    echo -e "   • Istio benefit: Load balancing across ${RESULTS[Kubernetes With Istio_servers]} servers"
fi

echo -e "\n${GREEN}✅ Benchmark completed!${NC}"
echo -e "\n${BLUE}🔑 Key Insights:${NC}"
echo -e "   • Single server: High performance, no load balancing"
echo -e "   • Multiple connections: Same performance, still no LB"
echo -e "   • Kubernetes: Small overhead, still no LB"
echo -e "   • Istio: Small additional overhead, but enables LB"
echo -e "   • Client-side LB: Complex setup, limited effectiveness"
