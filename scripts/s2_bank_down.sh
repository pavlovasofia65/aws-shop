#!/usr/bin/env bash
set -euo pipefail

SHOP_URL="${SHOP_URL:-http://3.237.181.231:8080}"

echo "1. На інстансі BANK виконайте:"
echo "   sudo systemctl stop bank"
read -r -p "Натисніть Enter, коли служба bank зупинена..."

echo "2. Надсилаємо замовлення від u2 (очікується 503)..."
curl -i -s -X POST "$SHOP_URL/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u2","product":"p1","qty":1}'
echo ""

echo "3. На інстансі BANK виконайте:"
echo "   sudo systemctl start bank"
read -r -p "Натисніть Enter, коли служба bank знову запущена..."

echo "4. Перевіряємо /state після відновлення банку:"
curl -s "$SHOP_URL/state"