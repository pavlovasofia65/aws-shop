#!/usr/bin/env bash
set -euo pipefail

SHOP_URL="${SHOP_URL:-http://44.202.186.191:8080}"

echo "=== 1. Reset стану ==="
curl -s -X POST "$SHOP_URL/admin/reset"

echo "=== 2. Успішне замовлення від u1 (1000 грн, баланс 1500 -> 500) ==="
RES1=$(curl -s -w "\nHTTP_CODE:%{http_code}" -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u1","product":"p1","qty":1}')
echo "$RES1"
ORDER1_ID=$(echo "$RES1" | sed -n 's/.*"order_id":"\([^"]*\)".*/\1/p')

echo "=== 3. Стан першого замовлення ==="
curl -s "$SHOP_URL/orders/$ORDER1_ID"

echo "=== 4. Повторне замовлення від u1 (баланс 500 < 1000 -> очікується 402) ==="
RES2=$(curl -s -w "\nHTTP_CODE:%{http_code}" -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u1","product":"p1","qty":1}')
echo "$RES2"
ORDER2_ID=$(echo "$RES2" | sed -n 's/.*"order_id":"\([^"]*\)".*/\1/p')

echo "=== 5. Стан другого замовлення та загальний /state ==="
curl -s "$SHOP_URL/orders/$ORDER2_ID"
curl -s "$SHOP_URL/state"