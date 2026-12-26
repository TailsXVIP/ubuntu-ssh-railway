# Pick the base image with OS (ubuntu or debian) and VERSION (release tag).
# Railway passes matching service variables in as build arguments.
ARG OS=ubuntu
ARG VERSION=24.04
FROM ${OS}:${VERSION}

ENV DEBIAN_FRONTEND=noninteractive

# Install SSH + tools on Debian/Ubuntu (apt), Rocky/Oracle/Alma (dnf), or yum.
RUN set -eux; \
    if command -v apt-get >/dev/null 2>&1; then \
      apt-get update; \
      apt-get install -y --no-install-recommends openssh-server passwd ca-certificates curl python3; \
      rm -rf /var/lib/apt/lists/*; \
    elif command -v dnf >/dev/null 2>&1; then \
      dnf -y install openssh-server passwd ca-certificates python3; \
      command -v curl >/dev/null 2>&1 || dnf -y install curl; \
      dnf clean all; \
    elif command -v yum >/dev/null 2>&1; then \
      yum -y install openssh-server passwd ca-certificates python3; \
      command -v curl >/dev/null 2>&1 || yum -y install curl; \
      yum clean all; \
    else \
      echo "Unsupported base image: no apt-get, dnf or yum"; exit 1; \
    fi; \
    mkdir -p /run/sshd

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# Railway injects PORT; SSH listens on it so the TCP proxy can reach us.
EXPOSE 2222

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
