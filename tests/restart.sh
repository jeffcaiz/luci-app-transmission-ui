#!/bin/sh
# Verify runtime values after regenerating settings with the stock init script.
set -eu
rpc(){
 b="$1"
 printf 'POST /transmission/rpc HTTP/1.0\r\nHost: 127.0.0.1:9091\r\nX-Transmission-Session-Id: %s\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' "$sid" "${#b}" "$b" | nc 127.0.0.1 9091
}
sid=''
sid=$(rpc '{}' | sed -n 's/^X-Transmission-Session-Id: //p' | tr -d '\r')

reply=$(rpc '{"jsonrpc":"2.0","id":1,"method":"session_get","params":{"fields":["speed_limit_down","seed_ratio_limit","seed_ratio_limited","encryption","download_dir"]}}' | tail -n1)
echo "$reply"
ucode -e 'let cfg=json(ARGV[0]).result; assert(cfg.speed_limit_down==761 && cfg.seed_ratio_limit==3.5 && cfg.seed_ratio_limited && cfg.encryption=="required" && cfg.download_dir=="/tmp/tr/downloads");' "$reply"
echo 'PASS regenerated settings and daemon restart'
