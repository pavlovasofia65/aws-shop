#!/usr/bin/env bash
set -euo pipefail

SHOP_URL="${SHOP_URL:-http://3.237.181.231:8080}"

echo "Запускаємо POST /orders (вікно затримки ~30s)..."
echo "У терміналі на інстансі SHOP виконайте під час паузи:"
echo "  sudo systemctl kill -s SIGKILL shop"
echo ""

set +e
curl -i -s --max-time 45 -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u2","product":"p1","qty":1}'
RC=$?
set -e

echo ""
echo "Код завершення curl: $RC (очікується розрив з'єднання або помилка, бо shop було вбито SIGKILL)"
echo "Чекаємо 5 секунд на автоперезапуск shop.service та recovery..."
sleep 5

echo "Стан системи після перезапуску координатора:"
curl -s "$SHOP_URL/state"