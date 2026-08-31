#!/usr/bin/env bash
# Static wrapper - runs whichever import-*.sh files tf_importer.sh generated for the
# environment currently checked out in this directory. Safe to re-run (imports are
# idempotent - already-imported resources just report "Resource already managed").
set -euo pipefail
dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

[[ -f "$dir/import-schema.sh" ]] && "$dir/import-schema.sh"
[[ -f "$dir/import-accounts.sh" ]] && "$dir/import-accounts.sh"
