#!/bin/sh
# Container entry point for looma-web (Dockerfile: CMD /bin/launch.sh).
export HF_HOME=/tmp/.cache/hf

# Piper TTS sidecar: looma-TTS.php calls it on 127.0.0.1:5002.
# Restart it if it stops, so a Piper crash does not end TTS until the next container restart.
(
    while true; do
        python3 /usr/local/var/www/Looma/piper_server.py
        echo "launch.sh: piper_server.py stopped (exit $?), restart in 5 s" >&2
        sleep 5
    done
) &

exec apachectl -D FOREGROUND
