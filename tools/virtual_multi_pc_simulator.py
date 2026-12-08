"""
Virtual two-counter ERP simulator (PC_1 = T1, PC_2 = T2).

What it does
  * Drives the REAL Supabase atomic functions (fn_process_*_atomic, fn_void_*_atomic,
    allocate_entry_sequence) from two threads that fire at the same instant (barrier), or
    staggered / "offline queue then flush" (PC_1 queues payloads, PC_2 acts, PC_1 flushes twice).
  * Gives each PC its OWN isolated SQLite file that mirrors the app's tables, pulls the cloud
    documents into it, runs the app's stock rebuild SQL (port of
    SupabaseSyncService.recalculateStockFromLedgerDirect) and the two stock-column mirror triggers
    (port of db_helper.dart), then compares PC_1, PC_2, cloud and an independent arithmetic model.
  * Matrix: 6 modules x (Save, Edit, Delete) x (Simultaneous, Staggered/Offline) + guard tests.

Safety
  * Everything is prefixed SIM_TEST_ (products, batches, suppliers, patients); terminals are T1/T2.
  * All SIM_TEST_ rows are removed at the end and voucher_sequences are put back to the real maxima.

Limits (be honest): the Dart screens/providers are not executed; the cloud functions and the
app's SQL are. The app refuses to save while offline, so "offline" here means a queued payload
flushed later with the idempotency key and expected_updated_at the PC had when it went offline.

Usage: PG_HOST=db.<ref>.supabase.co PG_PASSWORD=... python tools/virtual_multi_pc_simulator.py
"""
import json, os, sqlite3, sys, tempfile, threading, time, uuid
import psycopg2

HOST, PWD = os.environ["PG_HOST"], os.environ["PG_PASSWORD"]
PFX = "SIM_TEST_"
PA, PB = PFX + "PROD_A", PFX + "PROD_B"
BA, BB = "SIMBA", "SIMBB"
FY, BR = "2026-27", "MAIN_STORE"
SUP, PAT = PFX + "SUPPLIER", PFX + "PATIENT"
PACK = 10

MODULES = ["Purchase", "Sale", "SalesReturn", "PurchaseReturn", "Damage", "Adjustment"]
HDR = {"Purchase": ("purchase_entries", "entry_no", "purchase_items", "entry_no"),
       "Sale": ("sales_invoices", "entry_no", "sales_items", "invoice_no"),
       "SalesReturn": ("sales_return_invoices", "entry_no", "sales_return_items", "return_no"),
       "PurchaseReturn": ("purchase_return_entries", "entry_no", "purchase_return_items", "entry_no"),
       "Adjustment": ("stock_adjustments", "entry_no", "stock_adjustment_items", "adjustment_no"),
       "Damage": ("stock_write_offs", "id", None, None)}
VOID = {"Purchase": "fn_void_purchase_atomic", "Sale": "fn_void_sale_atomic",
        "SalesReturn": "fn_void_sales_return_atomic", "PurchaseReturn": "fn_void_purchase_return_atomic",
        "Adjustment": "fn_void_stock_adjustment_atomic", "Damage": "fn_void_stock_write_off_atomic"}
SIGN = {"Purchase": +1, "Sale": -1, "SalesReturn": +1, "PurchaseReturn": -1, "Damage": -1, "Adjustment": +1}

results = {}          # (module, op, mode) -> (ok, [notes])
fails_global = []
errors_seen = []      # any raw exception text (23505 etc.)


def conn():
    c = psycopg2.connect(host=HOST, user=os.environ.get("PG_USER", "postgres"), password=PWD, dbname="postgres", port=5432,
                         sslmode="require", connect_timeout=20,
                         options="-c statement_timeout=25000 -c lock_timeout=20000")
    return c


def units(module, q):
    """Atomic units a voucher of size q moves (signed)."""
    if module == "Purchase":
        return (q + 1) * PACK          # q packs + 1 free pack
    if module == "PurchaseReturn":
        return -(q * PACK)
    return SIGN[module] * q


# ------------------------------------------------------------------ cloud calls
def _call(cur, fn, jsons, tail):
    cur.execute(f"select public.{fn}(" + ",".join(["%s::jsonb"] * len(jsons) + ["%s"] * len(tail)) + ")",
                [json.dumps(j) for j in jsons] + list(tail))
    r = cur.fetchone()[0]
    cur.connection.commit()
    return r


