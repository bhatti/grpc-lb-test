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
	"google.golang.org/grpc/keepalive"

	pb "github.com/example/grpc-lb-test/proto"
)

type ConnectionAnalyzer struct {
	mu          sync.RWMutex
	connections map[string]*ConnectionInfo
	requests    []RequestInfo
	startTime   time.Time
}

type ConnectionInfo struct {
	ID           string
	CreatedAt    time.Time
	LastUsed     time.Time
	RequestCount int64
	State        connectivity.State
}

type RequestInfo struct {
	Timestamp    time.Time
	ServerID     string
	PodName      string
	PodIP        string
	ConnectionID string
	Latency      time.Duration
}

func NewConnectionAnalyzer() *ConnectionAnalyzer {
	return &ConnectionAnalyzer{
		connections: make(map[string]*ConnectionInfo),
		requests:    make([]RequestInfo, 0),
		startTime:   time.Now(),
	}
}

func (ca *ConnectionAnalyzer) RecordRequest(serverID, podName, podIP, connID string, latency time.Duration) {
	ca.mu.Lock()
	defer ca.mu.Unlock()

	// Update connection info
	if conn, exists := ca.connections[connID]; exists {
		conn.LastUsed = time.Now()
		conn.RequestCount++
	} else {
		ca.connections[connID] = &ConnectionInfo{
			ID:           connID,
			CreatedAt:    time.Now(),
			LastUsed:     time.Now(),
			RequestCount: 1,
		}
	}

	// Record request
	ca.requests = append(ca.requests, RequestInfo{
		Timestamp:    time.Now(),
		ServerID:     serverID,
		PodName:      podName,
		PodIP:        podIP,
		ConnectionID: connID,
		Latency:      latency,
	})
}

func (ca *ConnectionAnalyzer) PrintAnalysis() {
	ca.mu.RLock()
	defer ca.mu.RUnlock()

	fmt.Printf("\n🔍 Connection Analysis Report\n")
	fmt.Printf("════════════════════════════════════════\n")
	fmt.Printf("Test Duration: %v\n", time.Since(ca.startTime))
	fmt.Printf("Total Requests: %d\n", len(ca.requests))
	fmt.Printf("Unique Connections: %d\n", len(ca.connections))

	// Server distribution
	serverStats := make(map[string]int)
	for _, req := range ca.requests {
		serverStats[req.PodName]++
	}

	fmt.Printf("\n📊 Server Distribution:\n")
	for pod, count := range serverStats {
		percentage := float64(count) / float64(len(ca.requests)) * 100
		fmt.Printf("  %s: %d requests (%.1f%%)\n", pod, count, percentage)
	}

	// Connection utilization
	fmt.Printf("\n🔗 Connection Utilization:\n")
	for _, conn := range ca.connections {
		fmt.Printf("  Conn %s: %d requests, lifetime: %v\n",
			conn.ID, conn.RequestCount, time.Since(conn.CreatedAt))
	}

	// Load balancing assessment
	uniqueServers := len(serverStats)
	if uniqueServers == 1 {
		fmt.Printf("\n❌ NO LOAD BALANCING: All requests to single server\n")
	} else if uniqueServers >= 3 {
		fmt.Printf("\n✅ GOOD LOAD BALANCING: Distributed across %d servers\n", uniqueServers)
	} else {
		fmt.Printf("\n⚠️  PARTIAL LOAD BALANCING: Using %d servers\n", uniqueServers)
	}

	// Connection reuse pattern
	totalConnections := int64(len(ca.connections))
	totalRequests := int64(len(ca.requests))
	reuseRatio := float64(totalRequests) / float64(totalConnections)

	fmt.Printf("\n🔄 Connection Reuse Analysis:\n")
	fmt.Printf("  Average requests per connection: %.2f\n", reuseRatio)
	if reuseRatio > 10 {
		fmt.Printf("  ✅ High connection reuse (efficient)\n")
	} else if reuseRatio < 2 {
		fmt.Printf("  ⚠️  Low connection reuse (many short connections)\n")
	} else {
		fmt.Printf("  📊 Moderate connection reuse\n")
	}
}

func testConnectionBehavior(target string, requests int, forceNewConnections bool) {
	fmt.Printf("\n🧪 Testing Connection Behavior\n")
	fmt.Printf("Target: %s\n", target)
	fmt.Printf("Requests: %d\n", requests)
	fmt.Printf("Force new connections: %v\n", forceNewConnections)
	fmt.Printf("─────────────────────────────────────────\n")

	analyzer := NewConnectionAnalyzer()

	// Connection pool management
	var connections []*grpc.ClientConn
	defer func() {
		for _, conn := range connections {
			conn.Close()
		}
	}()

	for i := 0; i < requests; i++ {
		var conn *grpc.ClientConn
		var err error
		connID := ""

		if forceNewConnections || len(connections) == 0 {
			// Create new connection
			conn, err = grpc.Dial(target,
				grpc.WithTransportCredentials(insecure.NewCredentials()),
				grpc.WithKeepaliveParams(keepalive.ClientParameters{
					Time:                30 * time.Second,
					Timeout:             5 * time.Second,
					PermitWithoutStream: true,
				}),
			)
			if err != nil {
				log.Printf("Failed to create connection: %v", err)
				continue
			}

			connections = append(connections, conn)
			connID = fmt.Sprintf("conn-%d", len(connections))

			fmt.Printf("📡 Created new connection %s\n", connID)
		} else {
			// Reuse existing connection
			conn = connections[i%len(connections)]
			connID = fmt.Sprintf("conn-%d", (i%len(connections))+1)
		}

		// Make request
		client := pb.NewEchoServiceClient(conn)
		start := time.Now()

		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		resp, err := client.Echo(ctx, &pb.EchoRequest{
			Message: fmt.Sprintf("Request %d (conn: %s)", i+1, connID),
		})
		cancel()

		latency := time.Since(start)

		if err != nil {
			log.Printf("Request %d failed: %v", i+1, err)
			continue
		}

		analyzer.RecordRequest(resp.ServerId, resp.PodName, resp.PodIp, connID, latency)

		if i < 10 || i%10 == 0 {
			fmt.Printf("📤 Request %d -> %s (%s) via %s [%v]\n",
				i+1, resp.PodName, resp.PodIp, connID, latency)
		}

		// Connection state monitoring
		if i%20 == 0 {
			state := conn.GetState()
			fmt.Printf("🔍 Connection %s state: %v\n", connID, state)
		}

		time.Sleep(100 * time.Millisecond)
	}

	analyzer.PrintAnalysis()
}

func main() {
	var (
		target       = flag.String("target", "localhost:50051", "gRPC server address")
		requests     = flag.Int("requests", 50, "Number of requests to send")
		forceNew     = flag.Bool("force-new-connections", false, "Force new connection for each request")
		testMultiple = flag.Bool("test-scenarios", false, "Test multiple connection scenarios")
	)
	flag.Parse()

	if *testMultiple {
		fmt.Printf("🚀 Running Multiple Connection Test Scenarios\n")
		fmt.Printf("═══════════════════════════════════════════════\n")

		// Scenario 1: Single persistent connection (default gRPC behavior)
		fmt.Printf("\n📋 Scenario 1: Single Persistent Connection\n")
		testConnectionBehavior(*target, *requests, false)

		// Scenario 2: Force new connections (simulates some load balancing)
		fmt.Printf("\n📋 Scenario 2: Multiple Connections\n")
		testConnectionBehavior(*target, *requests, true)

	} else {
		testConnectionBehavior(*target, *requests, *forceNew)
	}

	fmt.Printf("\n✅ Connection analysis complete!\n")
}
