# syntax=docker/dockerfile:1

ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=29.2.1
ARG DEBIAN_VERSION=trixie-20261218-slim
ARG RUST_VERSION=1.101.0

ARG BUILDER_IMAGE="hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="debian:${DEBIAN_VERSION}"

# Build tools are only used by the builder.
FROM node:24-slim AS node
FROM rust:${RUST_VERSION}-slim-trixie AS rust

# =============================================================================
# Stage 1: Builder — compile Elixir deps, install JS deps, build assets & release
# =============================================================================
FROM ${BUILDER_IMAGE} AS builder

ENV MIX_ENV="prod"
ENV NODE_ENV="prod"
ARG DEBIAN_FRONTEND="noninteractive"

# Make Node and corepack available
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules

RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s /usr/local/lib/node_modules/corepack/dist/corepack.js /usr/local/bin/corepack \
 && corepack enable \
 && corepack prepare pnpm@12.4.1 --activate

# Install build deps
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git curl \
  && rm -rf /var/lib/apt/lists/*

# Rustler compiles for the builder's platform. The Mix release packages
# the shared library in priv/native.
ENV CARGO_HOME=/usr/local/cargo \
    RUSTUP_HOME=/usr/local/rustup \
    PATH="/usr/local/cargo/bin:${PATH}"
COPY --from=rust /usr/local/cargo /usr/local/cargo
COPY --from=rust /usr/local/rustup /usr/local/rustup

WORKDIR /app

# For local cross-architecture builds, e.g. --build-arg ERL_FLAGS="+JMsingle true".
# Native builds and the runtime keep the VM defaults.
ARG ERL_FLAGS
RUN mix local.hex --force \
  && mix local.rebar --force

# Copy only dependency manifests (invalidates only when deps change)
COPY mix.exs mix.lock ./

# Fetch deps
RUN mix deps.get --only $MIX_ENV

# Copy compile-time config before compiling deps
RUN mkdir config
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

COPY priv priv
COPY lib lib
COPY native native
COPY assets assets

RUN --mount=type=cache,target=/root/.local/share/pnpm/store,sharing=locked \
    cd assets && pnpm install --frozen-lockfile

RUN mix assets.setup
RUN --mount=type=cache,target=/usr/local/cargo/registry,sharing=locked \
    cargo fetch --manifest-path native/yap_graph/Cargo.toml --locked && mix compile
RUN mix assets.deploy

# ── Release ──
COPY config/runtime.exs config/
COPY rel rel
RUN mix release

# =============================================================================
# Stage 2: Runner — minimal image for production
# =============================================================================
FROM ${RUNNER_IMAGE} AS runner

ENV MIX_ENV="prod"
ARG APP_VERSION="dev"
ENV APP_VERSION=${APP_VERSION}
ARG DEBIAN_FRONTEND="noninteractive"

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
  libstdc++6 openssl libncurses6 ca-certificates curl lksctp-tools tini \
  && rm -rf /var/lib/apt/lists/*

ENV LANG="C.UTF-8"
ENV LC_ALL="C.UTF-8"

WORKDIR /app
RUN chown nobody /app

COPY --from=builder --chown=nobody:root /app/_build/${MIX_ENV}/rel/yap ./
COPY .iex.exs ./bin

USER nobody

# Check the library in the actual release before CI can publish it.
# eval reads the runtime config without starting the app or using a database.
ARG ERL_FLAGS
RUN --network=none DATABASE_URL=ecto://localhost/unused SECRET_KEY_BASE="$(openssl rand -hex 64)" \
    ./bin/yap eval 'Code.ensure_loaded!(Yap.Trees.Native.NIF)'

# tini reaps zombie processes and forwards signals properly —
# important on a self-hosted VPS where Docker is PID 1
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/app/bin/migrate-and-start"]
