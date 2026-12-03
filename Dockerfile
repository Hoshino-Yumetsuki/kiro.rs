# syntax=docker/dockerfile:1

# Chef: shared toolchain + pinned cargo-chef.
FROM rust:1.100-alpine AS chef
RUN apk add --no-cache musl-dev openssl-dev openssl-libs-static perl make g++
RUN --mount=type=cache,id=cargo-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=cargo-git,target=/usr/local/cargo/git \
    cargo install cargo-chef --version 0.1.78 --locked
WORKDIR /app

# Planner: cargo-chef prepare needs a target, hence the src copy. recipe.json
# depends only on the manifests, so source edits keep the cook layer cached.
FROM chef AS planner
COPY Cargo.toml Cargo.lock ./
COPY build.rs ./
COPY src ./src
RUN cargo chef prepare --recipe-path recipe.json

FROM node:26-alpine AS frontend-builder
# Keep in sync with "packageManager" in admin-ui/package.json.
RUN npm install -g pnpm@12.14.0
WORKDIR /app/admin-ui
COPY admin-ui/package.json admin-ui/pnpm-lock.yaml admin-ui/.npmrc admin-ui/pnpm-workspace.yaml ./
RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store \
    pnpm install --frozen-lockfile --store-dir=/pnpm/store
COPY admin-ui ./
RUN pnpm build

FROM chef AS builder
ARG TARGETARCH

COPY --from=planner /app/recipe.json recipe.json
RUN --mount=type=cache,id=cargo-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=cargo-git,target=/usr/local/cargo/git \
    --mount=type=cache,id=cargo-target-${TARGETARCH},target=/app/target \
    cargo chef cook --release --recipe-path recipe.json

# Declared after cook: toggling it must not invalidate the dependency build
# (sensitive-logs is a local feature and pulls in no extra dependencies).
ARG ENABLE_SENSITIVE_LOGS=false

COPY Cargo.toml Cargo.lock ./
COPY build.rs ./
COPY src ./src
COPY --from=frontend-builder /app/admin-ui/dist /app/admin-ui/dist

# target/ is a cache mount, so copy the binary out within the same layer.
RUN --mount=type=cache,id=cargo-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=cargo-git,target=/usr/local/cargo/git \
    --mount=type=cache,id=cargo-target-${TARGETARCH},target=/app/target \
    if [ "$ENABLE_SENSITIVE_LOGS" = "true" ]; then \
        cargo build --release --locked --features sensitive-logs; \
    else \
        cargo build --release --locked; \
    fi \
    && cp target/release/kiro-rs /app/kiro-rs

FROM alpine:3.24

RUN apk add --no-cache ca-certificates

WORKDIR /app
COPY --from=builder /app/kiro-rs /app/kiro-rs

VOLUME ["/app/config"]

EXPOSE 8990

CMD ["./kiro-rs", "-c", "/app/config/config.json", "--credentials", "/app/config/credentials.json"]
