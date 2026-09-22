#!/usr/bin/env bash
# Agent Loop ausschalten — das ist der Standardzustand
FLAG="$(cd "$(dirname "$0")" && pwd)/state/loop.enabled"
rm -f "$FLAG"
echo ""
echo "  =========================================="
echo "    Agent Loop: AUS  (Standard)"
echo "    Einschalten: loop-on.sh"
echo "  =========================================="
echo ""
