#!/usr/bin/env bash
set -euo pipefail

SHOP_URL="${SHOP_URL:-http://3.237.181.231:8080}"

echo "Запускаємо POST /orders у фоні..."
curl -i -s -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u2","product":"p1","qty":1}' > /tmp/s24_resp.txt &
CURL_PID=$!

sleep 3
echo "КРОК 1: На інстансі BANK виконайте: sudo systemctl stop bank"
echo "Чекаємо завершення DECISION_DELAY (близько 30s), щоб координатор прийняв COMMIT..."
sleep 30

echo "КРОК 2: Тепер на інстансі BANK виконайте: sudo systemctl start bank"
read -r -p "Натисніть Enter після запуску bank..."

echo "Чекаємо цикл ретраїв координатора (RETRY_INTERVAL_SEC)..."
sleep 8

echo "=== Відповідь клієнта ==="
cat /tmp/s24_resp.txt
echo ""
echo "=== Поточний /state ==="
curl -s "$SHOP_URL/state"

wait "$CURL_PID" || true