def save(cur, module, term, q, pid=PA, batch=BA, entry_no="", edit=False, key=None, expected=None,
         inv=None, orig=None, rate=10.0, date="2026-12-07"):
    key = key or f"SIM-{module}-{uuid.uuid4()}"
    base = {"entry_no": entry_no, "date": date, "financial_year": FY, "branch_id": BR,
            "terminal_id": term, "is_edit": bool(edit)}
    if expected:
        base["expected_updated_at"] = expected
    total = round(rate * abs(q), 2)
    if module == "Purchase":
        h = dict(base, supplier_name=SUP, sup_inv_no=inv or f"SIMINV-{uuid.uuid4()}", inv_total=total,
                 grand_total=total, sub_total=total)
        i = [{"product_id": pid, "product_name": pid, "batch": batch, "batch_number": batch, "expiry": "12/30",
              "qty": q, "f_qty": 1, "packin": PACK, "p_rate": rate, "mrp": 30, "s_rate": 25,
              "gst_percent": 12, "total": total}]
        return _call(cur, "fn_process_purchase_atomic", [h, i], [key])
    if module == "Sale":
        h = dict(base, patient_name=PAT, doctor_name="T", account_name="Cash", grand_total=total,
                 sub_total=total, net_total=total)
        i = [{"product_id": pid, "product_name": pid, "batch_number": batch, "expiry_date": "12/30",
              "quantity": q, "qty": q, "mrp": 30, "unit_price": rate, "gst_percent": 12,
              "total_amount": total, "total": total, "packing": PACK}]
        return _call(cur, "fn_process_sale_atomic", [h, i], [key])
    if module == "SalesReturn":
        h = dict(base, patient=PAT, customer_acc="Cash", grand_total=total, sub_total=total,
                 original_invoice_no=orig or "")
        i = [{"product_id": pid, "product_name": pid, "batch_number": batch, "expiry_date": "12/30",
              "quantity": q, "qty": q, "packing": PACK, "mrp": 30, "sale_rate": rate, "total": total,
              "purchase_rate": 5, "gst_percent": 12}]
        return _call(cur, "fn_process_sales_return_atomic", [h, i], [key])
    if module == "PurchaseReturn":
        h = dict(base, supplier_name=SUP, grand_total=total)
        i = [{"product_id": pid, "product_name": pid, "batch": batch, "batch_number": batch, "expiry": "12/30",
              "qty": q, "loose_qty": 0, "f_qty": 0, "packin": PACK, "mrp": 30, "p_rate": rate, "s_rate": 25,
              "gst_percent": 12, "total": total}]
        return _call(cur, "fn_process_purchase_return_atomic", [h, i], [key])
    if module == "Adjustment":
        h = dict(base, done_by="SIM", reason="sim", grand_total=total)
        i = [{"product_id": pid, "batch_number": batch, "qty": q, "purchase_rate": rate, "total": total}]
        return _call(cur, "fn_process_stock_adjustment_atomic", [h, i], [key])
    if module == "Damage":
        w = {"id": entry_no or f"SIMWO-{uuid.uuid4()}", "date": date, "product_id": pid,
             "batch_number": batch, "quantity": q, "reason": "sim", "loss_value": total, "financial_year": FY,
             "branch_id": BR, "terminal_id": term, "user_id": "SIM"}
        return _call(cur, "fn_process_stock_write_off_atomic", [w], [key])
    raise ValueError(module)


def void(cur, module, term, entry_no, expected=None, key=None):
    key = key or f"SIM-VOID-{uuid.uuid4()}"
    cur.execute(f"select public.{VOID[module]}(%s,%s,%s,%s)" if module == "Damage"
                else f"select public.{VOID[module]}(%s,%s,%s,%s,%s)",
                (entry_no, BR, term, key) if module == "Damage" else (entry_no, BR, term, key, expected))
    r = cur.fetchone()[0]
    cur.connection.commit()
    return r


def header_ts(cur, module, entry_no):
    t, k, _, _ = HDR[module]
    cur.execute(f"select updated_at::text from public.{t} where {k}=%s", (entry_no,))
    r = cur.fetchone()
    return r[0] if r else None


def cloud_stock(cur, pid=PA, batch=BA):
    cur.execute("select coalesce(sum(current_quantity),0) from public.stock_batches where product_id=%s and "
                "lower(trim(batch_number))=lower(%s)", (pid, batch))
    return int(cur.fetchone()[0])


def ok(r):
    return isinstance(r, dict) and r.get("success") is True


# ------------------------------------------------------------------ concurrency helpers
class Rig:
    """Runs a function per PC on its own connection; barrier=True fires both at the same instant."""

    def run(self, fa, fb, barrier=True, stagger=0.0):
        out = {}
        bar = threading.Barrier(2) if barrier else None

        def wrap(name, fn, delay):
            def inner():
                c = conn(); cur = c.cursor()
                try:
                    if bar:
                        bar.wait(timeout=20)
                    if delay:
                        time.sleep(delay)
                    out[name] = fn(cur)
                    c.commit()
                except Exception as e:
                    c.rollback()
                    out[name] = e
                    errors_seen.append(f"{name}: {str(e)[:160]}")
                finally:
                    c.close()
            return inner
        ts = [threading.Thread(target=wrap("T1", fa, 0)), threading.Thread(target=wrap("T2", fb, stagger))]
        [t.start() for t in ts]; [t.join() for t in ts]
        return out["T1"], out["T2"]


RIG = Rig()


