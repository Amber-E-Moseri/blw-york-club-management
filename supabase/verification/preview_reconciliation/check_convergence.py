#!/usr/bin/env python3
"""Read-only convergence checker.

Usage:
  python3 -I check_convergence.py <target_db> <given_db> [--rpcs FILE]

  target_db  reference schema (the converged shape), e.g. candidate_check
  given_db   database being checked for convergence, e.g. preview_rehearsal

Reports:
  (a) tables/views present in target but missing in given
  (b) tables/views present in given but missing in target; compared with the
      19 certification-only tables the owner approved keeping
  (c) RLS enabled / forced state of every public table on both sides
  (d) every application RPC (from app_rpcs.txt) on the given DB, with its
      argument signature(s)
  (e) every trigger (public and auth schemas) on both sides

Only SELECT statements are issued. Exit code 0 = no differences in (a), (b),
(c), (d), (e); 1 = differences found; 2 = connection or usage error.
"""
import os
import subprocess
import sys

PG = os.environ.get("PG_URL", "postgresql://postgres:postgres@127.0.0.1:58322")
DEFAULT_RPCS = "/tmp/claude-0/-home-user-blw-york-club-management/b090dd3f-0727-5701-9c53-74bcb8551ce8/scratchpad/app_rpcs.txt"

APPROVED_CERT_ONLY = [
    "audience_publications",
    "audience_snapshots",
    "bsc_assignment_audit",
    "cell_admin_audit",
    "communication_audit",
    "communication_deliveries",
    "communication_messages",
    "communication_recipients",
    "contact_attribution_audit",
    "fellowships",
    "identity_claims",
    "identity_read_audit",
    "identity_review_audit",
    "leadership_release_audit",
    "member_cell_audit",
    "member_status_audit",
    "person_identity_audit",
    "profile_approval_audit",
    "profile_link_audit",
]


def q(db, sql):
    r = subprocess.run(
        ["psql", f"{PG}/{db}", "-X", "-At", "-F", "\t", "-v", "ON_ERROR_STOP=1", "-c", sql],
        capture_output=True, text=True,
    )
    if r.returncode != 0:
        sys.stderr.write(f"psql failed on {db}: {r.stderr}\n")
        sys.exit(2)
    return [line.split("\t") for line in r.stdout.splitlines() if line != ""]


def relations(db):
    rows = q(db, """
        select c.relname, c.relkind
        from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public' and c.relkind in ('r','p','v','m')
        order by 1""")
    tables = {r[0] for r in rows if r[1] in ("r", "p")}
    views = {r[0] for r in rows if r[1] in ("v", "m")}
    return tables, views


def rls(db):
    rows = q(db, """
        select c.relname, c.relrowsecurity::text, c.relforcerowsecurity::text
        from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public' and c.relkind in ('r','p')
        order by 1""")
    return {r[0]: (r[1] == "true", r[2] == "true") for r in rows}


def functions(db):
    rows = q(db, """
        select p.proname, pg_get_function_identity_arguments(p.oid)
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
        order by 1, 2""")
    out = {}
    for name, args in rows:
        out.setdefault(name, []).append(args)
    return out


def triggers(db):
    rows = q(db, """
        select n.nspname || '.' || c.relname || '.' || t.tgname
        from pg_trigger t
        join pg_class c on c.oid = t.tgrelid
        join pg_namespace n on n.oid = c.relnamespace
        where not t.tgisinternal and n.nspname in ('public','auth')
        order by 1""")
    return {r[0] for r in rows}


def read_rpcs(path):
    with open(path) as fh:
        return [line.strip() for line in fh if line.strip()]


