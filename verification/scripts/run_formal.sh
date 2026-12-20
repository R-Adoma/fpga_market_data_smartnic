#!/usr/bin/env bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
target=${1:-ethernet}
case "$target" in ingress|ethernet|ipv4) ;; *) echo "Expected ingress, ethernet or ipv4" >&2; exit 2;; esac
shift "$(( $# > 0 ? 1 : 0 ))"
cd "$root/formal/$target"
mkdir -p "$root/build/formal"
sby -f --prefix "$root/build/formal/$target" "$target.sby" "$@"