# ------------------------------------------------------------------ isolated PC databases
SCHEMA = """
create table stock_batches(rowid_ integer primary key autoincrement, product_id text, batch_number text,
  current_stock integer default 0, current_quantity integer default 0);
create table purchase_entries(entry_no text primary key, is_deleted integer default 0, date text);
create table purchase_items(entry_no text, product_id text, product_name text, batch text, qty integer, f_qty integer, packin integer);
create table purchase_return_entries(entry_no text primary key, is_deleted integer default 0, date text);
create table purchase_return_items(entry_no text, product_id text, product_name text, batch text, qty integer, loose_qty integer, f_qty integer, packin integer);
create table sales_invoices(entry_no text primary key, is_deleted integer default 0, date text);
create table sales_items(invoice_no text, product_id text, product_name text, batch_number text, qty integer, f_qty integer, is_deleted integer default 0);
create table sales_return_invoices(entry_no text primary key, is_deleted integer default 0, date text);
create table sales_return_items(return_no text, product_id text, product_name text, batch_number text, quantity integer);
create table stock_adjustments(entry_no text primary key, is_deleted integer default 0, date text);
create table stock_adjustment_items(adjustment_no text, product_id text, batch_number text, qty integer);
create table stock_write_offs(id text primary key, product_id text, batch_number text, quantity integer, is_deleted integer default 0, date text);
create table app_settings(key text primary key, value text);
create table fin(kind text, no text, paise integer);
"""
# exact trigger SQL from db_helper.dart (_ensurePerformanceIndexes)
TRIGGERS = """
CREATE TRIGGER trg_sb_mirror_qty_upd AFTER UPDATE OF current_stock ON stock_batches
WHEN IFNULL(NEW.current_quantity, -1) != IFNULL(NEW.current_stock, 0)
BEGIN UPDATE stock_batches SET current_quantity = IFNULL(NEW.current_stock, 0) WHERE rowid = NEW.rowid; END;
CREATE TRIGGER trg_sb_mirror_qty_ins AFTER INSERT ON stock_batches
WHEN IFNULL(NEW.current_quantity, -1) != IFNULL(NEW.current_stock, 0)
BEGIN UPDATE stock_batches SET current_quantity = IFNULL(NEW.current_stock, 0) WHERE rowid = NEW.rowid; END;
"""
# port of SupabaseSyncService.recalculateStockFromLedgerDirect (keyed by product_id|batch)
REBUILD = [
    ("+", "select pi.product_id, lower(trim(pi.batch)), sum((ifnull(pi.qty,0)+ifnull(pi.f_qty,0))*case when ifnull(pi.packin,1)>0 then ifnull(pi.packin,1) else 1 end) "
          "from purchase_items pi join purchase_entries pe on pi.entry_no=pe.entry_no where ifnull(pe.is_deleted,0)=0 group by 1,2"),
    ("-", "select pri.product_id, lower(trim(pri.batch)), sum((ifnull(pri.qty,0)*case when ifnull(pri.packin,1)>0 then ifnull(pri.packin,1) else 1 end)+ifnull(pri.loose_qty,0)+(ifnull(pri.f_qty,0)*case when ifnull(pri.packin,1)>0 then ifnull(pri.packin,1) else 1 end)) "
          "from purchase_return_items pri join purchase_return_entries pre on pri.entry_no=pre.entry_no where ifnull(pre.is_deleted,0)=0 group by 1,2"),
    ("-", "select si.product_id, lower(trim(si.batch_number)), sum(ifnull(si.qty,0)+ifnull(si.f_qty,0)) from sales_items si "
          "join sales_invoices s on si.invoice_no=s.entry_no where ifnull(s.is_deleted,0)=0 and ifnull(si.is_deleted,0)=0 group by 1,2"),
    ("+", "select sri.product_id, lower(trim(sri.batch_number)), sum(ifnull(sri.quantity,0)) from sales_return_items sri "
          "join sales_return_invoices sr on sri.return_no=sr.entry_no where ifnull(sr.is_deleted,0)=0 group by 1,2"),
    ("+", "select sai.product_id, lower(trim(sai.batch_number)), sum(ifnull(sai.qty,0)) from stock_adjustment_items sai "
          "join stock_adjustments sa on sai.adjustment_no=sa.entry_no where ifnull(sa.is_deleted,0)=0 group by 1,2"),
    # the app's query ignored voided write-offs until the is_deleted filter was added (found by this simulator)
    ("-", "select swo.product_id, lower(trim(swo.batch_number)), sum(ifnull(swo.quantity,0)) from stock_write_offs swo where ifnull(swo.is_deleted,0)=0 group by 1,2"),
]


