#!/bin/bash

echo "🔍 Verifying Load Balancer Distribution"
echo "======================================="

# Check pod distribution
echo "Current pod IPs:"
kubectl get pods -l app=grpc-echo -o wide

# Check service endpoints
echo -e "\nService endpoints:"
kubectl get endpoints grpc-echo-service

# Watch logs from all pods
echo -e "\nWatching pod logs (Ctrl+C to stop):"
kubectl logs -l app=grpc-echo -f --prefix=true --tail=0
