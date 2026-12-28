FROM node:22-bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends pulseaudio pulseaudio-utils playerctl dbus mpv mpv-mpris ffmpeg procps && rm -rf /var/lib/apt/lists/*
RUN useradd -m tester
USER tester
WORKDIR /app