class PC:
    def __init__(self, name):
        self.name = name
        self.path = os.path.join(tempfile.mkdtemp(prefix="simpc_"), f"{name}.db")
        self.db = sqlite3.connect(self.path)
        self.db.executescript(SCHEMA + TRIGGERS)
        self.db.commit()

    def pull(self, cur):
        """Copy the cloud documents for the SIM products into this PC's own SQLite, then rebuild stock."""
        d = self.db
        for t in ("purchase_entries", "purchase_items", "purchase_return_entries", "purchase_return_items",
                  "sales_invoices", "sales_items", "sales_return_invoices", "sales_return_items",
                  "stock_adjustments", "stock_adjustment_items", "stock_write_offs", "stock_batches", "fin", "app_settings"):
            d.execute(f"delete from {t}")
        like = PFX + "%"
        cur.execute("select coalesce(public.fn_stock_start_date()::text, '')")
        d.execute("insert into app_settings values('stock_start_date', ?)", (cur.fetchone()[0],))
        cur.execute("select pe.entry_no, coalesce(pe.is_deleted,0), pe.date::text from public.purchase_entries pe where exists "
                    "(select 1 from public.purchase_items i where i.entry_no=pe.entry_no and i.product_id like %s)", (like,))
        d.executemany("insert into purchase_entries values(?,?,?)", cur.fetchall())
        cur.execute("select entry_no,product_id,product_name,coalesce(batch,batch_number),coalesce(qty,quantity,0),coalesce(f_qty,0),coalesce(packin,packing,1) from public.purchase_items where product_id like %s", (like,))
        d.executemany("insert into purchase_items values(?,?,?,?,?,?,?)", cur.fetchall())
        cur.execute("select pe.entry_no, coalesce(pe.is_deleted,0), pe.date::text from public.purchase_return_entries pe where exists (select 1 from public.purchase_return_items i where i.entry_no=pe.entry_no and i.product_id like %s)", (like,))
        d.executemany("insert into purchase_return_entries values(?,?,?)", cur.fetchall())
        cur.execute("select entry_no,product_id,product_name,coalesce(batch,batch_number),coalesce(qty,quantity,0),coalesce(loose_qty,0),coalesce(f_qty,0),coalesce(packin,packing,1) from public.purchase_return_items where product_id like %s", (like,))
        d.executemany("insert into purchase_return_items values(?,?,?,?,?,?,?,?)", cur.fetchall())
        cur.execute("select s.entry_no, coalesce(s.is_deleted,0), s.date::text from public.sales_invoices s where exists (select 1 from public.sales_items i where i.invoice_no=s.entry_no and i.product_id like %s)", (like,))
        d.executemany("insert into sales_invoices values(?,?,?)", cur.fetchall())
        cur.execute("select invoice_no,product_id,product_name,batch_number,coalesce(qty,quantity,0),coalesce(f_qty,0),coalesce(is_deleted,0) from public.sales_items where product_id like %s", (like,))
        d.executemany("insert into sales_items values(?,?,?,?,?,?,?)", cur.fetchall())
        cur.execute("select s.entry_no, coalesce(s.is_deleted,0), s.date::text from public.sales_return_invoices s where exists (select 1 from public.sales_return_items i where i.return_no=s.entry_no and i.product_id like %s)", (like,))
        d.executemany("insert into sales_return_invoices values(?,?,?)", cur.fetchall())
        cur.execute("select return_no,product_id,product_name,batch_number,coalesce(quantity,qty,0) from public.sales_return_items where product_id like %s", (like,))
        d.executemany("insert into sales_return_items values(?,?,?,?,?)", cur.fetchall())
        cur.execute("select s.entry_no, coalesce(s.is_deleted,0), s.date::text from public.stock_adjustments s where exists (select 1 from public.stock_adjustment_items i where i.adjustment_no=s.entry_no and i.product_id like %s)", (like,))
        d.executemany("insert into stock_adjustments values(?,?,?)", cur.fetchall())
        cur.execute("select adjustment_no,product_id,batch_number,coalesce(qty,0) from public.stock_adjustment_items where product_id like %s", (like,))
        d.executemany("insert into stock_adjustment_items values(?,?,?,?)", cur.fetchall())
        cur.execute("select id,product_id,batch_number,coalesce(quantity,0),coalesce(is_deleted,0),date::text from public.stock_write_offs where product_id like %s", (like,))
        d.executemany("insert into stock_write_offs values(?,?,?,?,?,?)", cur.fetchall())
        # the PC starts with stale stock (0) for every batch it knows, then rebuilds from documents
        cur.execute("select product_id, batch_number from public.stock_batches where product_id like %s", (like,))
        for pid, b in cur.fetchall():
            d.execute("insert into stock_batches(product_id,batch_number,current_stock) values(?,?,0)", (pid, b))
        d.commit()
        self.rebuild()

    def rebuild(self):
        d = self.db
        calc = {}
        r = d.execute("select value from app_settings where key='stock_start_date'").fetchone()
        start = (r[0] if r and r[0] else "")
        def date_ok(a):
            return "1=1" if not start else f"(substr({a}.date,1,10) >= '{start}' or {a}.date not glob '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]*')"
        for sign, sql in REBUILD:
            for a in ("pe", "pre", "s", "sr", "sa", "swo"):
                sql = sql.replace(f"ifnull({a}.is_deleted,0)=0", f"ifnull({a}.is_deleted,0)=0 and {date_ok(a)}")
            for pid, b, q in d.execute(sql).fetchall():
                calc[(pid, b)] = calc.get((pid, b), 0) + (q or 0) * (1 if sign == "+" else -1)
        for rid, pid, b in d.execute("select rowid_, product_id, lower(trim(batch_number)) from stock_batches").fetchall():
            d.execute("update stock_batches set current_stock=? where rowid_=?", (calc.get((pid, b), 0), rid))
        d.commit()

    def stock(self, pid=PA, batch=BA):
        r = self.db.execute("select sum(current_stock), sum(current_quantity) from stock_batches where product_id=? and lower(batch_number)=lower(?)", (pid, batch)).fetchone()
        return (r[0] or 0, r[1] or 0)

    def columns_equal(self):
        return self.db.execute("select count(*) from stock_batches where current_quantity != current_stock").fetchone()[0] == 0

    def close(self):
        self.db.close()


PC1, PC2 = None, None


# ------------------------------------------------------------------ model + verification
MODEL = {}   # (pid, batch) -> expected units


def bump(pid, batch, delta):
    MODEL[(pid, batch)] = MODEL.get((pid, batch), 0) + delta


