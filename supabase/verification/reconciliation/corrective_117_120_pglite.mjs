// Corrective increment 117-120 on PGlite (full chain). Each defect is reproduced on the 073 state first, then the
// migrations are applied and the same seeded rows are checked again. Positive and negative controls for:
// BSC updates (117), confession privacy (118), signup identity linking (119), membership status authority (120).
// Run: PGLITE_MODULE=file:///<path>/node_modules/@electric-sql/pglite/dist/index.js node supabase/verification/reconciliation/corrective_117_120_pglite.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { openReplay, attempt } from '../pglite_replay.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const migDir = path.join(here, '..', '..', 'migrations');
// Baseline directory and last version are overridable so the same checks run on the Preview (certification) lineage.
const { db } = await openReplay(process.env.CORR_BASELINE_DIR ?? migDir, { lastFile: process.env.CORR_BASELINE_LAST ?? '073_contact_person_linking_server_side.sql' });
const results = [];
const check = (name, ok, detail = '') => { results.push(ok); console.log(`${ok ? 'PASS' : 'FAIL'}  [corr117-120] ${name}${detail ? ' :: ' + String(detail).slice(0, 160) : ''}`); };
const unified = !process.env.CORR_BASELINE_DIR;
// The explicit admin link exists on the unified lineage only; the certification lineage links through its identity-claim workflow.
const linkCheck = (name, ok, detail = '') => { if (unified) check(name, ok, detail); else console.log(`SKIP  [corr117-120] ${name} :: linking is governed by the certification identity-claim workflow on this baseline`); };
const owner = (sql, params = []) => db.query(sql, params);
const as = (uid, sql, params = [], role = 'authenticated') => attempt(db, role, uid, sql, params);
const U = {
  admin: 'a1000000-0000-4000-8000-000000000001',
  coordinator: 'a1000000-0000-4000-8000-000000000002',
  memberA: 'a1000000-0000-4000-8000-000000000003',
  memberB: 'a1000000-0000-4000-8000-000000000004',
  leader: 'a1000000-0000-4000-8000-000000000005',
  pending: 'a1000000-0000-4000-8000-000000000006',
};
const CELL = 'c1000000-0000-4000-8000-000000000001';
const BSC = 'b1000000-0000-4000-8000-000000000001';
const BSC2 = 'b1000000-0000-4000-8000-000000000002';
const CONF = 'e1000000-0000-4000-8000-000000000001';
const PERSON_TAKEN = 'd1000000-0000-4000-8000-000000000001';
const PERSON_TAKEN2 = 'd1000000-0000-4000-8000-000000000002';

// ---- seed on the 073 state (the state the defects exist in) ------------------------------------------------------------
// Cell changes: the certification lineage requires a recorded reason (begin_cell_change) for every cell change. The
// unified chain has no such guard, so the reason is recorded only when the function exists.
const hasBeginCellChange = (await owner(`select 1 from pg_proc where proname='begin_cell_change'`)).rows.length > 0;
const setCell = (uid, cellId) => db.exec((hasBeginCellChange ? `select public.begin_cell_change('corrective suite seed');` : '') +
  `update public.profiles set cell_id='${cellId}' where id='${uid}';`);
const signup = (id, email, name, extra = '{}') => owner(
  `insert into auth.users (id,email,aud,role,created_at,raw_user_meta_data) values ($1,$2,'authenticated','authenticated',now(),$3::jsonb)`,
  [id, email, JSON.stringify({ full_name: name, ...JSON.parse(extra) })]);
