# Pick the base image with OS (ubuntu or debian) and VERSION (release tag).
# Railway passes matching service variables in as build arguments.
ARG OS=ubuntu
ARG VERSION=24.04
FROM ${OS}:${VERSION}

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends openssh-server passwd ca-certificates curl python3 \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /run/sshd

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# Railway injects PORT; SSH listens on it so the TCP proxy can reach us.
EXPOSE 2222

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