def fmt(items):
    return ", ".join(sorted(items)) if items else "(none)"


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    rpc_file = DEFAULT_RPCS
    if "--rpcs" in sys.argv:
        rpc_file = sys.argv[sys.argv.index("--rpcs") + 1]
        args = [a for a in args if a != rpc_file]
    if len(args) != 2:
        sys.stderr.write(__doc__)
        return 2
    target, given = args
    diffs = 0

    t_tables, t_views = relations(target)
    g_tables, g_views = relations(given)
    t_rel = t_tables | t_views
    g_rel = g_tables | g_views

    print(f"TARGET = {target}  ({len(t_tables)} tables, {len(t_views)} views)")
    print(f"GIVEN  = {given}  ({len(g_tables)} tables, {len(g_views)} views)")
    print()

    # (a) present in target, missing in given
    miss_t = t_tables - g_tables
    miss_v = t_views - g_views
    print("(a) in TARGET, missing in GIVEN")
    print(f"    tables ({len(miss_t)}): {fmt(miss_t)}")
    print(f"    views  ({len(miss_v)}): {fmt(miss_v)}")
    diffs += len(miss_t) + len(miss_v)
    print()

    # (b) present in given, missing in target
    extra_t = g_tables - t_tables
    extra_v = g_views - t_views
    print("(b) in GIVEN, missing in TARGET")
    print(f"    tables ({len(extra_t)}): {fmt(extra_t)}")
    print(f"    views  ({len(extra_v)}): {fmt(extra_v)}")
    approved = set(APPROVED_CERT_ONLY)
    if extra_t == approved and not extra_v:
        print(f"    -> matches the {len(approved)} approved certification-only tables exactly")
    else:
        unexpected = (extra_t | extra_v) - approved
        absent = approved - (extra_t | extra_v)
        print(f"    -> DOES NOT match the {len(approved)} approved certification-only tables")
        print(f"       unexpected extras: {fmt(unexpected)}")
        print(f"       approved but absent: {fmt(absent)}")
        diffs += len(unexpected) + len(absent)
    print()

    # (c) RLS state of every public table on both sides
    t_rls, g_rls = rls(target), rls(given)
    print("(c) RLS on public tables (rls_enabled / force_rls)")
    only_t = sorted(set(t_rls) - set(g_rls))
    only_g = sorted(set(g_rls) - set(t_rls))
    mismatch = sorted(n for n in set(t_rls) & set(g_rls) if t_rls[n] != g_rls[n])
    print(f"    tables only in TARGET: {fmt(only_t)}")
    print(f"    tables only in GIVEN:  {fmt(only_g)}")
    print(f"    RLS state mismatches ({len(mismatch)}):")
    for n in mismatch:
        tr, tf = t_rls[n]
        gr, gf = g_rls[n]
        print(f"      {n}: target rls={tr} force={tf} | given rls={gr} force={gf}")
    if not mismatch:
        print("      (none)")
    enabled_t = sum(1 for v in t_rls.values() if v[0])
    enabled_g = sum(1 for v in g_rls.values() if v[0])
    print(f"    rls enabled count: target {enabled_t}/{len(t_rls)}, given {enabled_g}/{len(g_rls)}")
    diffs += len(only_t) + len(only_g) + len(mismatch)
    print()

    # (d) application RPCs on GIVEN
    rpcs = read_rpcs(rpc_file)
    g_fns = functions(given)
    t_fns = functions(target)
    print(f"(d) application RPCs ({len(rpcs)} from {rpc_file}) on GIVEN")
    missing_rpcs = []
    for name in rpcs:
        if name in g_fns:
            for sig in g_fns[name]:
                print(f"    OK      {name}({sig})")
        else:
            missing_rpcs.append(name)
            tsig = t_fns.get(name)
            tnote = f"  [target has: {'; '.join('(' + a + ')' for a in tsig)}]" if tsig else "  [also absent on target]"
            print(f"    MISSING {name}{tnote}")
    print(f"    missing on GIVEN: {len(missing_rpcs)}")
    diffs += len(missing_rpcs)
    print()

    # (e) triggers on both sides
    t_trg, g_trg = triggers(target), triggers(given)
    print("(e) triggers (public and auth schemas)")
    print(f"    in TARGET, missing in GIVEN ({len(t_trg - g_trg)}):")
    for n in sorted(t_trg - g_trg):
        print(f"      {n}")
    print(f"    in GIVEN, missing in TARGET ({len(g_trg - t_trg)}):")
    for n in sorted(g_trg - t_trg):
        print(f"      {n}")
    print(f"    present on both sides: {len(t_trg & g_trg)}")
    diffs += len(t_trg ^ g_trg)
    print()

    print(f"TOTAL DIFFERENCES: {diffs}")
    return 1 if diffs else 0


if __name__ == "__main__":
    sys.exit(main())
