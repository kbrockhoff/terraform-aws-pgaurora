# syntax=docker/dockerfile:1
# pgaurora schema-migration runner (specs/003-schema-migrations, plan.md "Runner image contents").
# Alpine + PostgreSQL 17 client + JRE 21 + Flyway Community (no-JRE tarball) + AWS CLI v2.
# Flyway ships no Linux ARM64 bundle, so the no-JRE tarball runs on the Alpine JRE.

ARG ALPINE_IMAGE=alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

FROM ${ALPINE_IMAGE} AS flyway
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
ARG FLYWAY_VERSION=13.15.0
ARG FLYWAY_SHA256=6c16eec30fcc9b1f9f18b215d25ef6f8f58e0d1c057eae40d7196933c7480992
# Override only to fetch the same tarball from a mirror; the SHA-256 check still applies
ARG FLYWAY_URL=https://github.com/flyway/flyway/releases/download/flyway-${FLYWAY_VERSION}/flyway-commandline-${FLYWAY_VERSION}.tar.gz
# The base image is pinned by digest; Alpine drops superseded package versions, so pins would break builds
# hadolint ignore=DL3018
RUN apk add --no-cache curl \
 && curl -fsSL --retry 5 -o /tmp/flyway.tgz "${FLYWAY_URL}" \
 && echo "${FLYWAY_SHA256}  /tmp/flyway.tgz" | sha256sum -c - \
 && mkdir -p /opt \
 && tar -xzf /tmp/flyway.tgz -C /opt \
 && mv "/opt/flyway-${FLYWAY_VERSION}" /opt/flyway \
 && rm -rf /opt/flyway/jre /tmp/flyway.tgz \
 # Keep only the PostgreSQL JDBC driver and database plugin (size budget: under 300 MB compressed).
 # Other database plugins fail to load without their drivers.
 && find /opt/flyway/drivers -type f ! -name 'postgresql-*.jar' -delete \
 && find /opt/flyway/lib/flyway -name 'flyway-database-*.jar' ! -name 'flyway-database-postgresql-*.jar' -delete \
 && find /opt/flyway/drivers -mindepth 1 -type d -empty -delete
RUN curl -fsSL -o /tmp/rds-global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem \
 && grep -q "BEGIN CERTIFICATE" /tmp/rds-global-bundle.pem

FROM ${ALPINE_IMAGE}
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
# bash: the flyway launcher is a bash script. Packages unpinned as above.
# apk upgrade applies security fixes released after the base digest was published (busybox, ssl_client),
# so the Trivy scan does not wait on a new Alpine point release.
# hadolint ignore=DL3017,DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache \
      postgresql17-client \
      openjdk21-jre-headless \
      aws-cli \
      jq \
      bash \
      coreutils \
      ca-certificates \
      tar \
      gzip \
 && addgroup -g 10001 migrate \
 && adduser -D -H -u 10001 -G migrate -s /sbin/nologin migrate \
 && chown 10001:10001 /tmp \
 && chmod 0700 /tmp
COPY --from=flyway /opt/flyway /opt/flyway
COPY --from=flyway /tmp/rds-global-bundle.pem /etc/ssl/rds-global-bundle.pem
COPY migrate /usr/local/bin/migrate
COPY lib/ /usr/local/lib/migrate/
RUN chmod 0755 /usr/local/bin/migrate /opt/flyway/flyway \
 && chmod -R a+rX /usr/local/lib/migrate /opt/flyway

ENV PATH="/usr/libexec/postgresql17:/opt/flyway:${PATH}" \
    REDGATE_DISABLE_TELEMETRY=true \
    HOME=/tmp \
    TMPDIR=/tmp

USER 10001
WORKDIR /tmp
# The task mounts an empty volume at /tmp (read-only root filesystem). ECS initializes a volume declared
# here with this directory's owner and mode; without it the volume is root-owned 0755 and uid 10001
# cannot write its work files.
VOLUME ["/tmp"]
ENTRYPOINT ["/usr/local/bin/migrate"]