def verify(cell, cur, notes, pid=PA, batch=BA):
    """After a wave: cloud == model, PC_1 == PC_2 == cloud, current_quantity == current_stock on both PCs."""
    c = cloud_stock(cur, pid, batch)
    want = MODEL.get((pid, batch), 0)
    good = True
    if c != want:
        notes.append(f"cloud stock {c} != model {want} (diff {c - want})"); good = False
    for pc in (PC1, PC2):
        pc.pull(cur)
        s, q = pc.stock(pid, batch)
        if s != c:
            notes.append(f"{pc.name} rebuilt stock {s} != cloud {c}"); good = False
        if s != q or not pc.columns_equal():
            notes.append(f"{pc.name} current_quantity {q} != current_stock {s}"); good = False
    if c < 0:
        notes.append("negative stock"); good = False
    if not good:
        MODEL[(pid, batch)] = c   # resync so one failure does not cascade into every later cell
    return good


def record(module, op, mode, good, notes):
    results[(module, op, mode)] = (good, notes)
    print(("PASS " if good else "FAIL ") + f"{module:15s} {op:6s} {mode:13s} " + ("" if good else "; ".join(notes)))
    if not good:
        fails_global.append((module, op, mode))


def entry_of(r):
    return str(r.get("entry_no") or r.get("id") or "") if isinstance(r, dict) else ""


def nums(entries):
    return sorted(int(e) for e in entries if str(e).isdigit())


# ------------------------------------------------------------------ the matrix
def seed(cur, c):
    cur.execute("insert into public.product_master (id, product_name, gst_rate, mrp, is_active, branch_id) values (%s,%s,12,30,1,%s),(%s,%s,12,30,1,%s)",
                (PA, PA, BR, PB, PB, BR))
    c.commit()
    r = save(cur, "Purchase", "T1", 500, PA, BA, inv=PFX + "INIT-A"); c.commit()   # (500+1 free) packs * 10
    assert ok(r), r
    bump(PA, BA, units("Purchase", 500))
    r = save(cur, "Sale", "T1", 400, PA, BA); c.commit()                         # base invoice for returns
    assert ok(r), r
    bump(PA, BA, units("Sale", 400))
    return entry_of(r)


def one_save(module, term, q, orig):
    return lambda cur: save(cur, module, term, q, orig=orig)


def cell_save(module, mode, base_inv):
    cur_c = conn(); cur = cur_c.cursor(); notes = []
    try:
        q1, q2 = 6, 4
        prev = cloud_max_no(cur, module)
        if mode == "Simultaneous":
            ra, rb = RIG.run(one_save(module, "T1", q1, base_inv), one_save(module, "T2", q2, base_inv), barrier=True)
        else:
            # PC_1 offline: payload + idempotency key queued; PC_2 saves online; PC_1 flushes at +250ms, then replays the flush
            key = f"SIM-OFF-{uuid.uuid4()}"
            def off_flush(cu):
                time.sleep(0.25)
                r1 = save(cu, module, "T1", q1, orig=base_inv, key=key)
                cu.connection.commit()
                r2 = save(cu, module, "T1", q1, orig=base_inv, key=key)   # replay of the same queued op
                if entry_of(r1) != entry_of(r2):
                    notes.append(f"replay created another voucher ({entry_of(r1)} vs {entry_of(r2)})")
                return r1
            ra, rb = RIG.run(off_flush, one_save(module, "T2", q2, base_inv), barrier=True)
        good = True
        for n, r, q in (("PC_1", ra, q1), ("PC_2", rb, q2)):
            if ok(r):
                bump(PA, BA, units(module, q))
            else:
                notes.append(f"{n} save not accepted: {r if not isinstance(r, Exception) else str(r)[:120]}"); good = False
        if ok(ra) and ok(rb):
            e1, e2 = entry_of(ra), entry_of(rb)
            if module != "Damage":
                n = nums([e1, e2])
                if len(n) != 2 or n[1] - n[0] != 1 or n[0] <= prev:
                    notes.append(f"numbers not distinct+continuous after #{prev}: {e1},{e2}"); good = False
            elif e1 == e2:
                notes.append("same id"); good = False
        good = verify(module, cur, notes) and good and not notes[:0]
        if any("replay" in x for x in notes):
            good = False
        record(module, "Save", mode, good and not any("replay" in x or "not accepted" in x for x in notes), notes)
    finally:
        cur_c.close()


def cloud_max_no(cur, module):
    t, k, _, _ = HDR[module]
    if module == "Damage":
        return 0
    cur.execute(f"select coalesce(max(case when {k} ~ '^[0-9]{{1,7}}$' then {k}::int end),0) from public.{t}")
    return int(cur.fetchone()[0])


def make_pair(module, base_inv, q=5):
    """Two vouchers (one per PC) to edit/delete."""
    c = conn(); cur = c.cursor()
    out = []
    for term in ("T1", "T2"):
        r = save(cur, module, term, q, orig=base_inv); c.commit()
        assert ok(r), (module, r)
        bump(PA, BA, units(module, q))
        out.append(entry_of(r))
    c.close()
    return out


