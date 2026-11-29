#!/bin/zsh
cd -- "$(dirname -- "$0")" || exit 1
port=8821
print "Portrait continuity review  http://127.0.0.1:$port/"
if /usr/bin/curl -fsS --max-time 1 "http://127.0.0.1:$port/catalog.json" | /usr/bin/cmp -s - catalog.json; then
  print 'The review is already running.'
  exit 0
fi
exec /usr/bin/python3 serve.py "$PWD" --port "$port"
