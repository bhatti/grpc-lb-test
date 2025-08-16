.PHONY: all proto build docker test-all test-without-istio test-with-istio test-client-lb test-performance clean

# Variables
DOCKER_IMAGE = grpc-echo-server
DOCKER_TAG = latest
GO = go

all: proto build docker

proto:
	protoc --go_out=. --go_opt=paths=source_relative \
		--go-grpc_out=. --go-grpc_opt=paths=source_relative \
		proto/echo.proto

build: proto
	@echo "Building binaries..."
	$(GO) build -o bin/server ./cmd/server
	$(GO) build -o bin/client ./cmd/client
	$(GO) build -o bin/client-v2 ./cmd/client-v2
	$(GO) build -o bin/client-lb ./cmd/client-lb
	CGO_ENABLED=0 GOOS=linux $(GO) build -o bin/linux-client ./cmd/client-v2
	$(GO) build -o bin/advanced-client ./cmd/advanced-client
	$(GO) build -o bin/monitor ./cmd/monitor
	$(GO) build -o bin/analysis ./cmd/analysis

docker:
	@echo "Building Docker image..."
	docker build -t $(DOCKER_IMAGE):$(DOCKER_TAG) .

test-all:
	./scripts/test-all.sh

test-without-istio:
	./scripts/test-without-istio.sh

test-with-istio:
	./scripts/test-with-istio.sh

test-client-lb:
	./scripts/test-client-lb.sh

test-performance:
	./scripts/benchmark.sh

clean:
	rm -rf bin/
	kubectl delete -f k8s/without-istio/ --ignore-not-found=true
	kubectl delete -f k8s/with-istio/ --ignore-not-found=true
