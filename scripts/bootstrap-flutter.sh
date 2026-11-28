#!/usr/bin/env bash
# Keep CI, local builds, and the F-Droid recipe on the same SDK revision.
set -euo pipefail
cd "$(dirname "$0")/.."
version=3.50.1
revision=ae9b586f34a8443573f82ef57c3bf914a908cbf7
if [[ ! -e .flutter ]]; then
  git clone --depth 1 --branch "$version" https://github.com/flutter/flutter.git .flutter
fi
if [[ "$(git -C .flutter rev-parse HEAD)" != "$revision" ]] || [[ ! -x .flutter/bin/flutter ]]; then
  echo "Expected Flutter $version ($revision) at .flutter; move any existing SDK aside and retry." >&2
  exit 1
fi
