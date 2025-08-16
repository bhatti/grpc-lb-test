package main

import (
	"context"
	"fmt"
	"log"
	"os"
	"time"

	"github.com/gizak/termui/v3"
	"github.com/gizak/termui/v3/widgets"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"

	pb "github.com/example/grpc-lb-test/proto"
)

func main() {
	if err := termui.Init(); err != nil {
		log.Fatalf("failed to initialize termui: %v", err)
	}
	defer termui.Close()

	target := "localhost:50051"
	if len(os.Args) > 1 {
		target = os.Args[1]
	}

	// Create UI widgets
	title := widgets.NewParagraph()
	title.Text = "gRPC Load Balancing Monitor"
	title.Border = false

	serverChart := widgets.NewBarChart()
	serverChart.Title = "Requests per Server"
	serverChart.BarWidth = 5

	reqRate := widgets.NewSparkline()
	reqRate.Title = "Requests/sec"
	reqRate.LineColor = termui.ColorGreen

	reqRateGroup := widgets.NewSparklineGroup(reqRate)
	reqRateGroup.Title = "Request Rate"

	logList := widgets.NewList()
	logList.Title = "Recent Requests"
	logList.Rows = []string{}

	// Layout
	grid := termui.NewGrid()
	termWidth, termHeight := termui.TerminalDimensions()
	grid.SetRect(0, 0, termWidth, termHeight)
	grid.Set(
		termui.NewRow(0.1, title),
		termui.NewRow(0.4, serverChart),
		termui.NewRow(0.2, reqRateGroup),
		termui.NewRow(0.3, logList),
	)

	// Start monitoring
	go monitorServers(target, serverChart, reqRate, reqRateGroup, logList)

	termui.Render(grid)

	// Handle events
	uiEvents := termui.PollEvents()
	for {
		select {
		case e := <-uiEvents:
			switch e.ID {
			case "q", "<C-c>":
				return
			case "<Resize>":
				payload := e.Payload.(termui.Resize)
				grid.SetRect(0, 0, payload.Width, payload.Height)
				termui.Clear()
				termui.Render(grid)
			}
		}
	}
}

func monitorServers(target string, chart *widgets.BarChart, rate *widgets.Sparkline, rateGroup *widgets.SparklineGroup, logs *widgets.List) {
	conn, err := grpc.Dial(target, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		log.Fatalf("Failed to connect: %v", err)
	}
	defer conn.Close()

	client := pb.NewEchoServiceClient(conn)

	serverStats := make(map[string]int)
	rateData := []float64{}
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()

	reqCount := 0
	lastUpdate := time.Now()

	for range ticker.C {
		ctx, cancel := context.WithTimeout(context.Background(), 1*time.Second)
		resp, err := client.Echo(ctx, &pb.EchoRequest{
			Message: fmt.Sprintf("Monitor-%d", reqCount),
		})
		cancel()

		if err != nil {
			logs.Rows = append([]string{fmt.Sprintf("Error: %v", err)}, logs.Rows...)
		} else {
			serverStats[resp.PodName]++
			reqCount++

			// Update logs
			logEntry := fmt.Sprintf("[%s] %s -> %s",
				time.Now().Format("15:04:05"),
				resp.PodName,
				resp.PodIp,
			)
			logs.Rows = append([]string{logEntry}, logs.Rows...)
			if len(logs.Rows) > 10 {
				logs.Rows = logs.Rows[:10]
			}
		}

		// Update request rate
		if time.Since(lastUpdate) >= time.Second {
			elapsed := time.Since(lastUpdate).Seconds()
			rps := float64(reqCount) / elapsed
			rateData = append(rateData, rps)
			if len(rateData) > 50 {
				rateData = rateData[1:]
			}
			rate.Data = rateData
			reqCount = 0
			lastUpdate = time.Now()
		}

		// Update bar chart
		var labels []string
		var values []float64
		total := 0
		for _, count := range serverStats {
			total += count
		}
		for server, count := range serverStats {
			labels = append(labels, server)
			values = append(values, float64(count)/float64(total)*100)
		}
		chart.Labels = labels
		chart.Data = values

		// Fixed render call - use rateGroup instead of rate.Group
		termui.Render(chart, rateGroup, logs)
	}
}
