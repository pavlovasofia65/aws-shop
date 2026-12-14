#!/usr/bin/env bash
set -euo pipefail

SHOP_URL="${SHOP_URL:-http://3.237.181.231:8080}"
BANK_URL="${BANK_URL:-}"
WAREHOUSE_URL="${WAREHOUSE_URL:-}"
PRODUCT="${PRODUCT:-p1}"

echo "=== 1. Reset стану ==="
curl -s -X POST "$SHOP_URL/admin/reset"

echo ""
echo "=== 2. Купуємо 9 одиниць від u1..u9 (залишиться 1 одиниця) ==="
for i in $(seq 1 9); do
  CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$SHOP_URL/orders" \
    -H "Content-Type: application/json" \
    -d "{\"user\":\"u$i\",\"product\":\"$PRODUCT\",\"qty\":1}")
  echo "u$i -> HTTP $CODE"
done

echo ""
echo "=== 3. Запускаємо замовлення від u10 у фоні (очікується затримка ~60s) ==="
curl -i -s --max-time 90 -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d "{\"user\":\"u10\",\"product\":\"$PRODUCT\",\"qty\":1}" > /tmp/s25_u10.txt &
U10_PID=$!

sleep 3
echo ""
echo "=== 4a. Поточний /state під час активної транзакції u10 ==="
STATE_JSON=$(curl -s "$SHOP_URL/state")
echo "$STATE_JSON" 

# Якщо в /state є tx_id або ти передав TX_ID=... у змінному середовищі — перевіряємо учасників
TX_ID="${TX_ID:-$(echo "$STATE_JSON" | jq -r '.. | objects | select(has("tx_id")) | .tx_id' 2>/dev/null | tail -n 1 || true)}"
if [[ -n "${TX_ID:-}" && "$TX_ID" != "null" ]]; then
  echo ""
  echo "Знайдено TX_ID: $TX_ID"
  if [[ -n "$BANK_URL" ]]; then
    echo "--- BANK GET /tx/$TX_ID ---"
    curl -s "$BANK_URL/tx/$TX_ID" || true
  fi
  if [[ -n "$WAREHOUSE_URL" ]]; then
    echo "--- WAREHOUSE GET /tx/$TX_ID ---"
    curl -s "$WAREHOUSE_URL/tx/$TX_ID" || true
  fi
else
  echo ""
  echo "(TX_ID не знайдено автоматично у /state — перевір його в логах / journalctl або передай TX_ID=... у змінній оточення)"
fi

echo ""
echo "=== 4b. Поки u10 утримує останню одиницю, робимо запит від u11 (очікується 409) ==="
curl -i -s --max-time 20 -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d "{\"user\":\"u11\",\"product\":\"$PRODUCT\",\"qty\":1}"
echo ""

echo ""
echo "=== 5. Чекаємо завершення 60s затримки для u10 ==="
wait "$U10_PID" || true

echo "=== Відповідь для u10 ==="
cat /tmp/s25_u10.txt
echo ""

echo "=== Фінальний /state ==="
curl -s "$SHOP_URL/state"