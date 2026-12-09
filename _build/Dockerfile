FROM steamcmd/steamcmd:latest

ARG DEBIAN_FRONTEND=noninteractive

# KF2 Server needs curl
RUN apt-get update && \
  apt-get install -y --no-install-recommends curl sudo libcurl3-gnutls gosu xdg-user-dirs curl jq tzdata lib32gcc-s1 && \
  rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh && \
  chown ubuntu:ubuntu /entrypoint.sh
  
WORKDIR /data

STOPSIGNAL SIGINT

ENTRYPOINT ["/entrypoint.sh"]