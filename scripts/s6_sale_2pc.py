from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
import statistics
import time
import urllib.error
import urllib.request

shop_url = os.getenv("SHOP_URL", "http://3.237.181.231:8080").rstrip("/")


def req(method: str, path: str, payload: dict | None = None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = {"Content-Type": "application/json"} if payload is not None else {}
    r = urllib.request.Request(
        f"{shop_url}{path}", data=data, headers=headers, method=method
    )
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(r, timeout=30) as resp:
            body = resp.read().decode("utf-8")
            elapsed_ms = (time.perf_counter() - t0) * 1000
            return resp.status, body, elapsed_ms
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        elapsed_ms = (time.perf_counter() - t0) * 1000
        return e.code, body, elapsed_ms


def place_order(user_idx: int):
    code, body, ms = req(
        "POST", "/orders", {"user": f"u{user_idx}", "product": "p1", "qty": 1}
    )
    return user_idx, code, body, ms


status_reset, _, _ = req("POST", "/admin/reset")
print(f"Reset status: {status_reset}")

results = []
t_batch_start = time.perf_counter()
with ThreadPoolExecutor(max_workers=20) as pool:
    futures = [pool.submit(place_order, i) for i in range(1, 21)]
    for fut in as_completed(futures):
        results.append(fut.result())
batch_total_ms = (time.perf_counter() - t_batch_start) * 1000

results.sort(key=lambda x: x[0])
for user_idx, code, body, ms in results:
    print(f"Order u{user_idx:02d}: HTTP {code} in {ms:.1f} ms -> {body}")

status_counts = Counter(code for _, code, _, _ in results)
durations_ms = [ms for _, _, _, ms in results]

_, state_body, _ = req("GET", "/state")
state = json.loads(state_body)

# Підрахунок списаних коштів
balances = state.get("balances", {})
if isinstance(balances, dict):
    total_spent = sum(
        1500 - (v.get("balance", v) if isinstance(v, dict) else v)
        for v in balances.values()
    )
else:
    total_spent = None

print("\n=== Підсумки сценарію 2.6 (Розпродаж через 2PC) ===")
print(f"Статуси відповідей: {dict(status_counts)} (очікується {{201: 10, 409: 10}})")
print(f"Загальний час паралельного прогону (20 запитів): {batch_total_ms:.1f} ms")
print(f"Середній час 1 замовлення (latency): {statistics.mean(durations_ms):.1f} ms")
print(f"Мін / Макс час: {min(durations_ms):.1f} ms / {max(durations_ms):.1f} ms")
if total_spent is not None:
    print(f"Списано всього: {total_spent} грн (очікується 10000 грн)")
print("GET /state:", json.dumps(state, ensure_ascii=False))