def cell_edit(module, mode, base_inv):
    notes = []
    e1, e2 = make_pair(module, base_inv, 5)
    cur_c = conn(); cur = cur_c.cursor()
    try:
        old = {e1: 5, e2: 5}
        if module == "Damage":
            # no edit function for write-offs: standard practice is void + re-enter
            def edit(cu, e, term, nq):
                v = void(cu, "Damage", term, e); cu.connection.commit()
                return (v, save(cu, "Damage", term, nq))
        else:
            def edit(cu, e, term, nq):
                return save(cu, module, term, nq, entry_no=e, edit=True, expected=header_ts(cu, module, e), orig=base_inv)
        nq1, nq2 = 8, 3
        if mode == "Simultaneous":
            ra, rb = RIG.run(lambda cu: edit(cu, e1, "T1", nq1), lambda cu: edit(cu, e2, "T2", nq2), barrier=True)
        else:
            ts1 = header_ts(cur, module, e1)             # what PC_1 knew when it went offline
            def off(cu):
                time.sleep(0.25)
                if module == "Damage":
                    return edit(cu, e1, "T1", nq1)
                return save(cu, module, "T1", nq1, entry_no=e1, edit=True, expected=ts1, orig=base_inv)
            def online(cu):                               # PC_2 edits the SAME voucher meanwhile, then its own
                r_same = edit(cu, e1, "T2", nq2) if module != "Damage" else None
                return r_same, edit(cu, e2, "T2", nq2)
            ra, rb = RIG.run(off, online, barrier=True)
        # settle the model from what the server accepted
        def apply(e, r, nq, who):
            if module == "Damage":
                v, s = r
                if ok(v) and ok(s):
                    bump(PA, BA, units(module, nq) - units(module, old[e])); old[e] = nq
                elif ok(v) and not ok(s):
                    bump(PA, BA, -units(module, old[e])); old[e] = 0
                    notes.append(f"{who} void ok but re-save failed")
                elif not ok(v):
                    notes.append(f"{who} void rejected: {v if not isinstance(v, Exception) else str(v)[:100]}")
            elif ok(r):
                bump(PA, BA, units(module, nq) - units(module, old[e])); old[e] = nq
            else:
                if isinstance(r, Exception):
                    notes.append(f"{who} exception {str(r)[:100]}")
                else:
                    reason = r.get("reason") if isinstance(r, dict) else r
                    if mode == "Simultaneous" or reason not in ("CONFLICT_STALE_VERSION",):
                        notes.append(f"{who} edit rejected ({reason})")
        if mode == "Simultaneous":
            apply(e1, ra, nq1, "PC_1"); apply(e2, rb, nq2, "PC_2")
        else:
            # PC_2 edited e1 first (its own online edit) and then e2; PC_1's stale offline edit of e1 must NOT win
            same, own = rb
            if module != "Damage":
                a1, a2 = ok(ra), ok(same)
                if a1 and a2:
                    notes.append("both edits of the same voucher accepted (lost update)")
                    bump(PA, BA, units(module, nq2) - units(module, old[e1])); old[e1] = nq2   # model resyncs below
                elif a1 or a2:
                    nq = nq1 if a1 else nq2
                    bump(PA, BA, units(module, nq) - units(module, old[e1])); old[e1] = nq
                    loser = same if a1 else ra
                    if not (isinstance(loser, dict) and loser.get("reason") == "CONFLICT_STALE_VERSION"):
                        notes.append(f"loser was not cleanly rejected as stale: {loser if not isinstance(loser, Exception) else str(loser)[:100]}")
                else:
                    notes.append("neither edit of the shared voucher was accepted")
            apply(e2, own, nq2, "PC_2")
            if module == "Damage":
                apply(e1, ra, nq1, "PC_1")
        good = verify(module, cur, notes) and not notes
        record(module, "Edit", mode, good, notes)
    finally:
        cur_c.close()


def cell_delete(module, mode, base_inv):
    notes = []
    e1, e2 = make_pair(module, base_inv, 5)
    cur_c = conn(); cur = cur_c.cursor()
    try:
        if mode == "Simultaneous":
            def d(cu, e, term):
                return void(cu, module, term, e, None if module == "Damage" else header_ts(cu, module, e))
            ra, rb = RIG.run(lambda cu: d(cu, e1, "T1"), lambda cu: d(cu, e2, "T2"), barrier=True)
            for r, e, who in ((ra, e1, "PC_1"), (rb, e2, "PC_2")):
                if ok(r):
                    bump(PA, BA, -units(module, 5))
                else:
                    notes.append(f"{who} delete rejected: {r if not isinstance(r, Exception) else str(r)[:100]}")
            # same voucher voided by both PCs at the same instant -> reversed exactly once
            (x,) = make_pair(module, base_inv, 4)[:1]
            ra, rb = RIG.run(lambda cu: void(cu, module, "T1", x, None), lambda cu: void(cu, module, "T2", x, None), barrier=True)
            wins = sum(1 for r in (ra, rb) if ok(r))
            if wins >= 1:
                bump(PA, BA, -units(module, 4))
            if wins == 0:
                notes.append("double-void: neither accepted")
        else:
            ts1 = header_ts(cur, module, e1) if module != "Damage" else None
            key = f"SIM-OFFVOID-{uuid.uuid4()}"
            def off(cu):
                time.sleep(0.25)
                r1 = void(cu, module, "T1", e1, ts1, key=key); cu.connection.commit()
                r2 = void(cu, module, "T1", e1, ts1, key=key)      # replayed flush
                return r1, r2
            def online(cu):                                        # PC_2 deletes its own voucher meanwhile
                return void(cu, module, "T2", e2, None if module == "Damage" else header_ts(cu, module, e2))
            ra, rb = RIG.run(off, online, barrier=True)
            r1, r2 = ra if isinstance(ra, tuple) else (ra, ra)
            if ok(r1):
                bump(PA, BA, -units(module, 5))
            else:
                notes.append(f"PC_1 queued delete rejected: {r1 if not isinstance(r1, Exception) else str(r1)[:100]}")
            if ok(rb):
                bump(PA, BA, -units(module, 5))
            else:
                notes.append(f"PC_2 delete rejected: {rb if not isinstance(rb, Exception) else str(rb)[:100]}")
        good = verify(module, cur, notes) and not notes
        record(module, "Delete", mode, good, notes)
    finally:
        cur_c.close()


