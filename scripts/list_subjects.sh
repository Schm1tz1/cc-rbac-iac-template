#!/usr/bin/env bash

if [[ $# -ne 1 ]];
then
    echo -e "Invalid arguments provided!\nUsage: $0 <cluster>"
    exit 1;
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/$1.env"

curl --fail --silent --request GET \
  --url ${SR_API_URL}/subjects \
  --user ${SR_API_KEY}:${SR_API_SECRET} | jq -r '.[]' | tee "${SCRIPT_DIR}/subjects.txt"
