#!/usr/bin/env bash
# Agent Loop einschalten
STATE="$(cd "$(dirname "$0")" && pwd)/state"
mkdir -p "$STATE"
printf 'aktiviert am %s\n' "$(date)" > "$STATE/loop.enabled"
echo ""
echo "  =========================================="
echo "    Agent Loop: AN"
echo "    Ausschalten: loop-off.sh"
echo "  =========================================="
echo ""
