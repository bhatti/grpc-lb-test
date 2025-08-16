package main

import (
    "context"
    "flag"
    "fmt"
    "log"
    "sync"
    "time"

    "google.golang.org/grpc"
    "google.golang.org/grpc/credentials/insecure"
    
    pb "github.com/example/grpc-lb-test/proto"
)

type serverStats struct {
    count int
    podName string
    podIP string
}

func main() {
    var (
        target = flag.String("target", "localhost:50051", "gRPC server address")
        requests = flag.Int("requests", 100, "Number of requests to send")
        streaming = flag.Bool("streaming", false, "Use streaming RPC")
        interval = flag.Duration("interval", 100*time.Millisecond, "Interval between requests")
    )
    flag.Parse()
    
    // Create connection with no load balancing policy (default behavior)
    conn, err := grpc.Dial(*target, 
        grpc.WithTransportCredentials(insecure.NewCredentials()),
        grpc.WithBlock(),
        grpc.WithTimeout(5*time.Second),
    )
    if err != nil {
        log.Fatalf("Failed to connect: %v", err)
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
    
    fmt.Printf("\n🔄 Sending %d unary requests to test load balancing...\n\n", numRequests)
    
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
        
        fmt.Printf("✅ Request %d -> Server: %s (Pod: %s, IP: %s)\n", 
            i+1, resp.ServerId, resp.PodName, resp.PodIp)
        
        time.Sleep(interval)
    }
    
    printStats(stats, numRequests)
}

func testStreaming(client pb.EchoServiceClient, numRequests int) {
    fmt.Printf("\n🔄 Testing streaming RPC with %d messages...\n\n", numRequests)
    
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
        
        fmt.Printf("✅ Response -> Server: %s (Pod: %s, IP: %s)\n", 
            resp.ServerId, resp.PodName, resp.PodIp)
    }
    
    printStats(stats, numRequests)
}

func printStats(stats map[string]*serverStats, total int) {
    fmt.Printf("\n📊 Load Distribution Results:\n")
    fmt.Printf("================================\n")
    
    for serverID, stat := range stats {
        percentage := float64(stat.count) / float64(total) * 100
        fmt.Printf("Server: %s\n", serverID)
        fmt.Printf("  Pod: %s (IP: %s)\n", stat.podName, stat.podIP)
        fmt.Printf("  Requests: %d (%.1f%%)\n", stat.count, percentage)
        fmt.Printf("  %s\n", generateBar(int(percentage/5)))
    }
    
    fmt.Printf("\n🎯 Total servers hit: %d\n", len(stats))
    
    if len(stats) == 1 {
        fmt.Printf("⚠️  WARNING: All requests went to a single server!\n")
        fmt.Printf("   This indicates NO load balancing is happening.\n")
    }
}

func generateBar(length int) string {
    bar := ""
    for i := 0; i < length; i++ {
        bar += "█"
    }
    return bar
}
