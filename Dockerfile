# Build PgBouncer from the official upstream release tarball.
#
# The defaults below are used by a plain `docker build .`. CI overrides both
# args with values resolved from the latest upstream GitHub release and
# verifies the downloaded tarball against the release asset's SHA256 digest.
ARG PGBOUNCER_VERSION=1.26.1
ARG PGBOUNCER_SHA256=00886a2994b4844cd37110970df777772cfc42a74c400522c82fba509a3f42d9

FROM alpine:3.25 AS build

ARG PGBOUNCER_VERSION
ARG PGBOUNCER_SHA256
# Optional URL override for a mirror or a local test server serving the same
# checksummed tarball. CI leaves this empty and uses the GitHub release URL.
ARG PGBOUNCER_DOWNLOAD_URL=""

RUN apk add --no-cache \
        build-base \
        c-ares-dev \
        curl \
        libevent-dev \
        meson \
        openssl-dev \
        pkgconf \
        samurai

WORKDIR /src

RUN set -eux; \
    tag="pgbouncer_$(printf '%s' "$PGBOUNCER_VERSION" | tr '.' '_')"; \
    url="${PGBOUNCER_DOWNLOAD_URL:-https://github.com/pgbouncer/pgbouncer/releases/download/${tag}/pgbouncer-${PGBOUNCER_VERSION}.tar.gz}"; \
    curl -fsSL --retry 3 --retry-delay 2 -o pgbouncer.tar.gz "$url"; \
    printf '%s  %s\n' "$PGBOUNCER_SHA256" pgbouncer.tar.gz | sha256sum -c -; \
    mkdir pgbouncer; \
    tar -xzf pgbouncer.tar.gz -C pgbouncer --strip-components=1; \
    cd pgbouncer; \
    meson setup build \
        --prefix=/opt/pgbouncer \
        --buildtype=release \
        -Dcares=enabled \
        -Dldap=disabled \
        -Dpam=disabled \
        -Dsystemd=disabled \
        -Dopenssl=enabled; \
    meson compile -C build; \
    strip build/pgbouncer; \
    build/pgbouncer --version

FROM alpine:3.25 AS runtime

ARG PGBOUNCER_VERSION

LABEL org.opencontainers.image.title="PgBouncer" \
      org.opencontainers.image.description="PgBouncer connection pooler built from the official upstream release tarball" \
      org.opencontainers.image.licenses="ISC" \
      org.opencontainers.image.url="https://www.pgbouncer.org/" \
      org.opencontainers.image.version="${PGBOUNCER_VERSION}"

# UID/GID 70 matches the Alpine postgres user used by the pgbouncer/pgbouncer
# community image and by common Kubernetes manifests.
RUN apk add --no-cache \
        ca-certificates-bundle \
        c-ares \
        libcrypto3 \
        libevent \
        libssl3 \
 && addgroup -g 70 -S postgres \
 && adduser -u 70 -S -D -H -G postgres -h /var/lib/postgresql -s /sbin/nologin postgres \
 && mkdir -p /opt/pgbouncer/etc /etc/pgbouncer \
 && chown -R postgres:postgres /opt/pgbouncer /etc/pgbouncer

COPY --from=build /src/pgbouncer/build/pgbouncer /opt/pgbouncer/pgbouncer
COPY --from=build /src/pgbouncer/etc/pgbouncer.ini /src/pgbouncer/etc/pgbouncer-minimal.ini /src/pgbouncer/etc/userlist.txt /opt/pgbouncer/etc/
COPY --from=build /src/pgbouncer/COPYRIGHT /opt/pgbouncer/COPYRIGHT
COPY docker-entrypoint.sh /opt/pgbouncer/entrypoint.sh

RUN chmod 0755 /opt/pgbouncer/entrypoint.sh \
 && chown -R postgres:postgres /opt/pgbouncer

USER postgres
WORKDIR /opt/pgbouncer
EXPOSE 6432
ENTRYPOINT ["/opt/pgbouncer/entrypoint.sh"]
CMD ["/etc/pgbouncer/pgbouncer.ini"]
