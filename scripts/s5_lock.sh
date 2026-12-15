#!/usr/bin/env bash
set -euo pipefail

# Перевіряємо обов'язкові змінні, які мають бути експортовані в оточенні
: "${SHOP_URL:?Потрібно виконати: export SHOP_URL=http://<SHOP_PUBLIC_IP>:8080}"
: "${SHOP_HOST:?Потрібно виконати: export SHOP_HOST=ec2-user@<SHOP_PUBLIC_IP>}"
: "${BANK_URL:?Потрібно виконати: export BANK_URL=http://<BANK_PRIVATE_IP>:8082}"
: "${WAREHOUSE_URL:?Потрібно виконати: export WAREHOUSE_URL=http://<WAREHOUSE_PRIVATE_IP>:8081}"
: "${DB_HOST:?Потрібно виконати: export DB_HOST=<RDS_ENDPOINT>}"
: "${DB_PASSWORD:?Потрібно виконати: export DB_PASSWORD=<DB_PASSWORD>}"

SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519_lab6}"
DB_PORT="${DB_PORT:-3306}"
DB_USER="${DB_USER:-admin}"
DB_NAME="${DB_NAME:-shop}"

SHOP_URL="${SHOP_URL%/}"
BANK_URL="${BANK_URL%/}"
WAREHOUSE_URL="${WAREHOUSE_URL%/}"

echo "=== 1. Reset стану ==="
curl -s -X POST "$SHOP_URL/admin/reset" && echo ""

echo "=== 2. 9 покупок (u1..u9), на складі має залишитися 1 од. ==="
for u in u1 u2 u3 u4 u5 u6 u7 u8 u9; do
  code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$SHOP_URL/orders" \
    -H "Content-Type: application/json" \
    -d "{\"user\":\"$u\",\"product\":\"p1\",\"qty\":1}")
  echo "$u -> HTTP $code"
done

echo "=== 3. Стан після 9 покупок ==="
curl -s "$SHOP_URL/state" && echo ""

echo "=== 4. Встановлюємо DECISION_DELAY=60 та перезапускаємо shop ==="
ssh -i "$SSH_KEY" "$SHOP_HOST" '
  set -e
  sudo sed -i "s/^DECISION_DELAY=.*/DECISION_DELAY=60/" /etc/shop.env
  grep -q "^DECISION_DELAY=" /etc/shop.env || echo "DECISION_DELAY=60" | sudo tee -a /etc/shop.env >/dev/null
  grep "^DECISION_DELAY=" /etc/shop.env
  sudo systemctl restart shop
'

sleep 3
until curl -sf "$SHOP_URL/state" >/dev/null; do
  sleep 1
done

echo "=== 5. Запускаємо замовлення u10 у фоні ==="
U10_OUT="/tmp/s5_u10_resp.txt"
U10_TIME="/tmp/s5_u10_time.txt"
rm -f "$U10_OUT" "$U10_TIME"

(
  /usr/bin/time -p curl -s -w "\nHTTP_CODE:%{http_code}\n" -X POST "$SHOP_URL/orders" \
    -H "Content-Type: application/json" \
    -d '{"user":"u10","product":"p1","qty":1}' > "$U10_OUT"
) 2> "$U10_TIME" &
U10_PID=$!
echo "u10 запущено у фоні (PID=$U10_PID). Чекаємо 3 сек, щоб u10 дійшов до фази PREPARED..."
sleep 3

echo "=== 6. Шукаємо tx_id для u10 і перевіряємо стан PREPARED в учасників ==="
TX_ID=$(ssh -i "$SSH_KEY" "$SHOP_HOST" \
  "DB_HOST='$DB_HOST' DB_PORT='$DB_PORT' DB_USER='$DB_USER' DB_PASSWORD='$DB_PASSWORD' DB_NAME='$DB_NAME' /opt/app/venv/bin/python - <<'PY'
import os, pymysql

conn = pymysql.connect(
    host=os.environ['DB_HOST'],
    port=int(os.environ['DB_PORT']),
    user=os.environ['DB_USER'],
    password=os.environ['DB_PASSWORD'],
    database=os.environ['DB_NAME'],
    cursorclass=pymysql.cursors.DictCursor,
)
with conn.cursor() as cur:
    cur.execute('''
        SELECT tx_id
        FROM tx_log
        WHERE user_id = 'u10'
        ORDER BY updated_at DESC
        LIMIT 1;
    ''')
    row = cur.fetchone()
    if row:
        print(row['tx_id'])
conn.close()
PY" | tr -d '[:space:]')

if [ -z "$TX_ID" ]; then
  TX_ID=$(ssh -i "$SSH_KEY" "$SHOP_HOST" \
    "sudo journalctl -u shop -n 40 --no-pager | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | tail -n 1" | tr -d '[:space:]')
fi

echo "TX_ID=$TX_ID"

ssh -i "$SSH_KEY" "$SHOP_HOST" \
  "BANK_URL='$BANK_URL' WAREHOUSE_URL='$WAREHOUSE_URL' TX_ID='$TX_ID' bash -s" <<'REMOTE_CHECK'
  echo -n "Bank /tx/$TX_ID: "
  curl -s "$BANK_URL/tx/$TX_ID" && echo ""
  echo -n "Warehouse /tx/$TX_ID: "
  curl -s "$WAREHOUSE_URL/tx/$TX_ID" && echo ""
REMOTE_CHECK

echo "=== 7. Робимо замовлення від u11 під час активної затримки u10 (очікуємо 409) ==="
curl -i -s -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u11","product":"p1","qty":1}' && echo ""

echo "=== 8. Чекаємо завершення фонового запиту u10 ==="
wait "$U10_PID" || true
echo "--- Відповідь u10 ---"
cat "$U10_OUT"
echo "--- Час виконання u10 ---"
cat "$U10_TIME"

echo "=== 9. Стан системи після завершення u10 ==="
curl -s "$SHOP_URL/state" && echo ""

echo "=== 10. Повертаємо DECISION_DELAY=0 та перезапускаємо shop ==="
ssh -i "$SSH_KEY" "$SHOP_HOST" '
  set -e
  sudo sed -i "s/^DECISION_DELAY=.*/DECISION_DELAY=0/" /etc/shop.env
  grep "^DECISION_DELAY=" /etc/shop.env
  sudo systemctl restart shop
'