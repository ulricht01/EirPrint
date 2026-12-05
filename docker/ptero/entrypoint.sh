#!/bin/bash
set -e

cd /home/container

if [ ! -f /home/container/docker/start.sh ] && [ -n "${GIT_REPO:-}" ]; then
    echo "Cloning ${GIT_REPO} into /home/container..."
    rm -rf /home/container/* /home/container/.[!.]* 2>/dev/null || true
    git clone --depth 1 "${GIT_REPO}" /home/container
fi

MODIFIED_STARTUP=$(echo "${STARTUP:-bash /home/container/docker/start.sh}" | sed -e 's/{{/${/g' -e 's/}}/}/g')
echo ":/home/container$ ${MODIFIED_STARTUP}"
exec /bin/bash -c "${MODIFIED_STARTUP}"
