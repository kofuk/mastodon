# syntax=docker/dockerfile:1.28
# check=skip=InvalidDefaultArgInFrom

# Reuse the upstream runtime, including FFmpeg and libvips.
# Release CI derives the upstream image from the release tag.
# MASTODON_BASE_IMAGE is required; there is deliberately no default version.
# For direct docker builds, pass --build-arg MASTODON_BASE_IMAGE=<image>.
ARG MASTODON_BASE_IMAGE
ARG BASE_REGISTRY="docker.io"
# renovate: datasource=node-version depName=node
ARG NODE_MAJOR_VERSION="26"
ARG DEBIAN_VERSION="trixie"
FROM ${BASE_REGISTRY}/node:${NODE_MAJOR_VERSION}-${DEBIAN_VERSION}-slim AS node

FROM ${MASTODON_BASE_IMAGE} AS base

USER root

# Resulting version string is vX.X.X-MASTODON_VERSION_PRERELEASE+MASTODON_VERSION_METADATA
# Example: v4.3.0-nightly.2023-11-09+pr-123456
# Overwrite existence of 'alpha.X' in version.rb [--build-arg MASTODON_VERSION_PRERELEASE="nightly.2023-11-09"]
ARG MASTODON_VERSION_PRERELEASE=""
# Append build metadata or fork information to version.rb [--build-arg MASTODON_VERSION_METADATA="pr-123456"]
ARG MASTODON_VERSION_METADATA=""
# Will be available as Mastodon::Version.source_commit
ARG SOURCE_COMMIT=""

ENV \
  MASTODON_VERSION_PRERELEASE="${MASTODON_VERSION_PRERELEASE}" \
  MASTODON_VERSION_METADATA="${MASTODON_VERSION_METADATA}" \
  SOURCE_COMMIT="${SOURCE_COMMIT}"

# Remove old application files, assets and bootsnap caches. Installed gems and
# Bundler configuration remain in /usr/local/bundle (BUNDLE_APP_CONFIG).
RUN find /opt/mastodon -mindepth 1 -maxdepth 1 -exec rm -rf {} +
COPY . /opt/mastodon/

# Reuse upstream gems and fail if this fork needs different dependencies.
RUN BUNDLE_FROZEN=true bundle check

FROM base AS precompiler

ARG TARGETPLATFORM

# Copy Node.js binaries/libraries into layer
COPY --from=node /usr/local/bin /usr/local/bin
COPY --from=node /usr/local/lib /usr/local/lib

RUN npm i -g corepack

RUN \
  --mount=type=cache,id=corepack-cache-${TARGETPLATFORM},target=/usr/local/share/.cache/corepack,sharing=locked \
  --mount=type=cache,id=yarn-cache-${TARGETPLATFORM},target=/usr/local/share/.cache/yarn,sharing=locked \
  # Install Node.js packages
  yarn workspaces focus --production @mastodon/mastodon;

RUN \
  # Use Ruby on Rails to create Mastodon assets
  SECRET_KEY_BASE_DUMMY=1 \
  bundle exec rails assets:precompile;

# Prep final Mastodon Ruby layer
FROM base AS mastodon

# Copy compiled assets to layer
COPY --from=precompiler /opt/mastodon/public/packs /opt/mastodon/public/packs
COPY --from=precompiler /opt/mastodon/public/assets /opt/mastodon/public/assets

RUN \
  # Precompile bootsnap code for faster Rails startup
  bundle exec bootsnap precompile --gemfile app/ lib/ config/;

RUN \
  # Pre-create and chown system volume to Mastodon user
  mkdir -p /opt/mastodon/public/system; \
  chown mastodon:mastodon /opt/mastodon/public/system; \
  # Set Mastodon user as owner of tmp folder
  chown -R mastodon:mastodon /opt/mastodon/tmp;

# Set the running user for resulting container
USER mastodon
