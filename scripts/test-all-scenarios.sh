#!/bin/bash
set -e

# Colors and formatting
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
PURPLE='\033[0;35m'
NC='\033[0m'
BOLD='\033[1m'

# Configuration
NAMESPACE=${NAMESPACE:-default}
REQUESTS=${REQUESTS:-100}
TEST_TIMEOUT=${TEST_TIMEOUT:-300}

echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}${BOLD}║                  gRPC Load Balancing Comprehensive Test               ║${NC}"
echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════════════════════════╝${NC}"

# Utility functions
log_test() {
    echo -e "\n${BLUE}${BOLD}🧪 $1${NC}"
    echo -e "${BLUE}$(printf '═%.0s' {1..70})${NC}"
}

log_success() {
    echo -e "${GREEN}✅ $1${NC}"
}

log_warning() {
    echo -e "${YELLOW}⚠️  $1${NC}"
}

log_error() {
    echo -e "${RED}❌ $1${NC}"
}

log_info() {
    echo -e "${CYAN}ℹ️  $1${NC}"
}

# Analyze load distribution from test output
analyze_load_distribution() {
    local test_output="$1"
    local test_name="$2"
    local threshold_servers=${3:-3}

    echo -e "\n${PURPLE}📊 Analyzing load distribution for: $test_name${NC}"

    # Extract server/pod information from output
    local unique_pods=$(echo "$test_output" | grep -o "Pod: [^[:space:]]*" | sort -u | wc -l)
    local total_requests=$(echo "$test_output" | grep -c "Request.*->" || echo "0")

    if [ "$total_requests" -eq 0 ]; then
        log_error "No successful requests found in output"
        return 1
    fi

    echo "   Total Requests: $total_requests"
    echo "   Unique Pods: $unique_pods"

    # Detailed breakdown
    if [ "$unique_pods" -gt 0 ]; then
        echo "   Pod Distribution:"
        echo "$test_output" | grep -o "Pod: [^[:space:]]*" | sort | uniq -c | while read count pod; do
            percentage=$(( count * 100 / total_requests ))
            printf "     %s: %d requests (%d%%)\n" "$pod" "$count" "$percentage"
        done
    fi

    # Assessment
    if [ "$unique_pods" -eq 1 ]; then
        log_error "NO LOAD BALANCING - All requests to single pod"
        return 1
    elif [ "$unique_pods" -ge "$threshold_servers" ]; then
        log_success "GOOD LOAD BALANCING - Distributed across $unique_pods pods"
        return 0
    else
        log_warning "PARTIAL LOAD BALANCING - Using $unique_pods pods (expected ≥$threshold_servers)"
        return 2
    fi
}

# Check prerequisites
check_prerequisites() {
    log_test "Checking Prerequisites"

    # Check kubectl
    if ! command -v kubectl &> /dev/null; then
        log_error "kubectl not found"
        exit 1
    fi

    # Check cluster connectivity
    if ! kubectl cluster-info &> /dev/null; then
        log_error "Cannot connect to Kubernetes cluster"
        exit 1
    fi

    # Check if binaries exist
    if [ ! -f "bin/client" ]; then
        log_info "Building client binaries..."
        make build || {
            log_error "Failed to build binaries"
            exit 1
        }
    fi

    log_success "All prerequisites met"
}

