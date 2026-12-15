#!/usr/bin/env bash
set -euo pipefail

: "${SHOP_URL:?Потрібно експортувати SHOP_URL}"
: "${SHOP_HOST:?Потрібно експортувати SHOP_HOST}"
: "${BANK_HOST:?Потрібно експортувати BANK_HOST}"
: "${WAREHOUSE_URL:?Потрібно експортувати WAREHOUSE_URL}"

SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519_lab6}"
SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=accept-new)
SHOP_URL="${SHOP_URL%/}"
WAREHOUSE_URL="${WAREHOUSE_URL%/}"

echo "=== 1. Забезпечуємо DECISION_DELAY=0 та робимо reset ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" '
  sudo sed -i "s/^DECISION_DELAY=.*/DECISION_DELAY=0/" /etc/shop.env
  sudo systemctl restart shop
'
sleep 2
until curl -sf "$SHOP_URL/state" >/dev/null; do sleep 1; done
curl -s -X POST "$SHOP_URL/admin/reset" && echo ""

echo "=== 2. Зупиняємо службу bank на інстансі BANK ==="
ssh "${SSH_OPTS[@]}" "$BANK_HOST" '
  sudo systemctl stop bank
  echo -n "bank active status: "
  sudo systemctl is-active bank || true
'

echo "=== 3. Надсилаємо замовлення від u2 (очікується HTTP 503) ==="
RESP_FILE="/tmp/s2_order_resp.txt"
curl -i -s -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u2","product":"p1","qty":1}' | tee "$RESP_FILE"
echo ""

TX_ID=$(grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$RESP_FILE" | tail -n 1 || true)
echo "TX_ID=$TX_ID"

if [ -n "$TX_ID" ]; then
  echo "=== 4. Стан транзакції у Складі (очікується ABORTED) ==="
  ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "curl -s '$WAREHOUSE_URL/tx/$TX_ID' && echo ''"
fi

echo "=== 5. Запускаємо службу bank знову ==="
ssh "${SSH_OPTS[@]}" "$BANK_HOST" '
  sudo systemctl start bank
  echo -n "bank active status: "
  sudo systemctl is-active bank
'
sleep 2

echo "=== 6. Перевіряємо GET /state після відновлення Банку ==="
curl -s "$SHOP_URL/state" && echo ""

echo "=== 7. Останні логи warehouse (для звіту) ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "curl -s '$WAREHOUSE_URL/stock' && echo ''"
if [ -n "${WAREHOUSE_HOST:-}" ]; then
  ssh "${SSH_OPTS[@]}" "$WAREHOUSE_HOST" "sudo journalctl -u warehouse -n 25 --no-pager"
fi