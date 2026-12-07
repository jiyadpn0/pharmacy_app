"""
Concurrency check for the other entry types: sales return, purchase return,
stock adjustment, damage/write-off, plus all six mixed together.
Reuses helpers from concurrency_check.py. Test rows are tagged (TEST-xx terminals,
TEST_CONC_PRODUCT) and removed at the end.
Usage: PG_HOST=... PG_PASSWORD=... python tools/concurrency_check_returns.py
"""
import json, uuid, sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import concurrency_check as cc
from concurrency_check import conn, check, stock, setup, run_parallel, repeat, sale, purchase, PID, BATCH, FY

DEL = [("sales_return_items", "product_id"), ("sales_return_invoices", "terminal_id"),
       ("purchase_return_items", "product_id"), ("purchase_return_entries", "terminal_id"),
       ("stock_adjustment_items", "product_id"), ("stock_adjustments", "terminal_id"),
       ("stock_write_offs", "product_id")]


def extra_cleanup(cur, c):
    c.rollback()
    for t, col in DEL:
        try:
            if col == "terminal_id":
                cur.execute(f"delete from public.{t} where terminal_id like 'TEST-%'")
            else:
                cur.execute(f"delete from public.{t} where {col}=%s", (PID,))
            c.commit()
        except Exception as e:
            c.rollback(); print("cleanup note:", t, str(e)[:80])


def call(cur, fn, args):
    cur.execute(f"select public.{fn}(" + ",".join(["%s::jsonb"] * (len(args) - 1)) + ",%s)",
                [json.dumps(a) for a in args[:-1]] + [args[-1]])
    return cur.fetchone()[0]


def sret(cur, term, qty=1):
    h = {"entry_no": "", "date": "2026-12-07", "financial_year": FY, "branch_id": "MAIN_STORE", "terminal_id": term,
         "patient": "T", "customer_acc": "Cash", "grand_total": 10 * qty, "sub_total": 10 * qty}
    i = [{"product_id": PID, "product_name": "T", "batch_number": BATCH, "expiry_date": "12/30", "quantity": qty,
          "qty": qty, "packing": 1, "mrp": 10, "sale_rate": 10, "total": 10 * qty, "purchase_rate": 5, "gst_percent": 12}]
    return call(cur, "fn_process_sales_return_atomic", [h, i, f"CONC-SR-{uuid.uuid4()}"])


def pret(cur, term, qty=1):
    h = {"entry_no": "", "date": "2026-12-07", "financial_year": FY, "branch_id": "MAIN_STORE", "terminal_id": term,
         "supplier_name": "TEST CONC SUP", "grand_total": 5 * qty}
    i = [{"product_id": PID, "product_name": "T", "batch": BATCH, "batch_number": BATCH, "expiry": "12/30",
          "qty": qty, "loose_qty": 0, "f_qty": 0, "packin": 1, "mrp": 10, "p_rate": 5, "s_rate": 10,
          "gst_percent": 12, "total": 5 * qty}]
    return call(cur, "fn_process_purchase_return_atomic", [h, i, f"CONC-PR-{uuid.uuid4()}"])


def adj(cur, term, qty=1):
    h = {"entry_no": "", "date": "2026-12-07", "financial_year": FY, "branch_id": "MAIN_STORE", "terminal_id": term,
         "done_by": "T", "reason": "test", "grand_total": 5 * qty}
    i = [{"product_id": PID, "batch_number": BATCH, "qty": qty, "purchase_rate": 5, "total": 5 * qty}]
    return call(cur, "fn_process_stock_adjustment_atomic", [h, i, f"CONC-AD-{uuid.uuid4()}"])


def wo(cur, term, qty=1):
    w = {"id": f"TESTWO-{uuid.uuid4()}", "date": "2026-12-07", "product_id": PID, "batch_number": BATCH,
         "quantity": qty, "reason": "test", "loss_value": 5 * qty, "financial_year": FY,
         "branch_id": "MAIN_STORE", "terminal_id": term, "user_id": "T"}
    return call(cur, "fn_process_stock_write_off_atomic", [w, f"CONC-WO-{uuid.uuid4()}"])


def count(cur, table):
    cur.execute(f"select count(*), count(distinct entry_no) from public.{table} where terminal_id like 'TEST-%'")
    return cur.fetchone()


def run_type(cur, c, name, fn, table, start, n_counters, n_each, qty, delta):
    setup(cur, c, start)
    res, err = run_parallel([repeat(n_each, lambda cu, t=t: fn(cu, f"TEST-{t:02d}", qty)) for t in range(1, n_counters + 1)])
    bad = [r for r in res if not (isinstance(r, dict) and r.get("success"))]
    total = n_counters * n_each
    check(not err and not bad, f"{name}: no errors/rejections ({(err or bad)[:1]})")
    if table:
        t, u = count(cur, table)
        check(t == total and u == total, f"{name}: {t}/{total} saved, {u} unique entry numbers")
    s = stock(cur)
    check(s == start + delta * total * qty, f"{name}: stock {start} -> {s} (expected {start + delta * total * qty})")


def main():
    c = conn(); cur = c.cursor()
    try:
        run_type(cur, c, "sales return", sret, "sales_return_invoices", 100, 4, 5, 1, +1)
        run_type(cur, c, "purchase return", pret, "purchase_return_entries", 100, 4, 5, 1, -1)
        run_type(cur, c, "stock adjustment (+)", adj, "stock_adjustments", 100, 4, 5, 1, +1)
        run_type(cur, c, "damage/write-off", wo, None, 100, 4, 5, 1, -1)

        # all six at once on one batch: +purchase 3x2*4, +sret 2*5, -sale 3*6, -pret 2*4, -wo 2*3, +adj 2*5
        setup(cur, c, 500)
        workers = ([repeat(6, lambda cu: sale(cu, "TEST-01")) for _ in range(3)] +
                   [repeat(4, lambda cu: purchase(cu, "TEST-02", 2))] * 1 +
                   [repeat(5, lambda cu: sret(cu, "TEST-03"))] * 2 +
                   [repeat(4, lambda cu: pret(cu, "TEST-04"))] * 2 +
                   [repeat(3, lambda cu: wo(cu, "TEST-05"))] * 2 +
                   [repeat(5, lambda cu: adj(cu, "TEST-06"))] * 2)
        res, err = run_parallel(workers)
        bad = [r for r in res if not (isinstance(r, dict) and r.get("success"))]
        check(not err and not bad, f"all six mixed: no errors/rejections ({(err or bad)[:2]})")
        expected = 500 - 18 + 8 + 10 - 8 - 6 + 10
        check(stock(cur) == expected, f"all six mixed: stock {stock(cur)} (expected {expected})")
        for t in ("sales_invoices", "purchase_entries", "sales_return_invoices", "purchase_return_entries", "stock_adjustments"):
            tot, uq = count(cur, t)
            check(tot == uq, f"all six mixed: {t} {tot} rows, {uq} unique numbers")
    finally:
        extra_cleanup(cur, c)
        cc.cleanup(cur, c)
        c.close()
    print("\nRESULT:", "ALL CHECKS PASSED" if not cc.fails else f"{len(cc.fails)} CHECK(S) FAILED")
    sys.exit(1 if cc.fails else 0)


if __name__ == "__main__":
    main()
