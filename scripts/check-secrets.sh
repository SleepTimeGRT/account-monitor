#!/bin/sh
set -eu

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "Gitleaks is required. Install it with: brew install gitleaks" >&2
  exit 1
fi

repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"

case "${1:-history}" in
  staged)
    exec gitleaks git --pre-commit --staged \
      --config "$repo_root/.gitleaks.toml" \
      --redact=100 --no-banner --ignore-gitleaks-allow .
    ;;
  history)
    exec gitleaks git --log-opts='--all --full-history' \
      --config "$repo_root/.gitleaks.toml" \
      --redact=100 --no-banner --ignore-gitleaks-allow .
    ;;
  *)
    echo "Usage: scripts/check-secrets.sh [staged|history]" >&2
    exit 2
    ;;
esac
