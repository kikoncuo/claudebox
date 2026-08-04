#!/bin/bash
exec /usr/local/bin/ttyd \
  -i lo \
  -p 7681 \
  -W \
  -t fontSize=15 \
  -t titleFixed=claudebox \
  -t "theme={\"background\":\"#1a1a1a\"}" \
  -t rightClickSelectsWord=false \
  tmux new -A -s claude
