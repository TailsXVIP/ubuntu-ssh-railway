FROM ubuntu:24.04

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