await signup(U.admin, 'admin.corr@x.invalid', 'Admin');
await signup(U.coordinator, 'coord.corr@x.invalid', 'Coordinator');
await signup(U.memberA, 'a.corr@x.invalid', 'Member A');
await signup(U.memberB, 'b.corr@x.invalid', 'Member B');
await signup(U.leader, 'leader.corr@x.invalid', 'Leader');
await signup(U.pending, 'pending.corr@x.invalid', 'Pending');
await owner(`update public.profiles set role='admin', status='active' where id=$1`, [U.admin]);
await owner(`update public.profiles set role='coordinator', status='active' where id=$1`, [U.coordinator]);
await owner(`update public.profiles set role='member', status='active' where id=$1`, [U.memberA]); await setCell(U.memberA, CELL);
await owner(`update public.profiles set role='member', status='active' where id=$1`, [U.memberB]); await setCell(U.memberB, CELL);
await owner(`update public.profiles set role='cell_leader', status='active' where id=$1`, [U.leader]); await setCell(U.leader, CELL);
await owner(`insert into public.cells (id, name, leader_id) values ($1,'Corr cell',$2)`, [CELL, U.leader]);
await owner(`insert into public.bscs (id, cell_id, name, leader_id) values ($1,$2,'Corr BSC 1',$3),($4,$2,'Corr BSC 2',$3)`, [BSC, CELL, U.leader, BSC2]);
await owner(`insert into public.people (id, full_name, email) values ($1,'Taken Person','taken@x.invalid'),($2,'Second Person','taken2@x.invalid')`, [PERSON_TAKEN, PERSON_TAKEN2]);
// Production drift: hosted Production has no bscs.updated_at, while the trigger bscs_updated_at still exists there. The
// candidate chain (040_bscs.sql) creates the column, so the defect is reproduced by reproducing Production's shape.
await owner(`alter table public.bscs drop column if exists updated_at`);
await owner(`insert into public.confessions (id, title, body, scheduled_date, created_by) values ($1,'Corr','Body','2026-01-01',$2)`, [CONF, U.admin]);
await owner(`insert into public.confession_declarations (confession_id, user_id) values ($1,$2),($1,$3)`, [CONF, U.memberA, U.memberB]);
const bscBefore = (await owner(`select id, cell_id, name, leader_id, created_at from public.bscs order by id`)).rows;

// ---- reproduce each defect on the 073 state ----------------------------------------------------------------------------
// Pre-repair state of THIS baseline. Informational: the unified chain carries these defects, the certification lineage
// (Preview) already has the stronger behaviour. Each line reports whether the defect is present on this baseline.
const info = (name, present, detail = '') => console.log(`INFO  [corr117-120] ${name} :: defect present = ${present}${detail ? ' (' + String(detail).slice(0, 120) + ')' : ''}`);
const preBscUpdate = await owner(`update public.bscs set name = name where id=$1`, [BSC]).then(() => null, (e) => e.message);
info('117 BSC UPDATE on pre-repair baseline', preBscUpdate !== null, preBscUpdate ?? 'update succeeded');
const preConfession = await as(U.memberA, `select count(*)::int n from public.confession_declarations`);
info('118 ordinary member reads every declaration', preConfession.ok && preConfession.rows[0].n === 2, preConfession.error ?? preConfession.rows?.[0]?.n);
await signup('a1000000-0000-4000-8000-000000000099', 'taken@x.invalid', 'Would-be dup');
const linked = (await owner(`select person_id from public.profiles where id=$1`, ['a1000000-0000-4000-8000-000000000099'])).rows[0];
info('119 signup with an existing email auto-linked to that person', linked?.person_id === PERSON_TAKEN, linked?.person_id);
const preStatus = await as(null, `update public.profiles set status='rejected' where id=$1`, [U.pending], 'service_role');
info('120 service_role can change account status directly', preStatus.ok, preStatus.error);
await owner(`update public.profiles set status='pending' where id=$1`, [U.pending]);

// ---- apply 117-120 ------------------------------------------------------------------------------------------------------
for (const f of ['117_bsc_updated_at_repair.sql', '118_confession_declaration_privacy.sql', '119_signup_no_auto_link.sql', '120_membership_status_authority.sql', '121_profile_status_transition.sql']) {
  await db.exec(fs.readFileSync(path.join(migDir, f), 'utf8').split('\n').filter((l) => !/^\s*create extension/i.test(l)).join('\n'));
}
console.log('  applied 117-120 without error');