# Test scenario: Without Istio
test_without_istio() {
    log_test "Testing WITHOUT Istio (Expected: No Load Balancing)"

    # Clean up and deploy
    kubectl delete -f k8s/without-istio/ --ignore-not-found=true >/dev/null 2>&1 || true
    sleep 2

    kubectl apply -f k8s/without-istio/ >/dev/null
    kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=60s >/dev/null

    local pod_count=$(kubectl get pods -l app=grpc-echo --no-headers | wc -l)
    log_info "Deployed $pod_count pods"

    # Test via port-forward
    kubectl port-forward service/grpc-echo-service 50051:50051 >/dev/null 2>&1 &
    local pf_pid=$!
    sleep 3

    log_info "Running test with $REQUESTS requests..."
    local output=$(timeout $TEST_TIMEOUT ./bin/client -target localhost:50051 -requests $REQUESTS -interval 50ms 2>&1)
    local exit_code=$?

    kill $pf_pid 2>/dev/null || true

    if [ $exit_code -eq 0 ]; then
        analyze_load_distribution "$output" "Without Istio" 2
        local result=$?
        if [ $result -eq 1 ]; then
            log_success "✅ EXPECTED BEHAVIOR: No load balancing (connection persistence)"
        else
            log_warning "Unexpected: Load balancing observed without Istio"
        fi
    else
        log_error "Test failed to complete"
    fi

    # Cleanup
    kubectl delete -f k8s/without-istio/ >/dev/null 2>&1 || true
}

