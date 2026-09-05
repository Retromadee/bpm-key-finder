#!/usr/bin/env bash
set -euo pipefail
cd /Users/retro/bpmkey

# Use the system python3 that has rumps/librosa installed.
PY=/usr/bin/python3

# Unbuffered + log to files so we can inspect even if the app runs forever.
$PY -u App.py > /tmp/bpmkey_out.log 2> /tmp/bpmkey_err.log &
APP_PID=$!

echo "launched pid=$APP_PID"
sleep 5

if kill -0 "$APP_PID" 2>/dev/null; then
  echo "APP STILL ALIVE after 5s"
  kill "$APP_PID" 2>/dev/null || true
  echo "(killed)"
else
  wait "$APP_PID" 2>/dev/null || true
  echo "APP EXITED early"
fi

echo "=== stdout ==="
cat /tmp/bpmkey_out.log || true
echo "=== stderr ==="
cat /tmp/bpmkey_err.log || true
echo "=== icon ==="
ls -la /tmp/bpmkey_icon.png 2>/dev/null || echo "no icon file in /tmp"