// ---- 117: BSC updates ----------------------------------------------------------------------------------------------------
const bscAfter = (await owner(`select id, cell_id, name, leader_id, created_at from public.bscs order by id`)).rows;
check('117: BSC identifiers, names, leaders, cells and creation times preserved', JSON.stringify(bscBefore) === JSON.stringify(bscAfter));
const nullBefore = (await owner(`select count(*)::int n from public.bscs where updated_at is null`)).rows[0].n;
check('117: existing rows are not backfilled (updated_at NULL, no invented timestamp)', nullBefore === 2, nullBefore);
const postUpd = await owner(`update public.bscs set name = name where id=$1`, [BSC]).then(() => null, (e) => e.message);
const stamped = (await owner(`select updated_at from public.bscs where id=$1`, [BSC])).rows[0].updated_at;
check('117: an UPDATE on an existing BSC row now succeeds and records the modification time', postUpd === null && stamped !== null, postUpd ?? '');
const bscNew = await owner(`insert into public.bscs (id, cell_id, name, leader_id) values ('b1000000-0000-4000-8000-000000000003',$1,'Corr BSC 3',$2) returning updated_at`, [CELL, U.leader]);
check('117: a new BSC row gets updated_at from the column default', bscNew.rows[0].updated_at !== null);
check('117: the BSC leader can still update their own BSC (positive control)', (await as(U.leader, `update public.bscs set name='Renamed' where id=$1 returning id`, [BSC2])).ok);

// ---- 118: confession privacy -----------------------------------------------------------------------------------------------
const ownRead = await as(U.memberA, `select count(*)::int n from public.confession_declarations where user_id = $1`, [U.memberA]);
check('118 positive: a member reads their own declaration', ownRead.ok && ownRead.rows[0].n === 1, ownRead.error);
const othersRead = await as(U.memberA, `select count(*)::int n from public.confession_declarations where user_id = $1`, [U.memberB]);
check('118 negative: a member cannot read another member\'s declaration', othersRead.ok && othersRead.rows[0].n === 0, othersRead.error ?? `saw ${othersRead.rows?.[0]?.n}`);
const allAsMember = await as(U.memberA, `select count(*)::int n from public.confession_declarations`);
check('118 negative: a member sees only their own rows across the table', allAsMember.ok && allAsMember.rows[0].n === 1, allAsMember.error ?? `saw ${allAsMember.rows?.[0]?.n}`);
const leaderAll = await as(U.leader, `select count(*)::int n from public.confession_declarations`);
check('118 negative: a cell leader (not staff) cannot read other members\' declarations', leaderAll.ok && leaderAll.rows[0].n === 0, leaderAll.error ?? `saw ${leaderAll.rows?.[0]?.n}`);
const staffAll = await as(U.coordinator, `select count(*)::int n from public.confession_declarations`);
check('118 positive: a coordinator reads all declarations for administration', staffAll.ok && staffAll.rows[0].n === 2, staffAll.error);
const counts = await as(U.memberA, `select confession_id, declaration_count from public.confession_declaration_counts(array[$1::uuid])`, [CONF]);
check('118 positive: a member gets the aggregate count (2) for the confession', counts.ok && Number(counts.rows[0]?.declaration_count) === 2, counts.error ?? JSON.stringify(counts.rows));
const countCols = await as(U.memberA, `select * from public.confession_declaration_counts(array[$1::uuid])`, [CONF]);
check('118 negative: the aggregate exposes no user identifier', countCols.ok && Object.keys(countCols.rows[0] ?? {}).sort().join() === 'confession_id,declaration_count', countCols.error ?? Object.keys(countCols.rows[0] ?? {}).join());
const anonCounts = await attempt(db, 'anon', null, `select * from public.confession_declaration_counts(array[$1::uuid])`, [CONF]);
check('118 negative: an anonymous caller cannot call the aggregate', !anonCounts.ok, anonCounts.ok ? 'answered' : '');
const pendingCounts = await as(U.pending, `select count(*)::int n from public.confession_declaration_counts(array[$1::uuid])`, [CONF]);
check('118 negative: a pending account gets no aggregate (not an active member)', !pendingCounts.ok || pendingCounts.rows[0].n === 0, pendingCounts.error ?? '');
const confCount = (await owner(`select count(*)::int n from public.confession_declarations`)).rows[0].n;
check('118: no declaration row was changed or removed', confCount === 2, confCount);

