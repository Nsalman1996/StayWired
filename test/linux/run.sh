#!/bin/bash
# Checks what is really audible by recording the output and measuring each source's tone.
set -u
export PATH=/app/test/linux:$PATH XDG_RUNTIME_DIR=/tmp/run
mkdir -p -m 700 $XDG_RUNTIME_DIR
export DBUS_SESSION_BUS_ADDRESS=$(dbus-daemon --session --fork --print-address)
tone() { ffmpeg -loglevel error -y -f lavfi -i "sine=frequency=$1:duration=300" -ac 2 "$2"; }
tone 440 /tmp/phone.wav; tone 2000 /tmp/video.wav; tone 5000 /tmp/late.wav
raw() { ffmpeg -loglevel error -y -f lavfi -i "sine=frequency=$1:duration=300" -ac 1 -ar 16000 -f s16le "$2"; }
raw 1000 /tmp/caller.raw; echo 0 > /tmp/mode
pulseaudio --start --exit-idle-time=-1 2>/dev/null; sleep 1
pactl load-module module-null-sink sink_name=headset >/dev/null
pactl set-default-sink headset; pactl set-sink-volume headset 60%
failures=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$3', got '$2'"; failures=$((failures + 1)); fi; }
heard() {
  timeout 1.2 parecord -d headset.monitor --file-format=wav /tmp/out.wav
  local result=
  for pair in phone:440 video:2000 late:5000 caller:1000; do
    level=$(ffmpeg -hide_banner -i /tmp/out.wav -af "bandpass=f=${pair#*:}:width_type=h:w=50,bandpass=f=${pair#*:}:width_type=h:w=50,volumedetect" -f null - 2>&1 | sed -n 's/.*mean_volume: \(-\?[0-9]*\).*/\1/p')
    [ -n "$level" ] && [ "$level" -gt -60 ] && result="$result${pair%:*} "
  done
  echo "${result% }"
}
volume() { pactl get-sink-volume headset | grep -o '[0-9]*%' | head -1; }
cli() { node /app/bin/cli.js "$@"; }

paplay /tmp/video.wav & video=$!
cli start >/tmp/start.log 2>&1 || cat /tmp/start.log
check 'refuses phone when unplugged' "$(cli switch 2>&1)" 'Phone not connected'
touch /tmp/phone; sleep 2.5
# Early recordings are empty while the server warms up. If the app wrongly mutes the computer, this gives up and the check fails.
for _ in 1 2 3 4 5 6; do [ -n "$(heard)" ] && break; done
check 'computer mode: only the computer is heard' "$(heard)" video
mpv --really-quiet --no-video --loop --script=/usr/lib/mpv-mpris/mpris.so /tmp/late.wav >/dev/null 2>&1 & player=$!
sleep 2; check 'music player is playing' "$(playerctl status 2>&1)" Playing
check 'switch to phone' "$(cli switch 2>&1)" 'Now playing: phone'
check 'phone mode: only the phone is heard' "$(heard)" phone
check 'music player was paused' "$(playerctl status 2>&1)" Paused
check 'volume restored' "$(volume)" 60%
paplay /tmp/late.wav & late=$!; sleep 0.5
check 'app opened in phone mode stays silent' "$(heard)" phone
kill $video $late; : > /tmp/adb.log
check 'switch back' "$(cli switch 2>&1)" 'Now playing: computer'
check 'phone was paused' "$(grep -c 'dispatch pause' /tmp/adb.log)" 1
paplay /tmp/video.wav & video=$!; sleep 0.7
check 'app closed while muted is audible again' "$(heard)" video
parecord -d headset.monitor /dev/null & sleep 0.3
pactl load-module module-null-sink sink_name=x >/dev/null; pactl load-module module-remap-source master=x.monitor source_name=mic >/dev/null
parecord -d mic /tmp/mic.wav & mic=$!; sleep 0.5
check 'live microphone needs a second press' "$(cli switch 2>&1 | grep -c 'microphone is live')" 1
check 'second press goes ahead' "$(cli switch 2>&1)" 'Now playing: phone'
kill $mic
pactl load-module module-sine-source source_name=voice frequency=700 >/dev/null; pactl set-default-source voice
echo allow > /tmp/press; echo 1 > /tmp/mode; sleep 2.5
check 'call: popup offers Allow and Reject' "$(grep -c 'action=allow=Allow --action=reject=Reject Incoming' /tmp/popup.log)" 1
check 'call: Allow answers it' "$(cat /tmp/mode)" 2
check 'call: caller is heard, computer is not' "$(heard)" 'phone caller'
uplink=$(tail -c 32000 /tmp/uplink.raw | ffmpeg -hide_banner -f s16le -ar 16000 -ac 1 -i - -af 'bandpass=f=700:width_type=h:w=50,volumedetect' -f null - 2>&1 | sed -n 's/.*mean_volume: -\?\([0-9]*\).*/\1/p')
check 'call: your voice reaches the caller' "$([ -n "$uplink" ] && [ "$uplink" -lt 45 ] && echo yes || echo "no ($uplink dB)")" yes
cli call-phone; sleep 0.5; check 'call: moves to the phone' "$(heard)" phone
cli call-here; sleep 1; check 'call: moves back here' "$(heard)" 'phone caller'
check 'call: popup offers End call' "$(grep -c 'action=hangup=End call' /tmp/popup.log)" 2
echo hangup > /tmp/press-call; sleep 1.5; check 'call: End call button ends it' "$(cat /tmp/mode) $(heard)" '0 phone'
rm /tmp/press-call; : > /tmp/press; : > /tmp/popup.log; echo 1 > /tmp/mode; sleep 1.5; echo 2 > /tmp/mode; sleep 1.5
check 'call: answered on the phone, popup changes' "$(grep -o 'Incoming phone call\|You are on a call' /tmp/popup.log | paste -sd, -)" 'Incoming phone call,You are on a call'
check 'call: answered on the phone, heard here' "$(heard)" 'phone caller'
echo 0 > /tmp/mode; sleep 1; check 'call: other side hangs up' "$(heard)" phone
echo reject > /tmp/press; echo 1 > /tmp/mode; sleep 2
check 'call: Reject declines it' "$(cat /tmp/mode)" 0
cp ~/.local/state/staywired/service.log /tmp/service1.log; : > /tmp/adb.log; pkill -9 -f lib/daemon.js; sleep 1
check 'crash: phone guard pauses the phone' "$(cat /tmp/adb.log)" guard-pause
check 'crash: phone stream is ended' "$(pgrep -f 'paplay /tmp/phone.wav' | wc -l)" 0
cli start >/dev/null 2>&1; sleep 2.5
check 'restart after crash: computer is audible' "$(heard)" video
rm /tmp/phone; sleep 1
check 'unplug: phone stream is ended' "$(pgrep -f 'paplay /tmp/phone.wav' | wc -l)" 0
check 'stop' "$(cli stop 2>&1)" Stopped
sleep 0.5
check 'nothing left running' "$(pgrep -f 'lib/daemon.js|pactl subscribe|track-devices' | wc -l)" 0
check 'volume unchanged at the end' "$(volume)" 60%
[ $failures = 0 ] && echo 'All Linux checks passed' || { cat /tmp/service1.log; exit 1; }
