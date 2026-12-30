#!/usr/bin/env bash
# ShellCheck over every script, in the same version everywhere. Needs Docker.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# -s bash: migrations are sourced, so they have no shebang
docker run --rm -v "$PWD:/mnt:ro" koalaman/shellcheck:v0.12.0 -s bash -x -S warning \
  bin/ducal boot.sh install.sh lib/*.sh install/*.sh migrations/*.sh tests/*.sh
echo "ShellCheck: no warnings"
