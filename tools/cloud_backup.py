r"""
PharmaPro cloud backup: copies every table of the Supabase project to local CSV files,
with a manifest (row counts + SHA-256 per file) so a backup can be verified later.
Supabase's Free plan has no automatic backups, so run this daily (see schedule note below).

Usage (PowerShell):
  $env:PG_HOST="db.<project-ref>.supabase.co"; $env:PG_PASSWORD="<db password>"
  python tools/cloud_backup.py [output_folder] [keep_last]
Defaults: output_folder = Documents\backups\cloud, keep_last = 14

Verify an existing backup without touching the cloud:
  python tools/cloud_backup.py --verify <backup_folder>

Schedule daily (Windows Task Scheduler): run the first command above in a .bat that sets the
two variables, then "python tools\cloud_backup.py". Keep the .bat private (it holds the password).
Requires: pip install psycopg2-binary
"""
import csv, datetime, hashlib, io, json, os, shutil, sys


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify(folder):
    man = json.load(open(os.path.join(folder, "manifest.json"), encoding="utf-8"))
    bad = 0
    for t, info in man["tables"].items():
        p = os.path.join(folder, t + ".csv")
        ok = os.path.exists(p) and sha256(p) == info["sha256"]
        if not ok:
            bad += 1
            print("CORRUPT/MISSING:", t)
    print(f"verified {len(man['tables'])} tables from {man['created']}: {'OK' if not bad else str(bad) + ' PROBLEM(S)'}")
    return bad == 0


def backup(out_root, keep):
    import psycopg2
    conn = psycopg2.connect(host=os.environ["PG_HOST"], user="postgres", password=os.environ["PG_PASSWORD"],
                            dbname="postgres", port=5432, sslmode="require", connect_timeout=20)
    conn.set_session(readonly=True)  # a backup must never be able to change data
    cur = conn.cursor()
    stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    folder = os.path.join(out_root, "cloud_" + stamp)
    os.makedirs(folder)
    cur.execute("select table_name from information_schema.tables where table_schema='public' and table_type='BASE TABLE' order by 1")
    tables = [r[0] for r in cur.fetchall()]
    manifest = {"created": datetime.datetime.now().isoformat(timespec="seconds"), "host": os.environ["PG_HOST"], "tables": {}}
    for t in tables:
        path = os.path.join(folder, t + ".csv")
        with open(path, "w", encoding="utf-8", newline="") as f:
            cur.copy_expert(f'COPY (SELECT * FROM public."{t}") TO STDOUT WITH CSV HEADER', f)
        cur.execute(f'select count(*) from public."{t}"')
        manifest["tables"][t] = {"rows": cur.fetchone()[0], "sha256": sha256(path)}
    conn.close()
    json.dump(manifest, open(os.path.join(folder, "manifest.json"), "w", encoding="utf-8"), indent=1)
    ok = verify(folder)
    # retention: keep the newest N complete backups
    old = sorted(d for d in os.listdir(out_root) if d.startswith("cloud_"))
    for d in old[:-keep]:
        shutil.rmtree(os.path.join(out_root, d), ignore_errors=True)
    total = sum(v["rows"] for v in manifest["tables"].values())
    print(f"cloud backup saved: {folder}  ({len(tables)} tables, {total} rows)")
    return ok


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--verify":
        sys.exit(0 if verify(sys.argv[2]) else 1)
    root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.expanduser("~"), "Documents", "backups", "cloud")
    os.makedirs(root, exist_ok=True)
    sys.exit(0 if backup(root, int(sys.argv[2]) if len(sys.argv) > 2 else 14) else 1)
