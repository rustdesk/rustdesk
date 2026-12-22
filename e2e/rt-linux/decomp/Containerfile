FROM docker.io/library/ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
    xvfb x11-utils x11-xserver-utils xdotool xclip python3 python3-protobuf protobuf-compiler python3-zstandard \
    python3-gi gir1.2-gtk-4.0 python3-pil dbus dbus-x11 libgl1-mesa-dri \
    iproute2 procps sudo psmisc ca-certificates libegl1 libgles2 >/dev/null \
 && rm -rf /var/lib/apt/lists/*
COPY rustdesk.deb /tmp/rustdesk.deb
RUN apt-get update -qq && (apt-get install -y -qq /tmp/rustdesk.deb >/dev/null || true) \
 && rm -rf /var/lib/apt/lists/* /tmp/rustdesk.deb && test -e /usr/bin/rustdesk
COPY protos /protos
RUN mkdir -p /e2e && protoc -I/protos --python_out=/e2e /protos/message.proto /protos/rendezvous.proto
COPY loginctl /usr/bin/loginctl
RUN chmod 755 /usr/bin/loginctl
