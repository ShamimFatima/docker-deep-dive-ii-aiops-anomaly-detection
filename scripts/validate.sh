#!/usr/bin/env bash
cd "$HOME/docker-deep-dive-2" || exit 1
pass=0
fail=0
API=$(docker compose ps -q api)
REDIS=$(docker compose ps -q redis)
EXPECTED=59370743af24

check() {
  if eval "$2" >/dev/null 2>&1; then
    echo "PASS  $1"
    pass=$((pass+1))
  else
    echo "FAIL  $1"
    fail=$((fail+1))
  fi
}

check "T1 naive image exists" "docker image inspect anomaly-api:naive"
check "T2 optimized image smaller than naive" "[ \$(docker image inspect -f '{{.Size}}' anomaly-api:1.0) -lt \$(docker image inspect -f '{{.Size}}' anomaly-api:naive) ]"
check "T2 non-root user" "[ \"\$(docker image inspect -f '{{.Config.User}}' anomaly-api:1.0)\" = '10001:10001' ]"
check "T2 healthcheck configured" "docker image inspect -f '{{json .Config.Healthcheck}}' anomaly-api:1.0 | grep -q healthz"
check "T2 OCI version label" "[ \"\$(docker image inspect -f '{{index .Config.Labels \"org.opencontainers.image.version\"}}' anomaly-api:1.0)\" = '1.0' ]"
check "T2 secret absent from image history" "! docker history --no-trunc anomaly-api:1.0 | grep -q s3cr3t"
check "T2 secrets excluded from build context" "grep -qx '.secrets' .dockerignore"
check "T2 model token fingerprint verified" "[ \"\$(docker run --rm anomaly-api:1.0 python -c \"import joblib;print(joblib.load('/opt/model/model.joblib')['meta']['signed_by'])\")\" = '$EXPECTED' ]"

check "T3/T6 API healthy" "docker inspect -f '{{.State.Health.Status}}' anomalyops-api-1 | grep -qx healthy"
check "T3/T6 read-only root filesystem" "docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' anomalyops-api-1 | grep -qx true"
check "T3/T6 all capabilities dropped" "docker inspect -f '{{.HostConfig.CapDrop}}' '$API' | grep -q ALL"
check "T3/T6 memory limit 512 MiB" "[ \"\$(docker inspect -f '{{.HostConfig.Memory}}' '$API')\" = 536870912 ]"

check "T4/T6 backend network internal" "docker network inspect -f '{{.Internal}}' anomalyops_backend | grep -qx true"
check "T4/T6 Redis isolated from frontend" "! docker inspect -f '{{json .NetworkSettings.Networks}}' '$REDIS' | grep -q anomalyops_frontend"
check "T4 API connected to Redis" "curl -fsS http://127.0.0.1:8000/info | jq -e '.redis == \"ok\"' >/dev/null"

check "T5 backup archive exists" "test -s backups/redis-data.tgz"
check "T5 restored Redis key exists" "docker compose exec -T redis redis-cli GET ops:last_incident | grep -q 'CPU anomaly detected'"

check "T6 Compose configuration valid" "docker compose config --quiet"
check "T6 Prometheus API target up" "curl -s http://127.0.0.1:9090/api/v1/targets | jq -e '.data.activeTargets[] | select(.labels.job==\"anomaly-api\" and .health==\"up\")'"
check "T6 log rotation configured" "docker inspect -f '{{json .HostConfig.LogConfig}}' '$API' | grep -q max-size"

check "T7 registry tags 1.0 and 1.1" "curl -s http://127.0.0.1:5000/v2/anomalyops/anomaly-api/tags/list | jq -e '.tags | index(\"1.0\") and index(\"1.1\")'"
check "T7 immutable digest recorded" "grep -q '^sha256:' reports/anomaly-api-1.0.digest"
check "T7 SBOM contains components" "jq -e '.components | length > 0' reports/sbom-1.0.cdx.json"
check "T7 vulnerability report exists" "jq -e '.Results' reports/trivy-1.0.json"

check "T8 monitor detects normal baseline" "./scripts/monitor.sh 1"

echo "----------------------------------------"
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
