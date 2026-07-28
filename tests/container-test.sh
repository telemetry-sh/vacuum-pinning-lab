#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
image_name="vacuum-pinning-lab-test:$$"
container_name="vacuum-pinning-lab-test-$$"

cleanup() {
  docker rm --force "$container_name" >/dev/null 2>&1 || true
  docker image rm "$image_name" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

docker build --tag "$image_name" "$repo_dir"
docker run --rm "$image_name" --json \
  | jq --exit-status \
    '.strategies[1].peak_pinned_tuples > 1900000
      and .strategies[3].final_dead_tuples == 0' >/dev/null

docker run --detach --name "$container_name" \
  --publish 127.0.0.1::8080 "$image_name" >/dev/null

attempt=0
container_status=
until [ "$container_status" = "healthy" ]; do
  container_status=$(docker inspect --format '{{.State.Health.Status}}' \
    "$container_name")
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 35 ]; then
    docker logs "$container_name"
    exit 1
  fi
  sleep 1
done

host_port=$(docker port "$container_name" 8080/tcp | sed 's/.*://')
curl --silent --fail "http://127.0.0.1:$host_port/health" \
  | grep --quiet '^ok$'
curl --silent --fail "http://127.0.0.1:$host_port/api/simulate" \
  | jq --exit-status '.diagnostic.pinned_versions_at_risk > 1900000' >/dev/null

run_user=$(docker inspect --format '{{.Config.User}}' "$container_name")
[ "$run_user" = "nobody:nobody" ]
echo "Container checks passed"
