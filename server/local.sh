#!/bin/sh
# Runs the server on this computer, or its tests, with DynamoDB Local. Nothing reaches AWS.
#
#   export DYNAMODB_LOCAL=/path/to/DynamoDBLocal.jar   # docs.aws.amazon.com, "Setting up DynamoDB local"
#   export PYTHON=/path/to/python                      # 3.14, with boto3
#   server/local.sh          # http://127.0.0.1:8080, prints what it receives
#   server/local.sh invent   # the same, with invented users to look at the page
#   server/local.sh test
set -eu
cd "$(dirname "$0")"
port=${DYNAMODB_PORT:-8123}
java -Djava.library.path="$(dirname "$DYNAMODB_LOCAL")/DynamoDBLocal_lib" -jar "$DYNAMODB_LOCAL" -inMemory -sharedDb -port "$port" >/dev/null 2>&1 &
trap 'kill $!' EXIT
trap 'exit 1' INT TERM
until curl -s -o /dev/null "http://localhost:$port"; do sleep 0.2; done
export DYNAMODB_ENDPOINT="http://localhost:$port"
if [ "${1:-}" = test ]; then "${PYTHON:-python3}" -m unittest discover -s tests; else "${PYTHON:-python3}" local.py "$@"; fi
