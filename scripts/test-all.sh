#!/bin/bash
set -e

echo "🧪 Running Complete Test Suite"
echo "=============================="

# Test 1: Without Istio
echo -e "\n📍 Test 1: Standard Kubernetes (No Load Balancing Expected)"
./scripts/test-without-istio.sh

read -p "Press Enter to continue to Istio test..."

# Test 2: With Istio
echo -e "\n📍 Test 2: With Istio Service Mesh"
./scripts/test-with-istio.sh

# Test 3: Client-side load balancing
echo -e "\n📍 Test 3: Client-Side Load Balancing"
./scripts/test-client-lb.sh

echo -e "\n✅ All tests complete!"
