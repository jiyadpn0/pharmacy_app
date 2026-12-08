"""
PharmaPro multi-counter concurrency check (run against a Supabase test/new project).

Simulates several counters saving at the same moment and verifies:
  1. sales: unique entry numbers, no failures, stock drops by exactly the quantity sold
  2. purchases: unique entry numbers, stock rises by exactly the quantity received
  3. idempotency: the same request retried at once creates ONE document
  4. oversell: stock never goes negative when counters race for the last units
  5. mixed sales + purchases on one batch: final stock equals the arithmetic result

All test data is tagged (product TEST_CONC_PRODUCT, terminals TEST-xx) and removed at the end.

Usage (PowerShell):
  $env:PG_HOST="db.<project-ref>.supabase.co"; $env:PG_PASSWORD="<db password>"
  python tools/concurrency_check.py
Requires: pip install psycopg2-binary
"""
import json, os, sys, threading, uuid
import psycopg2

HOST = os.environ["PG_HOST"]
PWD = os.environ["PG_PASSWORD"]
PID, BATCH, FY = "TEST_CONC_PRODUCT", "CONCB", "2026-27"
fails = []


def conn():
    return psycopg2.connect(host=HOST, user=os.environ.get("PG_USER", "postgres"), password=PWD, dbname="postgres",
                            port=5432, sslmode="require", connect_timeout=20)


def check(ok, msg):
    print(("PASS  " if ok else "FAIL  ") + msg)
    if not ok:
        fails.append(msg)


def stock(cur):
    cur.execute("select coalesce(sum(current_quantity),0) from public.stock_batches where product_id=%s", (PID,))
    return int(cur.fetchone()[0])


def sale(cur, term, qty=1, key=None):
    inv = {"entry_no": "", "date": "2026-12-07", "financial_year": FY, "branch_id": "MAIN_STORE",
           "terminal_id": term, "patient_name": "T", "doctor_name": "T", "account_name": "Cash",
           "grand_total": 10 * qty, "sub_total": 10 * qty, "net_total": 10 * qty}
    item = {"product_id": PID, "product_name": "T", "batch_number": BATCH, "expiry_date": "12/30",
            "quantity": qty, "qty": qty, "mrp": 10, "unit_price": 10, "gst_percent": 12,
            "total_amount": 10 * qty, "total": 10 * qty, "packing": 1}
    cur.execute("select public.fn_process_sale_atomic(%s::jsonb,%s::jsonb,%s)",
                (json.dumps(inv), json.dumps([item]), key or f"CONC-S-{uuid.uuid4()}"))
    return cur.fetchone()[0]


def purchase(cur, term, qty=1, key=None, inv=None):
    # every purchase gets its own supplier invoice number unless one is given (same invoice is now rejected)
    pur = {"entry_no": "", "date": "2026-12-07", "financial_year": FY, "branch_id": "MAIN_STORE",
           "terminal_id": term, "supplier_name": "TEST CONC SUP", "sup_inv_no": inv or f"T-{uuid.uuid4()}",
           "inv_total": 5 * qty, "grand_total": 5 * qty, "sub_total": 5 * qty}
    item = [{"product_id": PID, "product_name": "T", "batch": BATCH, "expiry": "12/30", "qty": qty,
             "f_qty": 0, "packin": 1, "p_rate": 5, "mrp": 10, "s_rate": 10, "gst_percent": 12, "total": 5 * qty}]
    cur.execute("select public.fn_process_purchase_atomic(%s::jsonb,%s::jsonb,%s)",
                (json.dumps(pur), json.dumps(item), key or f"CONC-P-{uuid.uuid4()}"))
    return cur.fetchone()[0]


def run_parallel(workers):
    results, errors = [], []
    lock = threading.Lock()

    def wrap(fn):
        def inner():
            c = conn()
            cur = c.cursor()
            try:
                for r in fn(cur, c):
                    with lock:
                        results.append(r)
            except Exception as e:
                c.rollback()
                with lock:
                    errors.append(str(e)[:150])
            finally:
                c.close()
        return inner

    ts = [threading.Thread(target=wrap(w)) for w in workers]
    [t.start() for t in ts]
    [t.join() for t in ts]
    return results, errors


def repeat(n, fn):
    """Worker: call fn(cursor) n times, committing after each save (one counter's session)."""
    def worker(cur, c):
        out = []
        for _ in range(n):
            out.append(fn(cur))
            c.commit()
        return out
    return worker


def setup(cur, c, start_stock):
    cleanup(cur, c, quiet=True)
    cur.execute("""insert into public.product_master (id, product_name, gst_rate, mrp, is_active, branch_id)
                   values (%s,'TEST_CONC_PRODUCT',12,10,1,'MAIN_STORE')""", (PID,))
    cur.execute("""insert into public.stock_batches (id,product_id,batch_number,expiry_date,current_quantity,mrp,
                   purchase_rate,selling_rate,branch_id,financial_year,is_active)
                   values (%s,%s,%s,'12/30',%s,10,5,10,'MAIN_STORE',%s,1)""",
                ("CONC_" + PID, PID, BATCH, start_stock, FY))
    c.commit()


