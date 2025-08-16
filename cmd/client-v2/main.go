package main

import (
    "context"
    "flag"
    "fmt"
    "log"
    "sync"
    "time"

    "google.golang.org/grpc"
    "google.golang.org/grpc/connectivity"
    "google.golang.org/grpc/credentials/insecure"
    "google.golang.org/grpc/resolver"
    
    pb "github.com/example/grpc-lb-test/proto"
)

func init() {
    // Register a custom resolver for testing multiple endpoints
    resolver.Register(&multiResolver{})
}

type multiResolver struct{}

func (*multiResolver) Build(target resolver.Target, cc resolver.ClientConn, opts resolver.BuildOptions) (resolver.Resolver, error) {
    r := &staticResolver{
        target: target,
        cc:     cc,
    }
    r.ResolveNow(resolver.ResolveNowOptions{})
    return r, nil
}

func (*multiResolver) Scheme() string { return "multi" }

type staticResolver struct {
    target resolver.Target
    cc     resolver.ClientConn
}

func (r *staticResolver) ResolveNow(resolver.ResolveNowOptions) {
    // For demonstration: provide multiple endpoints
    // In real Kubernetes, DNS would resolve to multiple pod IPs
    addrs := []resolver.Address{
        {Addr: "localhost:50051"},
        {Addr: "localhost:50052"},
        {Addr: "localhost:50053"},
        {Addr: "localhost:50054"},
        {Addr: "localhost:50055"},
    }
    r.cc.UpdateState(resolver.State{Addresses: addrs})
}

func (r *staticResolver) Close() {}

type serverStats struct {
    count int
    podName string
    podIP string
}

func main() {
    var (
        target = flag.String("target", "localhost:50051", "gRPC server address")
        requests = flag.Int("requests", 100, "Number of requests to send")
        useNewAPI = flag.Bool("new-api", false, "Use grpc.NewClient instead of grpc.Dial")
        useRoundRobin = flag.Bool("round-robin", true, "Use round-robin load balancing")
        useMultiEndpoint = flag.Bool("multi-endpoint", false, "Use multiple endpoints (requires custom resolver)")
        streaming = flag.Bool("streaming", false, "Use streaming RPC")
        interval = flag.Duration("interval", 100*time.Millisecond, "Interval between requests")
    )
    flag.Parse()
    
    fmt.Printf("\n🔧 Configuration:\n")
    fmt.Printf("   Target: %s\n", *target)
    fmt.Printf("   API: %s\n", map[bool]string{true: "grpc.NewClient", false: "grpc.Dial"}[*useNewAPI])
    fmt.Printf("   Load Balancing: %s\n", map[bool]string{true: "round-robin", false: "pick_first (default)"}[*useRoundRobin])
    fmt.Printf("   Multi-endpoint: %v\n", *useMultiEndpoint)
    fmt.Printf("   Requests: %d\n\n", *requests)
    
    var conn *grpc.ClientConn
    var err error
    
    // Prepare dial options
    opts := []grpc.DialOption{
        grpc.WithTransportCredentials(insecure.NewCredentials()),
    }
    
    // Add load balancing configuration
    if *useRoundRobin {
        opts = append(opts, grpc.WithDefaultServiceConfig(`{"loadBalancingPolicy":"round_robin"}`))
    }
    
    // Use multi-endpoint resolver if requested
    targetAddr := *target
    if *useMultiEndpoint {
        targetAddr = "multi:///test"
        fmt.Printf("📍 Using multi-endpoint resolver\n\n")
    }
    
    if *useNewAPI {
        // Use the new grpc.NewClient API (non-blocking by default)
        conn, err = grpc.NewClient(targetAddr, opts...)
        if err != nil {
            log.Fatalf("Failed to create client: %v", err)
        }
        
        // Wait for connection to be ready
        ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
        defer cancel()
        
        fmt.Printf("⏳ Waiting for connection...\n")
        for {
            state := conn.GetState()
            if state == connectivity.Ready {
                break
            }
            if !conn.WaitForStateChange(ctx, state) {
                log.Fatalf("Connection failed to become ready")
            }
        }
        fmt.Printf("✅ Connection ready\n\n")
    } else {
        // Use the old grpc.Dial API (blocking)
        opts = append(opts, grpc.WithBlock())
        ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
        defer cancel()
        conn, err = grpc.DialContext(ctx, targetAddr, opts...)
        if err != nil {
            log.Fatalf("Failed to connect: %v", err)
        }
    }
    
    defer conn.Close()
    
    client := pb.NewEchoServiceClient(conn)
    
    if *streaming {
        testStreaming(client, *requests)
    } else {
        testUnary(client, *requests, *interval)
    }
}

