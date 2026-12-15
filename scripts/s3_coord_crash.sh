#!/usr/bin/env bash
set -euo pipefail

: "${SHOP_URL:?Потрібно експортувати SHOP_URL}"
: "${SHOP_HOST:?Потрібно експортувати SHOP_HOST}"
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

echo "=== 2. Запускаємо POST /orders для u2 у фоні (вікно 30s) ==="
S3_OUT="/tmp/s3_order_resp.txt"
rm -f "$S3_OUT"
set +e
curl -i -s --max-time 45 -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u2","product":"p1","qty":1}' > "$S3_OUT" 2>&1 &
CURL_PID=$!
set -e
sleep 3

echo "=== 3. Перевіряємо tx_log та стан PREPARED ДО збою координатора ==="
TX_ID=$(ssh "${SSH_OPTS[@]}" "$SHOP_HOST" \
  "DB_HOST='$DB_HOST' DB_PORT='$DB_PORT' DB_USER='$DB_USER' DB_PASSWORD='$DB_PASSWORD' DB_NAME='$DB_NAME' /opt/app/venv/bin/python - <<'PY'
import os, pymysql
conn = pymysql.connect(
    host=os.environ['DB_HOST'], port=int(os.environ['DB_PORT']),
    user=os.environ['DB_USER'], password=os.environ['DB_PASSWORD'],
    database=os.environ['DB_NAME'], cursorclass=pymysql.cursors.DictCursor
)
with conn.cursor() as cur:
    cur.execute(\"SELECT * FROM tx_log WHERE user_id='u2' ORDER BY updated_at DESC LIMIT 1;\")
    row = cur.fetchone()
    if row:
        print('BEFORE_CRASH_TX_LOG:', row, file=os.sys.stderr)
        print(row['tx_id'])
conn.close()
PY" | tr -d '[:space:]')

echo "TX_ID=$TX_ID"
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "
  echo -n 'Bank BEFORE crash: '; curl -s '$BANK_URL/tx/$TX_ID' && echo ''
  echo -n 'Warehouse BEFORE crash: '; curl -s '$WAREHOUSE_URL/tx/$TX_ID' && echo ''
"

echo "=== 4. Аварійно завершуємо координатор (SIGKILL) ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "sudo systemctl kill -s SIGKILL shop"

wait "$CURL_PID" && RC=0 || RC=$?
echo "Код завершення curl: $RC (очікується обрив з'єднання через SIGKILL)"
echo "Вивід curl: $(cat "$S3_OUT")"

echo "=== 5. Чекаємо 6 секунд на автоматичний перезапуск shop та recovery ==="
sleep 6
until curl -sf "$SHOP_URL/state" >/dev/null; do sleep 1; done

echo "=== 6. Перевіряємо tx_log та стан учасників ПІСЛЯ перезапуску (очікується ABORTED) ==="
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
    print('AFTER_RECOVERY_TX_LOG:', cur.fetchone())
conn.close()
PY"

ssh "${SSH_OPTS[@]}" "$SHOP_HOST" "
  echo -n 'Bank AFTER recovery: '; curl -s '$BANK_URL/tx/$TX_ID' && echo ''
  echo -n 'Warehouse AFTER recovery: '; curl -s '$WAREHOUSE_URL/tx/$TX_ID' && echo ''
"

echo "=== 7. Підсумковий GET /state ==="
curl -s "$SHOP_URL/state" && echo ""

echo "=== 8. Повертаємо DECISION_DELAY=0 та виводимо останні логи shop ==="
ssh "${SSH_OPTS[@]}" "$SHOP_HOST" '
  sudo journalctl -u shop -n 30 --no-pager
  sudo sed -i "s/^DECISION_DELAY=.*/DECISION_DELAY=0/" /etc/shop.env
  sudo systemctl restart shop
'