def cleanup(cur, c, quiet=False):
    c.rollback()
    cur.execute("delete from public.sales_items where product_id=%s", (PID,))
    cur.execute("delete from public.sales_invoices where terminal_id like 'TEST-%'")
    cur.execute("delete from public.purchase_items where product_id=%s", (PID,))
    cur.execute("delete from public.purchase_entries where terminal_id like 'TEST-%'")
    cur.execute("delete from public.stock_ledger where product_id=%s", (PID,))
    cur.execute("delete from public.stock_batches where product_id=%s", (PID,))
    cur.execute("delete from public.product_master where id=%s", (PID,))
    cur.execute("""delete from public.voucher_sequences where not exists (select 1 from public.sales_invoices)
                   and not exists (select 1 from public.purchase_entries)""")
    c.commit()
    if not quiet:
        print("cleanup done (test rows removed)")


def main():
    c = conn(); cur = c.cursor()
    try:
        # 1. concurrent sales
        setup(cur, c, 1000)
        res, err = run_parallel([repeat(10, lambda cu, t=t: sale(cu, f"TEST-{t:02d}")) for t in range(1, 7)])
        ok = [r for r in res if isinstance(r, dict)]
        cur.execute("select count(*), count(distinct entry_no) from public.sales_invoices where terminal_id like 'TEST-%'")
        total, uniq = cur.fetchone()
        check(not err, f"sales: no errors from 6 counters x 10 sales ({err[:1]})")
        check(total == 60 and uniq == 60, f"sales: 60 saved, {uniq} unique entry numbers")
        check(stock(cur) == 1000 - 60, f"sales: stock 1000 -> {stock(cur)} (expected 940)")

        # 2. concurrent purchases
        setup(cur, c, 0)
        res, err = run_parallel([repeat(5, lambda cu, t=t: purchase(cu, f"TEST-{t:02d}", 3)) for t in range(1, 5)])
        cur.execute("select count(*), count(distinct entry_no) from public.purchase_entries where terminal_id like 'TEST-%'")
        total, uniq = cur.fetchone()
        check(not err, f"purchases: no errors from 4 counters x 5 purchases ({err[:1]})")
        check(total == 20 and uniq == 20, f"purchases: 20 saved, {uniq} unique entry numbers")
        check(stock(cur) == 60, f"purchases: stock 0 -> {stock(cur)} (expected 60)")

        # 3. idempotency
        setup(cur, c, 100)
        key = f"CONC-IDEMP-{uuid.uuid4()}"
        res, err = run_parallel([repeat(1, lambda cu: sale(cu, "TEST-01", 1, key)) for _ in range(6)])
        cur.execute("select count(*) from public.sales_invoices where terminal_id like 'TEST-%'")
        check(cur.fetchone()[0] == 1, "idempotency: same request sent 6x at once created exactly 1 invoice")
        check(stock(cur) == 99, f"idempotency: stock charged once ({stock(cur)}, expected 99)")

        # 4. oversell
        setup(cur, c, 5)
        res, err = run_parallel([repeat(1, lambda cu: sale(cu, "TEST-02")) for _ in range(12)])
        okc = sum(1 for r in res if isinstance(r, dict) and r.get("success"))
        check(stock(cur) >= 0, f"oversell: stock never negative (final {stock(cur)})")
        check(okc <= 5, f"oversell: at most 5 of 12 racing sales accepted ({okc})")

        # 5. mixed
        setup(cur, c, 100)
        workers = [repeat(8, lambda cu: sale(cu, 'TEST-03')) for _ in range(3)] + [repeat(4, lambda cu: purchase(cu, 'TEST-04', 5)) for _ in range(2)]
        res, err = run_parallel(workers)
        bad = [r for r in res if not (isinstance(r, dict) and r.get("success"))]
        check(not err and not bad, f"mixed: no errors/rejections ({(err or bad)[:2]})")
        cur.execute("select count(*) from public.sales_invoices where terminal_id like 'TEST-%'")
        s_n = cur.fetchone()[0]
        cur.execute("select count(*) from public.purchase_entries where terminal_id like 'TEST-%'")
        p_n = cur.fetchone()[0]
        check(s_n == 24 and p_n == 8, f"mixed: {s_n}/24 sales and {p_n}/8 purchases saved")
        check(stock(cur) == 100 - s_n + 5 * p_n, f"mixed: stock {stock(cur)} = 100 - {s_n} sold + {5 * p_n} received")
    finally:
        cleanup(cur, c)
        c.close()
    print("\nRESULT:", "ALL CHECKS PASSED" if not fails else f"{len(fails)} CHECK(S) FAILED")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