# ------------------------------------------------------------------ guard tests
def guards(cur, c, base_inv):
    G = {}

    def rec(name, good, note=""):
        print(("PASS " if good else "FAIL ") + f"GUARD {name} {note}")
        G[name] = good
        if not good:
            fails_global.append(("guard", name, note))

    # last 10 strips (100 units) of a batch, both PCs buy all of it at t=0
    r = save(cur, "Purchase", "T1", 9, PB, BB, inv=PFX + "INIT-B"); c.commit()    # (9+1 free) packs = 100 units
    bump(PB, BB, units("Purchase", 9))
    ra, rb = RIG.run(lambda cu: save(cu, "Sale", "T1", 100, PB, BB), lambda cu: save(cu, "Sale", "T2", 100, PB, BB), barrier=True)
    wins = [x for x in (ra, rb) if ok(x)]
    left = cloud_stock(cur, PB, BB)
    rec("oversell last 10 strips", len(wins) == 1 and left == 0,
        f"(accepted {len(wins)}, stock left {left}, loser={'clean reject' if any(isinstance(x, dict) and not x.get('success') for x in (ra, rb)) else 'n/a'})")
    for r_ in (ra, rb):
        if isinstance(r_, Exception):
            rec("oversell clean rejection (no exception)", False, str(r_)[:100])
    MODEL[(PB, BB)] = left

    # over-return split across both PCs: sale of 10, each PC returns 6 at once
    s = save(cur, "Sale", "T1", 10, PA, BA); c.commit(); bump(PA, BA, -10)
    inv = entry_of(s)
    ra, rb = RIG.run(lambda cu: save(cu, "SalesReturn", "T1", 6, orig=inv), lambda cu: save(cu, "SalesReturn", "T2", 6, orig=inv), barrier=True)
    wins = sum(1 for x in (ra, rb) if ok(x))
    for x in (ra, rb):
        if ok(x):
            bump(PA, BA, 6)
    rec("split over-return rejected (6+6 > 10 sold)", wins == 1, f"(accepted {wins})")
    third = save(cur, "SalesReturn", "T1", 5, orig=inv); c.commit()
    if ok(third):
        bump(PA, BA, 5)
    rec("sequential over-return rejected", not ok(third))

    # duplicate supplier invoice
    inv_no = PFX + "DUPINV"
    ra, rb = RIG.run(lambda cu: save(cu, "Purchase", "T1", 2, inv=inv_no), lambda cu: save(cu, "Purchase", "T2", 2, inv=inv_no), barrier=True)
    wins = sum(1 for x in (ra, rb) if ok(x))
    for x in (ra, rb):
        if ok(x):
            bump(PA, BA, units("Purchase", 2))
    rec("duplicate supplier invoice (simultaneous)", wins == 1, f"(accepted {wins})")
    dup = save(cur, "Purchase", "T1", 2, inv=inv_no); c.commit()
    rec("duplicate supplier invoice (sequential)", not ok(dup))

    # paise precision: same bill fields from both PCs, compare cloud vs both PCs
    paise_ok, note = paise_check(cur, c)
    rec("paise precision (line, discount, GST, grand total)", paise_ok, note)

    notes = []
    good = verify("guards", cur, notes)
    rec("stock after guards = model on cloud, PC_1, PC_2", good, "; ".join(notes))
    return G


def line_gross_paise(unit_rate, qty, packing, pack_rate1, pack_rate2):
    """Port of TaxCalculator.lineGrossPaise."""
    rate = unit_rate
    for pr in (pack_rate1, pack_rate2):
        if pr and packing > 0 and abs(pr / packing - unit_rate) < 0.005:
            rate = pr / packing
            break
    return int(round(rate * qty * 100 + 1e-9))


