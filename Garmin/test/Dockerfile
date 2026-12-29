# The libraries Garmin's simulator needs. The SDK itself is not in here: build.sh lends it to the container.
FROM ubuntu:26.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  libwebkit2gtk-4.1-0 libgtk-3-0t64 libsecret-1-0 libjpeg-turbo8 libusb-1.0-0 libsm6 libxxf86vm1 \
  xvfb xauth xdotool imagemagick x11-apps dbus fonts-dejavu-core ca-certificates procps openbox && rm -rf /var/lib/apt/lists/*
