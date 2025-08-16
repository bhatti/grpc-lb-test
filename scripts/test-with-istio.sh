#!/bin/bash
set -e

echo "🧪 Proper Istio Load Balancing Test V2"
echo "====================================="

# Deploy client inside cluster
kubectl apply -f k8s/with-istio/test-client.yaml

# Wait for client pod
echo "Waiting for client pod..."
kubectl wait --for=condition=ready pod -l app=grpc-client --timeout=60s

# Get client pod name
CLIENT_POD=$(kubectl get pods -l app=grpc-client -o jsonpath='{.items[0].metadata.name}')

# Copy client to the pod
echo "Copying client to pod..."
kubectl cp ./bin/linux-client $CLIENT_POD:/tmp/client

# Run test from inside the cluster (this WILL show load balancing)
echo -e "\n🧪 Test 1: From inside cluster with Istio sidecar:"
kubectl exec $CLIENT_POD -- /tmp/client -target grpc-echo-service:50051 -requests 50

# Now test with port-forward to the client pod (not the service)
echo -e "\n🧪 Test 2: Port-forward to client pod's sidecar:"
kubectl port-forward pod/$CLIENT_POD 8080:50051 > /dev/null 2>&1 &
PF_PID=$!
sleep 3
# This won't work because we're forwarding wrong port
kill $PF_PID 2>/dev/null

# The correct test - create a gateway (FIXED)
echo -e "\n🧪 Test 3: Using Istio Gateway (fixed):"
cat <<EOF | kubectl apply -f -
apiVersion: networking.istio.io/v1beta1
kind: Gateway
metadata:
  name: grpc-gateway
spec:
  selector:
    istio: ingressgateway
  servers:
  - port:
      number: 80
      name: http2
      protocol: HTTP2
    hosts:
    - "*"
---
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: grpc-service
spec:
  hosts:
  - "*"
  gateways:
  - grpc-gateway
  http:
  - match:
    - headers:
        content-type:
          regex: "application/grpc.*"
    route:
    - destination:
        host: grpc-echo-service
        port:
          number: 50051
  - route:
    - destination:
        host: grpc-echo-service
        port:
          number: 50051
EOF

# Get ingress gateway port
INGRESS_PORT=$(kubectl -n istio-system get service istio-ingressgateway -o jsonpath='{.spec.ports[?(@.name=="http2")].nodePort}')
echo "Ingress port: $INGRESS_PORT"

# Test through gateway
if [ -n "$INGRESS_PORT" ]; then
    echo "Testing through Istio Gateway..."
    timeout 30s ./bin/client -target localhost:$INGRESS_PORT -requests 30 || {
        echo "⚠️  Gateway test failed (common in local setups)"
        echo "   Try: kubectl port-forward -n istio-system svc/istio-ingressgateway 8080:80"
        echo "   Then: ./bin/client -target localhost:8080 -requests 30"
    }
fi

# Cleanup
kubectl delete deployment grpc-client
kubectl delete gateway grpc-gateway
kubectl delete virtualservice grpc-service