// ---- 119: identity linking -------------------------------------------------------------------------------------------------
const dupPeople = (await owner(`select count(*)::int n from public.people where lower(email)='taken@x.invalid'`)).rows[0].n;
check('119: a signup with an existing email creates no duplicate person', dupPeople === 1, dupPeople);
const taken2Signup = 'a1000000-0000-4000-8000-000000000097';
await signup(taken2Signup, 'taken2@x.invalid', 'Second match');
const t2 = (await owner(`select person_id from public.profiles where id=$1`, [taken2Signup])).rows[0];
check('119 negative: a signup after the repair with an existing email is NOT linked to that person', t2.person_id === null, t2.person_id);
const t2People = (await owner(`select count(*)::int n from public.people where lower(email)='taken2@x.invalid'`)).rows[0].n;
check('119 negative: that signup creates no duplicate person for the existing email', t2People === 1, t2People);
const newSignup = 'a1000000-0000-4000-8000-000000000098';
await signup(newSignup, 'fresh.corr@x.invalid', 'Fresh');
const freshLink = (await owner(`select person_id from public.profiles where id=$1`, [newSignup])).rows[0];
check('119 positive: a signup with no matching person gets a new linked person record', freshLink.person_id !== null);
const adminLink = await as(U.coordinator, `select public.admin_link_profile_to_person($1::uuid, $2::uuid)`, ['a1000000-0000-4000-8000-000000000099', PERSON_TAKEN]);
linkCheck('119 positive: a coordinator links the verified account to the existing person', adminLink.ok, adminLink.error);
const memberLink = await as(U.memberA, `select public.admin_link_profile_to_person($1::uuid, $2::uuid)`, [newSignup, PERSON_TAKEN]);
linkCheck('119 negative: an ordinary member cannot link identities', !memberLink.ok, memberLink.ok ? 'linked' : '');
const relink = await as(U.coordinator, `select public.admin_link_profile_to_person($1::uuid, $2::uuid)`, ['a1000000-0000-4000-8000-000000000099', freshLink.person_id]);
linkCheck('119 negative: an existing link is never re-pointed to a different person', !relink.ok, relink.ok ? 'repointed' : '');
const personTaken = await as(U.coordinator, `select public.admin_link_profile_to_person($1::uuid, $2::uuid)`, [newSignup, PERSON_TAKEN]);
linkCheck('119 negative: a person already linked to one account cannot be linked to a second', !personTaken.ok, personTaken.ok ? 'double-linked' : '');
const stillLinked = (await owner(`select person_id from public.profiles where id=$1`, ['a1000000-0000-4000-8000-000000000099'])).rows[0];
if (unified) check('119: an existing legitimate link survives a repeated signup write', stillLinked.person_id === PERSON_TAKEN, stillLinked.person_id);
else console.log('SKIP  [corr117-120] 119: an existing legitimate link survives a repeated signup write :: link created through the certification workflow on this baseline');

// ---- 120: membership status authority -----------------------------------------------------------------------------------------
const svcStatus = await as(null, `update public.profiles set status='rejected' where id=$1`, [U.pending], 'service_role');
const svcStatusRow = (await owner(`select status from public.profiles where id=$1`, [U.pending])).rows[0].status;
check('120 negative (direct API): service_role cannot change account status', !svcStatus.ok && svcStatusRow === 'pending', svcStatus.ok ? 'changed' : svcStatus.error);
const svcRole = await as(null, `update public.profiles set role='admin' where id=$1`, [U.pending], 'service_role');
check('120 negative (direct API): service_role cannot change role', !svcRole.ok, svcRole.ok ? 'changed' : '');
await as(U.memberA, `update public.profiles set status='active' where id=$1`, [U.pending]);
const memberSeesStatus = (await owner(`select status from public.profiles where id=$1`, [U.pending])).rows[0].status;
check('120 negative: an ordinary member cannot change another account\'s status (stored value unchanged)', memberSeesStatus === 'pending', memberSeesStatus);
const approve = await as(U.coordinator, `select public.approve_pending_member($1::uuid)`, [U.pending]);
const approvedStatus = (await owner(`select status from public.profiles where id=$1`, [U.pending])).rows[0].status;
check('120 positive (RPC): a coordinator approves a pending member through the approved workflow', approve.ok && approvedStatus === 'active', approve.error ?? approvedStatus);
await owner(`update public.profiles set status='pending' where id=$1`, [U.pending]);
const reject = await as(U.admin, `select public.reject_pending_member($1::uuid)`, [U.pending]);
const rejectedStatus = (await owner(`select status from public.profiles where id=$1`, [U.pending])).rows[0].status;
check('120 positive (RPC): an administrator rejects a pending member through the approved workflow', reject.ok && rejectedStatus === 'rejected', reject.error ?? rejectedStatus);
// Staff may not change status directly, on either lineage (owner decision: approved workflow only). The stored value
// must be unchanged afterwards, because a refused UPDATE can still look successful to the caller under RLS.
const coordDirect = await as(U.coordinator, `update public.profiles set status='pending' where id=$1`, [U.pending]);
const pendingAfterDirect = (await owner(`select status from public.profiles where id=$1`, [U.pending])).rows[0].status;
check('120 negative: a coordinator cannot change account status directly (stored value unchanged)', pendingAfterDirect === 'rejected' && !(coordDirect.ok && pendingAfterDirect === 'pending'), coordDirect.error ?? pendingAfterDirect);