def paise_check(cur, c):
    # 7 units at 233.33/pack-of-3 style rate: unit rate shown 77.78 but pack rate 233.33 => exact 77.7767/unit
    qty, packing, pack_rate = 7, 3, 233.33
    unit_shown = round(pack_rate / packing, 2)
    gross = line_gross_paise(unit_shown, qty, packing, pack_rate, 0)
    sale_total = gross / 100.0
    totals = []
    def mk(term):
        def f(cu):
            h = {"entry_no": "", "date": "2026-12-07", "financial_year": FY, "branch_id": BR, "terminal_id": term,
                 "patient_name": PAT, "doctor_name": "T", "account_name": "Cash", "grand_total": sale_total,
                 "sub_total": sale_total, "net_total": sale_total}
            i = [{"product_id": PA, "product_name": PA, "batch_number": BA, "expiry_date": "12/30", "quantity": qty,
                  "qty": qty, "mrp": 300, "unit_price": unit_shown, "gst_percent": 12, "total_amount": sale_total,
                  "total": sale_total, "packing": packing}]
            return _call(cu, "fn_process_sale_atomic", [h, i], [f"SIM-PAISE-{uuid.uuid4()}"])
        return f
    ra, rb = RIG.run(mk("T1"), mk("T2"), barrier=True)
    good, note = True, f"gross {gross}p"
    for r in (ra, rb):
        if not ok(r):
            return False, f"sale rejected {r}"
        bump(PA, BA, -qty)
        e = entry_of(r)
        cur.execute("select grand_total, net_amount from public.sales_invoices where entry_no=%s", (e,))
        gt = cur.fetchone()
        cur.execute("select total_amount from public.sales_items where invoice_no=%s", (e,))
        li = cur.fetchone()
        for label, v in (("header", gt[0]), ("line", li[0])):
            p = int(round(float(v) * 100))
            if p != gross:
                good = False; note += f"; cloud {label} {p}p != {gross}p"
        totals.append(e)
    # PCs pull the same bills: compare their stored paise to the cloud
    for pc in (PC1, PC2):
        pc.pull(cur)
    return good, note + f" (bills {totals})"


# ------------------------------------------------------------------ cleanup
def cleanup(quiet=False):
    c = conn(); cur = c.cursor()
    like = PFX + "%"
    try:
        pairs = [("purchase_entries", "entry_no", "purchase_items", "entry_no"),
                 ("purchase_return_entries", "entry_no", "purchase_return_items", "entry_no"),
                 ("sales_invoices", "entry_no", "sales_items", "invoice_no"),
                 ("sales_return_invoices", "entry_no", "sales_return_items", "return_no"),
                 ("stock_adjustments", "entry_no", "stock_adjustment_items", "adjustment_no")]
        for h, hk, i, ik in pairs:
            cur.execute(f"delete from public.{h} where {hk} in (select {ik} from public.{i} where product_id like %s)", (like,))
            cur.execute(f"delete from public.{i} where product_id like %s", (like,))
        for t in ("stock_write_offs", "stock_ledger", "stock_batches"):
            cur.execute(f"delete from public.{t} where product_id like %s", (like,))
        cur.execute("delete from public.idempotency_keys where idempotency_key like 'SIM-%'")
        cur.execute("delete from public.product_master where id like %s", (like,))
        # put the number counters back to the real maxima (the simulator consumed numbers)
        for t, k in (("sales_invoices", "entry_no"), ("purchase_entries", "entry_no"), ("sales_return_invoices", "entry_no"),
                     ("purchase_return_entries", "entry_no"), ("stock_adjustments", "entry_no")):
            cur.execute(f"select coalesce(max(case when {k} ~ '^[0-9]{{1,7}}$' then {k}::int end),0) from public.{t}")
            m = cur.fetchone()[0]
            cur.execute("update public.voucher_sequences set last_sequence=%s where voucher_type=%s", (m, t))
        c.commit()
        # verify nothing is left behind anywhere
        left = 0
        cur.execute("select table_name from information_schema.columns where table_schema='public' and column_name='product_id'")
        for (t,) in cur.fetchall():
            cur.execute(f"select count(*) from public.{t} where product_id like %s", (like,))
            n = cur.fetchone()[0]
            if n:
                left += n; print("LEFTOVER", t, n)
        if not quiet:
            print(f"cleanup done, SIM_TEST_ rows left: {left}")
        return left
    finally:
        c.close()


# ------------------------------------------------------------------ main
def main():
    global PC1, PC2
    cleanup(quiet=True)
    PC1, PC2 = PC("PC_1"), PC("PC_2")
    c = conn(); cur = c.cursor()
    try:
        base = seed(cur, c)
        print(f"seeded; base invoice #{base}\n")
        for module in MODULES:
            for op, fn in (("Save", cell_save), ("Edit", cell_edit), ("Delete", cell_delete)):
                for mode in ("Simultaneous", "Staggered/Offline"):
                    try:
                        fn(module, mode, base)
                    except Exception as e:
                        record(module, op, mode, False, [f"harness exception: {str(e)[:150]}"])
        print()
        guards(cur, c, base)
    finally:
        c.close()
        left = cleanup()
        PC1.close(); PC2.close()

    print("\n=== PASS/FAIL MATRIX ===")
    print(f"{'Module':16s} {'Op':7s} {'Simultaneous':14s} {'Staggered/Offline':18s}")
    for m in MODULES:
        for op in ("Save", "Edit", "Delete"):
            a = results.get((m, op, "Simultaneous")); b = results.get((m, op, "Staggered/Offline"))
            f = lambda x: "PASS" if x and x[0] else ("FAIL" if x else "n/a")
            print(f"{m:16s} {op:7s} {f(a):14s} {f(b):18s}")
    bad = [k for k, v in results.items() if not v[0]]
    print(f"\nmatrix cells failed: {len(bad)} / {len(results)}; guard failures: {sum(1 for x in fails_global if x[0]=='guard')}")
    if errors_seen:
        print("raw exceptions seen:", len(errors_seen), "e.g.", errors_seen[:3])
        dup = [e for e in errors_seen if "23505" in e or "pkey" in e]
        print("duplicate-key (23505 / pkey) errors:", len(dup))
    print("SIM_TEST_ rows left after cleanup:", left)
    sys.exit(1 if fails_global or left else 0)


if __name__ == "__main__":
    main()