func testUnary(client pb.EchoServiceClient, numRequests int, interval time.Duration) {
    stats := make(map[string]*serverStats)
    var mu sync.Mutex
    successCount := 0
    
    fmt.Printf("🔄 Sending %d unary requests...\n\n", numRequests)
    
    for i := 0; i < numRequests; i++ {
        ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
        
        resp, err := client.Echo(ctx, &pb.EchoRequest{
            Message: fmt.Sprintf("Request %d", i+1),
        })
        cancel()
        
        if err != nil {
            log.Printf("❌ Request %d failed: %v", i+1, err)
            continue
        }
        
        successCount++
        
        mu.Lock()
        if s, exists := stats[resp.ServerId]; exists {
            s.count++
        } else {
            stats[resp.ServerId] = &serverStats{
                count: 1,
                podName: resp.PodName,
                podIP: resp.PodIp,
            }
        }
        mu.Unlock()
        
        if i < 10 || i%10 == 0 {  // Show first 10 and then every 10th
            fmt.Printf("✅ Request %d -> Pod: %s (IP: %s)\n", 
                i+1, resp.PodName, resp.PodIp)
        }
        
        time.Sleep(interval)
    }
    
    fmt.Printf("\n✅ Successful requests: %d/%d\n", successCount, numRequests)
    printStats(stats, successCount)
}

func testStreaming(client pb.EchoServiceClient, numRequests int) {
    fmt.Printf("🔄 Testing streaming RPC with %d messages...\n\n", numRequests)
    
    stream, err := client.StreamEcho(context.Background())
    if err != nil {
        log.Fatalf("Failed to create stream: %v", err)
    }
    
    stats := make(map[string]*serverStats)
    
    // Send requests
    go func() {
        for i := 0; i < numRequests; i++ {
            if err := stream.Send(&pb.EchoRequest{
                Message: fmt.Sprintf("Stream message %d", i+1),
            }); err != nil {
                log.Printf("Failed to send: %v", err)
                return
            }
            time.Sleep(100 * time.Millisecond)
        }
        stream.CloseSend()
    }()
    
    // Receive responses
    count := 0
    for {
        resp, err := stream.Recv()
        if err != nil {
            break
        }
        
        if s, exists := stats[resp.ServerId]; exists {
            s.count++
        } else {
            stats[resp.ServerId] = &serverStats{
                count: 1,
                podName: resp.PodName,
                podIP: resp.PodIp,
            }
        }
        
        count++
        if count <= 10 || count%10 == 0 {
            fmt.Printf("✅ Response %d -> Pod: %s (IP: %s)\n", 
                count, resp.PodName, resp.PodIp)
        }
    }
    
    printStats(stats, count)
}

func printStats(stats map[string]*serverStats, total int) {
    fmt.Printf("\n📊 Load Distribution Results:\n")
    fmt.Printf("================================\n")
    
    if len(stats) == 0 {
        fmt.Printf("❌ No successful requests!\n")
        return
    }
    
    for serverID, stat := range stats {
        percentage := float64(stat.count) / float64(total) * 100
        fmt.Printf("\nServer: %s\n", serverID)
        fmt.Printf("  Pod: %s (IP: %s)\n", stat.podName, stat.podIP)
        fmt.Printf("  Requests: %d (%.1f%%)\n", stat.count, percentage)
        fmt.Printf("  ")
        
        // Draw bar
        barLength := int(percentage / 2.5) // Scale to max 40 chars
        for i := 0; i < barLength; i++ {
            fmt.Print("█")
        }
        fmt.Println()
    }
    
    fmt.Printf("\n🎯 Total unique servers: %d\n", len(stats))
    
    if len(stats) == 1 {
        fmt.Printf("\n⚠️  WARNING: All requests went to a single server!\n")
        fmt.Printf("   This indicates NO load balancing is happening.\n")
        fmt.Printf("   This is expected for gRPC without Istio or special configuration.\n")
    } else {
        fmt.Printf("\n✅ Load balancing detected across %d servers!\n", len(stats))
        
        // Calculate distribution quality
        expectedPerServer := float64(total) / float64(len(stats))
        var variance float64
        for _, stat := range stats {
            diff := float64(stat.count) - expectedPerServer
            variance += diff * diff
        }
        variance /= float64(len(stats))
        stdDev := fmt.Sprintf("%.2f", variance)
        
        fmt.Printf("   Expected requests per server: %.1f\n", expectedPerServer)
        fmt.Printf("   Distribution variance: %s\n", stdDev)
    }
}
