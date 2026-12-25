# Select the Ubuntu release with the VERSION variable (default 24.04).
# Railway passes a matching service variable in as a build argument.
ARG VERSION=24.04
FROM ubuntu:${VERSION}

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
