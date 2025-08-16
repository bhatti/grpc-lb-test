package main

import (
    "context"
    "fmt"
    "log"
    "net"
    "os"
    "time"

    "google.golang.org/grpc"
    "google.golang.org/grpc/health"
    "google.golang.org/grpc/health/grpc_health_v1"
    "google.golang.org/grpc/reflection"
    
    pb "github.com/example/grpc-lb-test/proto"
)

type server struct {
    pb.UnimplementedEchoServiceServer
    serverID string
    podName  string
    podIP    string
}

func (s *server) Echo(ctx context.Context, req *pb.EchoRequest) (*pb.EchoResponse, error) {
    log.Printf("[%s] Received Echo request: %s", s.serverID, req.Message)
    
    return &pb.EchoResponse{
        Message:   fmt.Sprintf("Echo from %s: %s", s.serverID, req.Message),
        ServerId:  s.serverID,
        PodName:   s.podName,
        PodIp:     s.podIP,
        Timestamp: time.Now().Unix(),
    }, nil
}

func (s *server) StreamEcho(stream pb.EchoService_StreamEchoServer) error {
    log.Printf("[%s] Started StreamEcho", s.serverID)
    
    for {
        req, err := stream.Recv()
        if err != nil {
            return err
        }
        
        log.Printf("[%s] Received StreamEcho: %s", s.serverID, req.Message)
        
        err = stream.Send(&pb.EchoResponse{
            Message:   fmt.Sprintf("Stream echo from %s: %s", s.serverID, req.Message),
            ServerId:  s.serverID,
            PodName:   s.podName,
            PodIp:     s.podIP,
            Timestamp: time.Now().Unix(),
        })
        if err != nil {
            return err
        }
    }
}

func main() {
    port := os.Getenv("GRPC_PORT")
    if port == "" {
        port = "50051"
    }
    
    podName := os.Getenv("POD_NAME")
    if podName == "" {
        podName = "unknown"
    }
    
    podIP := os.Getenv("POD_IP")
    if podIP == "" {
        podIP = "unknown"
    }
    
    serverID := fmt.Sprintf("%s-%d", podName, time.Now().Unix())
    
    lis, err := net.Listen("tcp", ":"+port)
    if err != nil {
        log.Fatalf("failed to listen: %v", err)
    }
    
    s := grpc.NewServer()
    echoServer := &server{
        serverID: serverID,
        podName:  podName,
        podIP:    podIP,
    }
    
    pb.RegisterEchoServiceServer(s, echoServer)
    
    // Register health service
    healthServer := health.NewServer()
    grpc_health_v1.RegisterHealthServer(s, healthServer)
    healthServer.SetServingStatus("", grpc_health_v1.HealthCheckResponse_SERVING)
    
    // Register reflection service
    reflection.Register(s)
    
    log.Printf("gRPC server starting on port %s (ID: %s, Pod: %s, IP: %s)", 
        port, serverID, podName, podIP)
    
    if err := s.Serve(lis); err != nil {
        log.Fatalf("failed to serve: %v", err)
    }
}
