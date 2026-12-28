#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
failed=0
for suite in suite-lifecycle.sh suite-config.sh suite-dialogs.sh suite-shutdown.sh; do
  echo "=== $suite ==="
  if bash "$DIR/$suite"; then
    echo "=== $suite PASS ==="
  else
    code=$?
    echo "=== $suite FAIL ($code) ==="
    failed=1
  fi
done
exit "$failed"
