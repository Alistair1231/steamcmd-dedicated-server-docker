FROM steamcmd/steamcmd:ubuntu-26

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
  apt-get install -y --no-install-recommends \
  curl \
  gosu \
  jq \
  lib32gcc-s1 \
  libcurl3t64-gnutls \
  sudo \
  tzdata \
  xdg-user-dirs && \
  rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

WORKDIR /data

STOPSIGNAL SIGINT

ENTRYPOINT ["/entrypoint.sh"]
