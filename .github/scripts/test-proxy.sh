#!/bin/sh
# Checks that the beacon-validator proxy reaches the right container after the
# beacon-chain and validator containers are recreated and get new addresses.
#
# Usage: test-proxy.sh <mainnet|hoodi|gnosis>
set -eu

NETWORK=$1
PROXY_DIR="$(dirname "$0")/../../proxy"
NAME="nimbus-proxy-test-${NETWORK}"
SUBNET="10.231.78"
BASE_IMAGE=$(sed -n 's/^FROM //p' "${PROXY_DIR}/Dockerfile")

if [ "${NETWORK}" = "mainnet" ]; then
    DOMAIN="nimbus.dappnode"
else
    DOMAIN="nimbus-${NETWORK}.dappnode"
fi

cleanup() {
    docker rm -f "${NAME}-proxy" "${NAME}-beacon-chain" "${NAME}-validator" >/dev/null 2>&1 || true
    docker network rm "${NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Stand-in for a service: answers every request with its own name.
#   $1: service name, $2: last number of its address
start_service() {
    docker run -d --name "${NAME}-$1" --network "${NAME}" --ip "${SUBNET}.$2" --network-alias "$1.${DOMAIN}" "${BASE_IMAGE}" \
        sh -c "echo 'server { listen 3500; location / { return 200 $1; } }' >/etc/nginx/conf.d/default.conf && exec nginx -g 'daemon off;'" >/dev/null
}

# Waits until a path on the proxy is answered by the expected service.
#   $1: port and path, $2: expected service
expect() {
    answer=""
    for _ in $(seq 30); do
        answer=$(docker exec "${NAME}-proxy" wget -q -T 2 -O - "http://127.0.0.1:$1" 2>/dev/null || true)
        if [ "${answer}" = "$2" ]; then
            echo "ok: :$1 -> $2"
            return
        fi
        sleep 1
    done
    echo "FAILED: :$1 -> '${answer}', expected $2"
    docker logs --tail 20 "${NAME}-proxy"
    exit 1
}

expect_all() {
    expect "4500/eth/v1/node/version" beacon-chain
    expect "3500/eth/v1/keystores" validator
    expect "3500/eth/v1/beacon/states/head/validators/0" beacon-chain
}

cleanup
docker build -q --build-arg "NETWORK=${NETWORK}" -t "${NAME}" "${PROXY_DIR}" >/dev/null
docker network create --subnet "${SUBNET}.0/24" "${NAME}" >/dev/null

echo "# ${NETWORK}: proxy started before the services"
docker run -d --name "${NAME}-proxy" --network "${NAME}" --ip "${SUBNET}.10" "${NAME}" >/dev/null
start_service beacon-chain 20
start_service validator 21
expect_all

echo "# ${NETWORK}: services recreated on each other's address"
docker rm -f "${NAME}-beacon-chain" "${NAME}-validator" >/dev/null
start_service beacon-chain 21
start_service validator 20
expect_all

echo "# ${NETWORK}: services recreated on new addresses"
docker rm -f "${NAME}-beacon-chain" "${NAME}-validator" >/dev/null
start_service beacon-chain 30
start_service validator 31
expect_all