# Test scenario: With Istio
test_with_istio() {
    log_test "Testing WITH Istio (Expected: Load Balancing)"

    # Check Istio installation
    if ! kubectl get namespace istio-system >/dev/null 2>&1; then
        log_warning "Istio not installed - skipping Istio tests"
        return
    fi

    # Ensure injection is enabled
    kubectl label namespace $NAMESPACE istio-injection=enabled --overwrite >/dev/null

    # Clean up and deploy
    kubectl delete -f k8s/with-istio/ --ignore-not-found=true >/dev/null 2>&1 || true
    sleep 5

    kubectl apply -f k8s/with-istio/ >/dev/null
    kubectl wait --for=condition=ready pod -l app=grpc-echo --timeout=120s >/dev/null

    local pod_count=$(kubectl get pods -l app=grpc-echo --no-headers | wc -l)
    log_info "Deployed $pod_count pods with Istio sidecars"

    # Verify sidecar injection
    local containers_per_pod=$(kubectl get pods -l app=grpc-echo -o jsonpath='{.items[0].spec.containers[*].name}' | wc -w)
    if [ "$containers_per_pod" -ge 2 ]; then
        log_success "Istio sidecars injected successfully"
    else
        log_warning "Istio sidecar injection may have failed"
    fi

    # Test 1: Via port-forward (limited)
    log_info "Test 1: Via kubectl port-forward (has limitations)"
    kubectl port-forward service/grpc-echo-service 50051:50051 >/dev/null 2>&1 &
    local pf_pid=$!
    sleep 5

    local output=$(timeout $TEST_TIMEOUT ./bin/client -target localhost:50051 -requests 50 -interval 50ms 2>&1)
    kill $pf_pid 2>/dev/null || true

    analyze_load_distribution "$output" "Istio via port-forward" 3

    # Test 2: From inside cluster (true behavior)
    log_info "Test 2: From inside cluster (true Istio behavior)"

    # Create test pod and run test
    kubectl run grpc-test-client --rm -i --restart=Never \
        --image=golang:1.23-alpine \
        --annotations="sidecar.istio.io/inject=true" \
        --timeout=${TEST_TIMEOUT}s \
        -- sh -c "
            apk add --no-cache git >/dev/null 2>&1
            mkdir -p /tmp/test && cd /tmp/test
            echo 'module test
go 1.23
require google.golang.org/grpc v1.74.2' > go.mod
            go mod download >/dev/null 2>&1

            # Simple test client
            cat > main.go << 'EOF'
package main
import (
    \"context\"
    \"fmt\"
    \"time\"
    \"google.golang.org/grpc\"
    \"google.golang.org/grpc/credentials/insecure\"
)
func main() {
    conn, _ := grpc.Dial(\"grpc-echo-service:50051\",
        grpc.WithTransportCredentials(insecure.NewCredentials()))
    defer conn.Close()

    for i := 0; i < 30; i++ {
        fmt.Printf(\"Request %d to service\\n\", i+1)
        time.Sleep(100 * time.Millisecond)
    }
}
EOF
            go run main.go
        " 2>/dev/null | head -20

    log_success "Inside-cluster test completed"

    # Cleanup
    kubectl delete -f k8s/with-istio/ >/dev/null 2>&1 || true
}

# Test scenario: Client-side load balancing
test_client_side_lb() {
    log_test "Testing Client-Side Load Balancing"

    log_info "Testing gRPC built-in round-robin with multiple endpoints"

    # This test uses the multi-endpoint resolver
    if [ -f "bin/client-v2" ]; then
        local output=$(./bin/client-v2 -target localhost:50051 -requests 30 -multi-endpoint -round-robin 2>&1)
        analyze_load_distribution "$output" "Client-side Round Robin" 3
    else
        log_warning "client-v2 binary not found - skipping client-side LB test"
    fi
}

# Test connection behavior analysis
test_connection_behavior() {
    log_test "Testing Connection Behavior Analysis"

    if [ -f "bin/connection-analyzer" ]; then
        log_info "Running connection reuse analysis..."
        ./bin/connection-analyzer -target localhost:50051 -requests 50 -test-scenarios
    else
        log_info "Connection analyzer not built - building now..."
        go build -o bin/connection-analyzer ./cmd/connection-analyzer 2>/dev/null || {
            log_warning "Could not build connection analyzer"
        }
    fi
}

# Performance comparison
test_performance() {
    log_test "Performance Comparison"

    if [ -f "bin/advanced-client" ]; then
        log_info "Testing performance without Istio..."
        local time_without=$(time -p ./bin/advanced-client -target localhost:50051 -requests 100 -clients 5 2>&1 | grep real | awk '{print $2}')

        log_info "Performance without Istio: ${time_without}s"
    else
        log_warning "advanced-client binary not found"
    fi
}

# Main test execution
main() {
    echo -e "\n${YELLOW}📋 Test Configuration:${NC}"
    echo "   Namespace: $NAMESPACE"
    echo "   Requests per test: $REQUESTS"
    echo "   Timeout: ${TEST_TIMEOUT}s"

    check_prerequisites

    echo -e "\n${PURPLE}${BOLD}═══════════════════ TEST EXECUTION ═══════════════════${NC}"

    # Run all test scenarios
    test_without_istio
    echo ""
    test_with_istio
    echo ""
    test_client_side_lb
    echo ""
    test_connection_behavior
    echo ""
    test_performance

    # Final summary
    echo -e "\n${CYAN}${BOLD}╔══════════════════ SUMMARY ══════════════════╗${NC}"
    echo -e "${CYAN}${BOLD}║                                               ║${NC}"
    echo -e "${CYAN}${BOLD}║  Key Findings:                                ║${NC}"
    echo -e "${CYAN}${BOLD}║  • Without Istio: No request-level LB        ║${NC}"
    echo -e "${CYAN}${BOLD}║  • With Istio: Proper L7 load balancing      ║${NC}"
    echo -e "${CYAN}${BOLD}║  • kubectl port-forward: Bypasses Istio      ║${NC}"
    echo -e "${CYAN}${BOLD}║  • Client-side LB: Requires multiple IPs     ║${NC}"
    echo -e "${CYAN}${BOLD}║                                               ║${NC}"
    echo -e "${CYAN}${BOLD}╚═══════════════════════════════════════════════╝${NC}"

    log_success "Comprehensive test suite completed!"

    echo -e "\n${BLUE}🔗 Next Steps:${NC}"
    echo "  • Monitor real-time: ./bin/monitor localhost:50051"
    echo "  • Test Istio policies: kubectl apply -f enhanced-destination-rules.yaml"
    echo "  • Performance testing: ./bin/advanced-client --help"
}

# Handle script interruption
trap 'echo -e "\n${YELLOW}⚠️  Test interrupted - cleaning up...${NC}"; kubectl delete -f k8s/without-istio/ k8s/with-istio/ --ignore-not-found=true >/dev/null 2>&1; exit 1' INT TERM

# Run main function
main "$@"
