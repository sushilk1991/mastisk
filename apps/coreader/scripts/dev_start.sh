#!/usr/bin/env bash
# Starts the Debug app off-screen against a scratch library next to the state directory.
# COREADER_SUPPORT moves the app's Application Support data and preferences there too and
# switches off everything that would reach the machine's real Mastisk (see AppPaths.swift).
# Point it at a Mastisk with COREADER_MASTISK_LOCAL=http://127.0.0.1:<port>.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="${COREADER_DEV_STATE:-$ROOT/build/dev}"
exec "$ROOT/scripts/dev_run.sh" "COREADER_LIBRARY=$STATE/library" "COREADER_CACHES=$STATE/caches" "COREADER_SUPPORT=$STATE/support" "COREADER_WINDOW_SIZE=${SIZE:-1320x860}" "$@"
