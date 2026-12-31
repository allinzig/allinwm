#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
failed=0
for suite in suite-lifecycle.sh suite-config.sh suite-dialogs.sh suite-shutdown.sh suite-foundation.sh suite-focus.sh suite-configure.sh suite-docks.sh suite-startup.sh suite-randr.sh suite-compositor.sh suite-scenarios.sh; do
  echo "=== $suite ==="
  if bash "$DIR/$suite"; then
    echo "=== $suite PASS ==="
  else
    code=$?
    if [ "$code" -eq 77 ]; then
      echo "=== $suite BLOCKED (skip) ==="
    else
      echo "=== $suite FAIL ($code) ==="
      failed=1
    fi
  fi
done
exit "$failed"
