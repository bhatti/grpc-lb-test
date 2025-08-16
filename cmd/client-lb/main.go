package main

import (
    "context"
    "flag"
    "fmt"
    "log"
    "time"
    
    "google.golang.org/grpc"
    "google.golang.org/grpc/credentials/insecure"
    _ "google.golang.org/grpc/balancer/roundrobin"
    
    pb "github.com/example/grpc-lb-test/proto"
)

func main() {
    var (
        target = flag.String("target", "grpc-echo-service:50051", "gRPC server address")
        requests = flag.Int("requests", 100, "Number of requests")
        useDNS = flag.Bool("dns", true, "Use DNS resolver with round-robin")
    )
    flag.Parse()
    
    var conn *grpc.ClientConn
    var err error
    
    if *useDNS {
        // Use DNS resolver with round-robin load balancing
        conn, err = grpc.Dial(
            "dns:///"+*target,
            grpc.WithDefaultServiceConfig(`{"loadBalancingPolicy":"round_robin"}`),
            grpc.WithTransportCredentials(insecure.NewCredentials()),
        )
    } else {
        conn, err = grpc.Dial(*target,
            grpc.WithTransportCredentials(insecure.NewCredentials()),
        )
    }
    
    if err != nil {
        log.Fatalf("Failed to connect: %v", err)
    }
    defer conn.Close()
    
    client := pb.NewEchoServiceClient(conn)
    stats := make(map[string]int)
    
    for i := 0; i < *requests; i++ {
        ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
        resp, err := client.Echo(ctx, &pb.EchoRequest{
            Message: fmt.Sprintf("Request %d", i+1),
        })
        cancel()
        
        if err != nil {
            log.Printf("Request failed: %v", err)
            continue
        }
        
        stats[resp.PodName]++
        fmt.Printf("Request %d -> Pod: %s\n", i+1, resp.PodName)
    }
    
    // Print distribution
    fmt.Println("\n📊 Load Distribution:")
    for pod, count := range stats {
        percentage := float64(count) / float64(*requests) * 100
        fmt.Printf("Pod %s: %d requests (%.1f%%)\n", pod, count, percentage)
    }
}
