#!/usr/bin/env bash
set -euo pipefail

: "${CF_API_TOKEN:?}"
: "${CF_ZONE_ID:?}"
: "${CF_RECORD_NAME:?}"
: "${SERVER_PUBLIC_IP:?}"
: "${DOKPLOY_URL:?}"
: "${DOKPLOY_TOKEN:?}"
: "${DOKPLOY_COMPOSE_ID:?}"
: "${DOKPLOY_SERVICE_NAME:?}"
: "${CONTAINER_PORT:?}"

api_cf="https://api.cloudflare.com/client/v4"
auth_cf=(-H "Authorization: Bearer ${CF_API_TOKEN}" -H "Content-Type: application/json")

echo "Upserting A record ${CF_RECORD_NAME} -> ${SERVER_PUBLIC_IP} (proxied=false)"
rec=$(curl -s "${api_cf}/zones/${CF_ZONE_ID}/dns_records?type=A&name=${CF_RECORD_NAME}" "${auth_cf[@]}")
id=$(echo "$rec" | jq -r '.result[0].id // empty')

payload=$(jq -n --arg name "$CF_RECORD_NAME" --arg ip "$SERVER_PUBLIC_IP" \
  '{type:"A", name:$name, content:$ip, ttl:120, proxied:false}')

if [ -z "$id" ]; then
  curl -s -X POST "${api_cf}/zones/${CF_ZONE_ID}/dns_records" "${auth_cf[@]}" --data "$payload" >/dev/null
else
  curl -s -X PUT  "${api_cf}/zones/${CF_ZONE_ID}/dns_records/${id}" "${auth_cf[@]}" --data "$payload" >/dev/null
fi

echo "Waiting DNS to resolve to ${SERVER_PUBLIC_IP}…"
for i in {1..30}; do
  ip=$(curl -s -H 'accept: application/dns-json' \
       "https://cloudflare-dns.com/dns-query?name=${CF_RECORD_NAME}&type=A" \
       | jq -r '.Answer[0].data' || true)
  if [[ "$ip" == "$SERVER_PUBLIC_IP" ]]; then
    echo "DNS OK"
    break
  fi
  sleep 10
done

echo "Creating/ensuring Dokploy domain…"
curl -s -X POST "${DOKPLOY_URL%/}/api/domain.create" \
  -H "Authorization: Bearer ${DOKPLOY_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "$(jq -n \
        --arg host "$CF_RECORD_NAME" \
        --arg composeId "$DOKPLOY_COMPOSE_ID" \
        --arg serviceName "$DOKPLOY_SERVICE_NAME" \
        --argjson port "$CONTAINER_PORT" \
        '{host:$host, path:"/", port:$port, https:true, certificateType:"letsencrypt",
          composeId:$composeId, serviceName:$serviceName, domainType:"compose"}')" \
  >/dev/null

echo "Enabling Cloudflare proxy (orange cloud)…"
rec=$(curl -s "${api_cf}/zones/${CF_ZONE_ID}/dns_records?type=A&name=${CF_RECORD_NAME}" "${auth_cf[@]}")
id=$(echo "$rec" | jq -r '.result[0].id')
curl -s -X PUT "${api_cf}/zones/${CF_ZONE_ID}/dns_records/${id}" "${auth_cf[@]}" \
  --data "$(jq -n --arg name "$CF_RECORD_NAME" --arg ip "$SERVER_PUBLIC_IP" \
           '{type:"A", name:$name, content:$ip, ttl:120, proxied:true}')" >/dev/null

echo "Done."
