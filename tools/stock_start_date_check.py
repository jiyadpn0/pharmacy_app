"""
Checks the stock start date rule on the cloud (entries dated before it never change stock).
Uses the SIM_TEST_ sandbox from virtual_multi_pc_simulator.py and restores the setting afterwards.
Usage: PG_HOST=... PG_USER=... PG_PASSWORD=... python tools/stock_start_date_check.py
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import virtual_multi_pc_simulator as sim
from virtual_multi_pc_simulator import (conn, save, void, ok, entry_of, header_ts, cloud_stock, units, PA, BA,
                                        MODULES, HDR)

START, OLD, NEW = "2026-12-01", "2026-11-15", "2026-12-07"
fails = []


def check(good, msg):
    print(("PASS  " if good else "FAIL  ") + msg)
    if not good:
        fails.append(msg)


def ledger_rows(cur, key):
    cur.execute("select count(*) from public.stock_ledger where idempotency_key like %s", (key + "%",))
    return cur.fetchone()[0]


def is_deleted(cur, module, e):
    t, k, _, _ = HDR[module]
    cur.execute(f"select coalesce(is_deleted,0) from public.{t} where {k}=%s", (e,))
    r = cur.fetchone()
    return None if r is None else int(r[0])


def pcs_match(cur, label):
    """Both isolated PCs rebuild stock from their pulled documents with the app's rule; must equal the cloud."""
    want = cloud_stock(cur)
    for pc in (sim.PC1, sim.PC2):
        pc.pull(cur)
        st, q = pc.stock()
        check(st == want and st == q and pc.columns_equal(), f"{label}: {pc.name} rebuilt stock {st} == cloud {want}")


def main():
    sim.PC1, sim.PC2 = sim.PC("PC_1"), sim.PC("PC_2")
    sim.cleanup(quiet=True)
    c = conn(); cur = c.cursor()
    cur.execute("select value from public.app_settings where key='stock_start_date'")
    prev = cur.fetchone(); prev = prev[0] if prev else ""
    try:
        cur.execute("select public.fn_set_stock_start_date(%s,'sim')", (START,)); c.commit()
        cur.execute("insert into public.product_master (id, product_name, gst_rate, mrp, is_active, branch_id) values (%s,%s,12,30,1,'MAIN_STORE')", (PA, PA)); c.commit()
        r = save(cur, "Purchase", "T1", 100, PA, BA, inv=sim.PFX + "INIT", date=NEW)
        check(ok(r), "new-dated opening purchase accepted")
        base = entry_of(save(cur, "Sale", "T1", 400, PA, BA, date=NEW))
        want = cloud_stock(cur)
        check(want == units("Purchase", 100) - 400, f"new-dated entries move stock ({want})")

        olds = {}
        for m in MODULES:
            before = cloud_stock(cur)
            big = 999999 if m in ("Sale", "PurchaseReturn", "Damage") else 7
            key = f"SIM-OLD-{m}-{sim.uuid.uuid4()}"
            r = save(cur, m, "T1", big if m == "Sale" else 7, orig=base, date=OLD, key=key)
            e = entry_of(r)
            olds[m] = e
            check(ok(r), f"{m}: old-dated entry accepted" + ("" if ok(r) else f" ({r})"))
            check(cloud_stock(cur) == before, f"{m}: old-dated entry left stock unchanged")
            check(header_ts(cur, m, e) is not None, f"{m}: old-dated entry is recorded (for accounts)")
            check(ledger_rows(cur, key) == 0, f"{m}: no stock ledger rows for the old-dated entry")

        pcs_match(cur, "with old-dated entries present")

        # edit / delete of old-dated entries keep stock unchanged
        for m in MODULES:
            e = olds[m]
            before = cloud_stock(cur)
            if m != "Damage":
                r = save(cur, m, "T1", 3, entry_no=e, edit=True, expected=header_ts(cur, m, e), orig=base, date=OLD)
                check(ok(r), f"{m}: edit of old-dated entry accepted" + ("" if ok(r) else f" ({r})"))
                check(cloud_stock(cur) == before, f"{m}: edit of old-dated entry left stock unchanged")
                # crossing the start date is refused
                r = save(cur, m, "T1", 3, entry_no=e, edit=True, expected=header_ts(cur, m, e), orig=base, date=NEW)
                check(isinstance(r, dict) and r.get("reason") == "STOCK_START_DATE_CROSSED", f"{m}: edit across the start date refused")
            r = void(cur, m, "T1", e, None if m == "Damage" else header_ts(cur, m, e))
            check(ok(r), f"{m}: delete of old-dated entry accepted" + ("" if ok(r) else f" ({r})"))
            check(cloud_stock(cur) == before, f"{m}: delete of old-dated entry left stock unchanged")
            check(is_deleted(cur, m, e) == 1, f"{m}: old-dated entry marked deleted")

        # new-dated entries still behave exactly as before (save, edit, delete)
        for m in MODULES:
            before = cloud_stock(cur)
            r = save(cur, m, "T1", 5, orig=base, date=NEW); e = entry_of(r)
            check(ok(r) and cloud_stock(cur) == before + units(m, 5), f"{m}: new-dated save moves stock by {units(m, 5)}")
            if m != "Damage":
                r = save(cur, m, "T1", 8, entry_no=e, edit=True, expected=header_ts(cur, m, e), orig=base, date=NEW)
                check(ok(r) and cloud_stock(cur) == before + units(m, 8), f"{m}: new-dated edit moves stock to {units(m, 8)}")
            r = void(cur, m, "T1", e, None if m == "Damage" else header_ts(cur, m, e))
            check(ok(r) and cloud_stock(cur) == before, f"{m}: new-dated delete restores stock")

        pcs_match(cur, "after old-dated edits/deletes and new-dated entries")

        # clearing the date switches the rule off: old-dated entries move stock again
        cur.execute("select public.fn_set_stock_start_date('', 'sim')"); c.commit()
        before = cloud_stock(cur)
        r = save(cur, "Adjustment", "T1", 11, date=OLD)
        check(ok(r) and cloud_stock(cur) == before + 11, "with no start date set, an old-dated entry changes stock as before")
        pcs_match(cur, "with no start date set")
    finally:
        c.rollback()
        cur.execute("select public.fn_set_stock_start_date(%s,'sim-restore')", (prev,)); c.commit()
        c.close()
        left = sim.cleanup()
    print("\nRESULT:", "ALL CHECKS PASSED" if not fails and not left else f"{len(fails)} CHECK(S) FAILED, {left} rows left")
    sys.exit(1 if fails or left else 0)


if __name__ == "__main__":
    main()
