#!/usr/bin/env bash

if [[ $# -ne 1 ]];
then
    echo -e "Invalid arguments provided!\nUsage: $0 <cluster>"
    exit 1;
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/$1.env"

for i in $(cat "${SCRIPT_DIR}/subjects-delete.txt"); do
    echo $i...

    # Soft Delete
    echo -n '...soft delete: '
    curl --fail --silent --request DELETE --user ${SR_API_KEY}:${SR_API_SECRET} \
    --url "${SR_API_URL}/subjects/$i" && echo Ok || echo Error!

    # Hard Delete
    echo -n '...hard delete: '
    curl --fail --silent --request DELETE --user ${SR_API_KEY}:${SR_API_SECRET} \
    --url "${SR_API_URL}/subjects/$i?permanent=true" && echo Ok || echo Error!
done