// Deactivation and reactivation through the approved transition (migration 121). Unified baseline only: the
// certification lineage has its own status workflow.
if (unified) {
  const S = U.memberB;
  const tr = (u, id, status, reason = 'Corrective suite reason') => as(u, `select public.transition_profile_status($1::uuid, $2::text, $3::text)`, [id, status, reason]);
  const st = async (id) => (await owner(`select status from public.profiles where id=$1`, [id])).rows[0].status;
  await owner(`update public.profiles set status='active' where id=$1`, [S]);
  const memberTr = await tr(U.memberA, S, 'inactive');
  check('121 negative: an ordinary member cannot deactivate another account', !memberTr.ok && (await st(S)) === 'active', memberTr.error ?? 'changed');
  const selfTr = await tr(U.coordinator, U.coordinator, 'inactive');
  check('121 negative: a staff member cannot change their own status', !selfTr.ok && (await st(U.coordinator)) === 'active', selfTr.error ?? 'changed');
  const shortTr = await tr(U.coordinator, S, 'inactive', 'x');
  check('121 negative: a status change without a reason is refused', !shortTr.ok && (await st(S)) === 'active', shortTr.error ?? 'changed');
  const badTr = await tr(U.coordinator, S, 'rejected');
  check('121 negative: a transition outside active/inactive is refused (rejection stays with its workflow)', !badTr.ok && (await st(S)) === 'active', badTr.error ?? 'changed');
  const svcTr = await attempt(db, 'service_role', null, `select public.transition_profile_status($1::uuid, 'inactive', 'Service role attempt')`, [S]);
  check('121 negative (direct API/RPC): the service role cannot call the transition', !svcTr.ok && (await st(S)) === 'active', svcTr.error ?? 'changed');
  const anonTr = await attempt(db, 'anon', null, `select public.transition_profile_status($1::uuid, 'inactive', 'Anonymous attempt')`, [S]);
  check('121 negative: an anonymous caller cannot call the transition', !anonTr.ok && (await st(S)) === 'active', anonTr.error ?? 'changed');
  const deact = await tr(U.coordinator, S, 'inactive');
  check('121 positive: a coordinator deactivates an active account with a reason', deact.ok && (await st(S)) === 'inactive', deact.error ?? (await st(S)));
  const react = await tr(U.admin, S, 'active');
  check('121 positive: an administrator reactivates the account with a reason', react.ok && (await st(S)) === 'active', react.error ?? (await st(S)));
  const deactRow = (await owner(`select count(*)::int n from public.staff_profile_edit_audit where target_user_id=$1 and 'status' = any(changed_fields)`, [S])).rows[0].n;
  check('121: the status change is recorded in the staff audit', deactRow >= 1, deactRow);
} else {
  console.log('SKIP  [corr117-120] 121 transition workflow :: the certification lineage has its own status workflow on this baseline');
}

const failed = results.filter((x) => !x).length;
console.log(`\nCORRECTIVE 117-120 TESTS: ${results.length - failed}/${results.length} passed`);
process.exit(failed === 0 ? 0 : 1);
