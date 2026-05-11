# Build stage
FROM ubuntu:22.04 as builder

WORKDIR /build

# Install build dependencies
RUN apt-get update && apt-get install -y \
    build-essential \
    cmake \
    git \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

# Copy source code
COPY DrawingPad/ ./

# Build the application
RUN mkdir -p build && cd build && \
    cmake .. && \
    make -j$(nproc)

# Runtime stage
FROM ubuntu:22.04

WORKDIR /app

# Install runtime dependencies only
RUN apt-get update && apt-get install -y \
    libstdc++6 \
    libpthread-stubs0-dev \
    curl \
    && rm -rf /var/lib/apt/lists/*

# Copy built executable from builder
COPY --from=builder /build/build/DrawingPad /app/DrawingPad
COPY --from=builder /build/res /app/res

# Create data directory
RUN mkdir -p /app/dat

# Set executable permissions
RUN chmod +x /app/DrawingPad

# Health check
HEALTHCHECK --interval=30s --timeout=10s --start-period=5s --retries=3 \
    CMD curl -f http://localhost:8080/ || exit 1

# Run the application
EXPOSE 8080
CMD ["/app/DrawingPad"]
