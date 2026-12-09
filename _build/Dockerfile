# Two targets:
#   base  -- Linux-native dedicated servers           (compose: target: base)
#   wine  -- Windows servers run under Wine + Xvfb    (compose: target: wine)
#
# The base is pinned rather than :latest because an unannounced jump to
# Ubuntu 26.04 silently removed packages this image depends on.
FROM steamcmd/steamcmd:ubuntu-26 AS base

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

# /custom-init.d holds scripts that run after the SteamCMD update and before
# the server starts -- mod installs, config patching. Empty by default.
RUN chmod +x /entrypoint.sh && \
  mkdir -p /custom-init.d

WORKDIR /data

STOPSIGNAL SIGINT

ENTRYPOINT ["/entrypoint.sh"]


FROM base AS wine

ARG DEBIAN_FRONTEND=noninteractive

# fonts-wine is explicit because wine declares no Recommends, so it is not
# pulled in automatically; without it Wine apps fail to render text.
# winbind provides NTLM, which some Windows servers expect.
RUN apt-get update && \
  apt-get install -y --no-install-recommends \
  fonts-wine \
  wine \
  winbind \
  x11-utils \
  xvfb && \
  rm -rf /var/lib/apt/lists/*

# The prefix lives on the data volume so it survives container replacement.
ENV WINEPREFIX=/data/.wine

RUN mkdir -p /data/.wine /root/.cache/fontconfig

# Ubuntu ships wineserver only in an arch-specific libdir, not on PATH, so
# "wineserver -k" fails unless it is linked. The graceful shutdown needs it.
RUN ln -s "$(find /usr/lib -name wineserver -type f -print -quit)" /usr/local/bin/wineserver && \
  wineserver --version

COPY start-wine.sh /start-wine.sh
RUN chmod +x /start-wine.sh
