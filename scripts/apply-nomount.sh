#!/usr/bin/env bash
set -euo pipefail

KERNEL_DIR="${KERNEL_DIR:-kernel-source}"
ENABLE_NOMOUNT="${ENABLE_NOMOUNT:-false}"
NOMOUNT_REF="${NOMOUNT_REF:-v2.4.0}"

if [[ "${ENABLE_NOMOUNT}" != "true" ]]; then
  echo "NoMount disabled"
  exit 0
fi

pushd "${KERNEL_DIR}" >/dev/null
echo "Applying NoMount (${NOMOUNT_REF})..."
curl -fsSL "https://raw.githubusercontent.com/maxsteeel/nomount/${NOMOUNT_REF}/kernel/setup.sh" -o /tmp/nomount-setup.sh
bash /tmp/nomount-setup.sh "${NOMOUNT_REF}"
popd >/dev/null

echo "NoMount ${NOMOUNT_REF} integrated"
