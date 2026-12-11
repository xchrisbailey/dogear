#!/usr/bin/env bash
# Tear model tests (TearModels/): builds the host and runs every model through tear, which
# shrinks a failure and prints a replay token. Known bugs are masked with their issues.
#   scripts/tear.sh                          100 runs of each model
#   scripts/tear.sh --test downloads --runs 500
#   scripts/tear.sh --test <id> --replay <token>
# Needs Node (npx) for the tear CLI.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --package-path TearModels
args=("$@")
if [[ " $* " != *" --runs "* && " $* " != *" --replay "* ]]; then args+=(--runs 100); fi
exec npx --yes @anomaly/tear@0.3.1 test --host TearModels/.build/debug/dogear-tear "${args[@]}"
