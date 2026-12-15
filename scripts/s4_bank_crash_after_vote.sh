#!/usr/bin/env bash
set -euo pipefail

: "${SHOP_URL:?Потрібно експортувати SHOP_URL}"
: "${SHOP_HOST:?Потрібно експортувати SHOP_HOST}"
: "${BANK_HOST:?Потрібно експортувати BANK_HOST}"
: "${BANK_URL:?Потрібно експортувати BANK_URL}"
: "${WAREHOUSE_URL:?Потрібно експортувати WAREHOUSE_URL}"
: "${DB_HOST:?Потрібно експортувати DB_HOST}"
: "${DB_PASSWORD:?Потрібно експортувати DB_PASSWORD}"

SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519_lab6}"
SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=accept-new)
DB_PORT="${DB_PORT:-3306}"
DB_USER="${DB_USER:-admin}"
DB_NAME="${DB_NAME:-shop}"
SHOP_URL="${SHOP_URL%/}"
BANK_URL="${BANK_URL%/}"
WAREHOUSE_URL="${WAREHOUSE_URL%/}"

echo "=== 1. Reset стану та встановлення DECISION_DELAY=30 ==="
curl -s -X POST "$SHOP_URL/admin/reset" && echo ""
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" '
  sudo sed -i "s/^DECISION_DELAY=.*/DECISION_DELAY=30/" /etc/shop.env
  grep "^DECISION_DELAY=" /etc/shop.env
  sudo systemctl restart shop
'
sleep 2
until curl -sf "$SHOP_URL/state" >/dev/null; do sleep 1; done

echo "=== 2. Запускаємо POST /orders для u2 у фоні ==="
S4_OUT="/tmp/s4_order_resp.txt"
rm -f "$S4_OUT"
curl -i -s -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u2","product":"p1","qty":1}' > "$S4_OUT" &
CURL_PID=$!
sleep 3

TX_ID=$(ssh "${SSH_OPTS[@]}" "$SHOP_HOST" \
  "DB_HOST='$DB_HOST' DB_PORT='$DB_PORT' DB_USER='$DB_USER' DB_PASSWORD='$DB_PASSWORD' DB_NAME='$DB_NAME' /opt/app/venv/bin/python - <<'PY'
import os, pymysql
conn = pymysql.connect(
    host=os.environ['DB_HOST'], port=int(os.environ['DB_PORT']),
    user=os.environ['DB_USER'], password=os.environ['DB_PASSWORD'],
    database=os.environ['DB_NAME'], cursorclass=pymysql.cursors.DictCursor
)
with conn.cursor() as cur:
    cur.execute(\"SELECT tx_id FROM tx_log WHERE user_id='u2' ORDER BY updated_at DESC LIMIT 1;\")
    row = cur.fetchone()
    if row:
        print(row['tx_id'])
conn.close()
PY" | tr -d '[:space:]')
echo "TX_ID=$TX_ID"

echo "=== 3. Зупиняємо BANK після того, як він уже проголосував YES ==="
ssh "${SSH_OPTS[@]}" "$BANK_HOST" '
  sudo systemctl stop bank
  echo -n "bank active status: "
  sudo systemctl is-active bank || true
'

echo "=== 4. Чекаємо ~32s, щоб координатор прийняв рішення COMMIT ==="
sleep 32

echo "=== 5. Стан ДО перезапуску BANK (Warehouse уже COMMITTED, Bank недоступний) ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" \
  "DB_HOST='$DB_HOST' DB_PORT='$DB_PORT' DB_USER='$DB_USER' DB_PASSWORD='$DB_PASSWORD' DB_NAME='$DB_NAME' TX_ID='$TX_ID' /opt/app/venv/bin/python - <<'PY'
import os, pymysql
conn = pymysql.connect(
    host=os.environ['DB_HOST'], port=int(os.environ['DB_PORT']),
    user=os.environ['DB_USER'], password=os.environ['DB_PASSWORD'],
    database=os.environ['DB_NAME'], cursorclass=pymysql.cursors.DictCursor
)
with conn.cursor() as cur:
    cur.execute('SELECT * FROM tx_log WHERE tx_id = %s;', (os.environ['TX_ID'],))
    print('WHILE_BANK_DOWN_TX_LOG:', cur.fetchone())
conn.close()
PY"

ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "
  echo -n 'Warehouse WHILE bank down: '; curl -s '$WAREHOUSE_URL/tx/$TX_ID' && echo ''
  echo -n 'Bank HTTP check WHILE down: '; curl -s -o /dev/null -w '%{http_code}\n' '$BANK_URL/tx/$TX_ID' || echo 'UNREACHABLE'
"

echo "=== 6. Запускаємо BANK знову ==="
ssh "${SSH_OPTS[@]}" "$BANK_HOST" '
  sudo systemctl start bank
  echo -n "bank active status: "
  sudo systemctl is-active bank
'

echo "=== 7. Чекаємо цикл ретраїв координатора (RETRY_INTERVAL_SEC=5) ==="
sleep 8
wait "$CURL_PID" || true

echo "=== 8. Відповідь клієнта ==="
cat "$S4_OUT"
echo ""

echo "=== 9. Стан ПІСЛЯ запуску BANK (очікується COMMITTED у всіх і phase=DONE) ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" \
  "DB_HOST='$DB_HOST' DB_PORT='$DB_PORT' DB_USER='$DB_USER' DB_PASSWORD='$DB_PASSWORD' DB_NAME='$DB_NAME' TX_ID='$TX_ID' /opt/app/venv/bin/python - <<'PY'
import os, pymysql
conn = pymysql.connect(
    host=os.environ['DB_HOST'], port=int(os.environ['DB_PORT']),
    user=os.environ['DB_USER'], password=os.environ['DB_PASSWORD'],
    database=os.environ['DB_NAME'], cursorclass=pymysql.cursors.DictCursor
)
with conn.cursor() as cur:
    cur.execute('SELECT * FROM tx_log WHERE tx_id = %s;', (os.environ['TX_ID'],))
    print('AFTER_BANK_UP_TX_LOG:', cur.fetchone())
conn.close()
PY"

ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "
  echo -n 'Warehouse AFTER bank up: '; curl -s '$WAREHOUSE_URL/tx/$TX_ID' && echo ''
  echo -n 'Bank AFTER bank up: '; curl -s '$BANK_URL/tx/$TX_ID' && echo ''
"

echo "=== 10. Підсумковий GET /state ==="
curl -s "$SHOP_URL/state" && echo ""

echo "=== 11. Повертаємо DECISION_DELAY=0 та перезапускаємо shop ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" '
  sudo sed -i "s/^DECISION_DELAY=.*/DECISION_DELAY=0/" /etc/shop.env
  sudo systemctl restart shop
'