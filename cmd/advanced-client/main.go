package main

import (
    "context"
    "flag"
    "fmt"
    "log"
    "sync"
    "sync/atomic"
    "time"

    "google.golang.org/grpc"
    "google.golang.org/grpc/credentials/insecure"
    "google.golang.org/grpc/keepalive"
    
    pb "github.com/example/grpc-lb-test/proto"
)

func main() {
    var (
        target = flag.String("target", "localhost:50051", "gRPC server address")
        requests = flag.Int("requests", 100, "Number of requests to send")
        clients = flag.Int("clients", 1, "Number of concurrent clients")
        connections = flag.Int("connections", 1, "Number of gRPC connections")
        duration = flag.Duration("duration", 0, "Test duration (0 for count-based)")
        rps = flag.Int("rps", 0, "Requests per second (0 for no limit)")
    )
    flag.Parse()
    
    fmt.Printf("🔧 Test Configuration:\n")
    fmt.Printf("   Target: %s\n", *target)
    fmt.Printf("   Connections: %d\n", *connections)
    fmt.Printf("   Concurrent Clients: %d\n", *clients)
    fmt.Printf("   Requests: %d\n", *requests)
    if *duration > 0 {
        fmt.Printf("   Duration: %v\n", *duration)
    }
    if *rps > 0 {
        fmt.Printf("   Rate Limit: %d req/s\n", *rps)
    }
    fmt.Println()
    
    // Create multiple connections
    var conns []*grpc.ClientConn
    for i := 0; i < *connections; i++ {
        conn, err := grpc.Dial(*target,
            grpc.WithTransportCredentials(insecure.NewCredentials()),
            grpc.WithKeepaliveParams(keepalive.ClientParameters{
                Time:                10 * time.Second,
                Timeout:             3 * time.Second,
                PermitWithoutStream: true,
            }),
        )
        if err != nil {
            log.Fatalf("Failed to connect: %v", err)
        }
        defer conn.Close()
        conns = append(conns, conn)
    }
    
    // Run the test
    stats := runLoadTest(conns, *clients, *requests, *duration, *rps)
    
    // Print results
    printDetailedStats(stats)
}

type serverStat struct {
    mu       sync.Mutex
    count    int64
    podName  string
    podIP    string
    firstSeen time.Time
    lastSeen  time.Time
}

type testStats struct {
    servers    map[string]*serverStat
    totalReqs  int64
    failedReqs int64
    startTime  time.Time
    endTime    time.Time
    mu         sync.RWMutex
}

func runLoadTest(conns []*grpc.ClientConn, numClients, numRequests int, duration time.Duration, rps int) *testStats {
    stats := &testStats{
        servers:   make(map[string]*serverStat),
        startTime: time.Now(),
    }
    
    var wg sync.WaitGroup
    ctx, cancel := context.WithCancel(context.Background())
    defer cancel()
    
    // Rate limiter
    var rateLimiter <-chan time.Time
    if rps > 0 {
        ticker := time.NewTicker(time.Second / time.Duration(rps))
        defer ticker.Stop()
        rateLimiter = ticker.C
    }
    
    // Duration-based cancellation
    if duration > 0 {
        time.AfterFunc(duration, cancel)
    }
    
    // Launch concurrent clients
    reqPerClient := numRequests / numClients
    for i := 0; i < numClients; i++ {
        wg.Add(1)
        go func(clientID int) {
            defer wg.Done()
            
            // Round-robin through connections
            conn := conns[clientID%len(conns)]
            client := pb.NewEchoServiceClient(conn)
            
            for j := 0; j < reqPerClient || duration > 0; j++ {
                select {
                case <-ctx.Done():
                    return
                default:
                }
                
                // Rate limiting
                if rateLimiter != nil {
                    select {
                    case <-rateLimiter:
                    case <-ctx.Done():
                        return
                    }
                }
                
                // Send request
                reqCtx, reqCancel := context.WithTimeout(context.Background(), 5*time.Second)
                resp, err := client.Echo(reqCtx, &pb.EchoRequest{
                    Message: fmt.Sprintf("Client%d-Req%d", clientID, j),
                })
                reqCancel()
                
                if err != nil {
                    atomic.AddInt64(&stats.failedReqs, 1)
                    log.Printf("❌ Request failed: %v", err)
                    continue
                }
                
                atomic.AddInt64(&stats.totalReqs, 1)
                
                // Update stats
                stats.mu.Lock()
                if s, exists := stats.servers[resp.ServerId]; exists {
                    atomic.AddInt64(&s.count, 1)
                    s.lastSeen = time.Now()
                } else {
                    stats.servers[resp.ServerId] = &serverStat{
                        count:     1,
                        podName:   resp.PodName,
                        podIP:     resp.PodIp,
                        firstSeen: time.Now(),
                        lastSeen:  time.Now(),
                    }
                }
                stats.mu.Unlock()
            }
        }(i)
    }
    
    wg.Wait()
    stats.endTime = time.Now()
    return stats
}

func printDetailedStats(stats *testStats) {
    duration := stats.endTime.Sub(stats.startTime)
    
    fmt.Printf("\n📊 Detailed Load Distribution Results:\n")
    fmt.Printf("=====================================\n")
    fmt.Printf("Test Duration: %v\n", duration)
    fmt.Printf("Total Requests: %d\n", stats.totalReqs)
    fmt.Printf("Failed Requests: %d\n", stats.failedReqs)
    fmt.Printf("Requests/sec: %.2f\n", float64(stats.totalReqs)/duration.Seconds())
    fmt.Printf("\nServer Distribution:\n")
    
    var maxCount int64
    for _, stat := range stats.servers {
        if stat.count > maxCount {
            maxCount = stat.count
        }
    }
    
    for serverID, stat := range stats.servers {
        percentage := float64(stat.count) / float64(stats.totalReqs) * 100
        barLength := int(float64(stat.count) / float64(maxCount) * 40)
        
        fmt.Printf("\nServer: %s\n", serverID)
        fmt.Printf("  Pod: %s (IP: %s)\n", stat.podName, stat.podIP)
        fmt.Printf("  Requests: %d (%.1f%%)\n", stat.count, percentage)
        fmt.Printf("  First seen: %v\n", stat.firstSeen.Format("15:04:05.000"))
        fmt.Printf("  Last seen: %v\n", stat.lastSeen.Format("15:04:05.000"))
        fmt.Printf("  ")

        for i := 0; i < barLength; i++ {
            fmt.Print("█")
        }
        fmt.Println()
    }
    
    fmt.Printf("\n📈 Analysis:\n")
    fmt.Printf("Total unique servers: %d\n", len(stats.servers))
    
    // Calculate standard deviation
    avg := float64(stats.totalReqs) / float64(len(stats.servers))
    var variance float64
    for _, stat := range stats.servers {
        diff := float64(stat.count) - avg
        variance += diff * diff
    }
    variance /= float64(len(stats.servers))
    stdDev := fmt.Sprintf("%.2f", variance)
    
    fmt.Printf("Average requests per server: %.2f\n", avg)
    fmt.Printf("Standard deviation: %s\n", stdDev)
    
    if len(stats.servers) == 1 {
        fmt.Printf("\n⚠️  WARNING: All requests went to a single server!\n")
        fmt.Printf("   This indicates NO load balancing is happening.\n")
        fmt.Printf("   This is expected behavior for gRPC without Istio.\n")
    } else if len(stats.servers) >= 3 {
        fmt.Printf("\n✅ Load balancing is working correctly!\n")
        fmt.Printf("   Requests are distributed across %d servers.\n", len(stats.servers))
    }
}
