# Alpine armv6 (ARMv6 hard-float, musl) build for nqptp, shairport-sync and
# librespot. Run alpine/packages/build.sh, not docker build directly: it reads
# the pins and configure flags from packaging/pins.sh and passes them in.
#
# Alpine's armhf port is ARMv6, so linux/arm/v6 and the apk arch line up.
FROM --platform=linux/arm/v6 alpine AS build

# The official image usually has community enabled; make sure of it, without
# guessing the release number (edge images report an unreleased version).
RUN if ! grep -q '/community' /etc/apk/repositories; then \
      sed -n 's#/main$#/community#p' /etc/apk/repositories >> /etc/apk/repositories; \
    fi && \
    apk add --no-cache bash ca-certificates git musl-utils

ARG NQPTP_REF
ARG SHAIRPORT_REF
ARG LIBRESPOT_VERSION
ARG NQPTP_FLAGS
ARG SHAIRPORT_FLAGS

COPY build.sh /usr/local/bin/build.sh
RUN chmod 755 /usr/local/bin/build.sh && BUILD_IN_CONTAINER=1 /usr/local/bin/build.sh

# Export only the tarball, so `buildx --output type=local` writes just it.
FROM scratch
COPY --from=build /out/ /
