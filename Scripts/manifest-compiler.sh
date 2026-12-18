#!/bin/bash
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
exec /usr/bin/swiftc -I "$root/.build/API" "$@"
