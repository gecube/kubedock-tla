#!/bin/sh
# Run TLC on one config: ./run.sh cfg/NAME.cfg [extra TLC options]
# Uses a local java if there is one, otherwise the eclipse-temurin image.
set -eu
cd "$(dirname "$0")"
cfg="${1:?config path}"; shift
tools="${TLA_TOOLS_DIR:-$HOME/.cache/tla-tools}"
name=$(basename "$cfg" .cfg)
opts="-workers 1 -metadir /tmp/tlc-states/$name $*"
if java -version >/dev/null 2>&1; then
  exec java -XX:+UseParallelGC -cp "$tools/tla2tools.jar" tlc2.TLC $opts \
    -config "$cfg" "${MODULE:-KubedockContainer}.tla"
fi
exec docker run --rm -v "$PWD":/spec:ro -v "$tools":/tools:ro -w /tmp \
  eclipse-temurin:21-jre java -XX:+UseParallelGC -cp /tools/tla2tools.jar tlc2.TLC $opts \
  -config "/spec/$cfg" "/spec/${MODULE:-KubedockContainer}.tla"
