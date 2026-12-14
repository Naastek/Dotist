#!/bin/bash
set -euo pipefail
exec bash "$(cd "$(dirname "$0")" && pwd)/_bundle-app.sh" --mode qa "$@"
