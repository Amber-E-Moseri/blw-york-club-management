# Preview reconciliation (certification lineage to the candidate contract)

Preview runs the certification lineage (git commit e315ace, migrations 000-103), plus the repo corrective migrations
117 and 118. These four parts, plus the trigger layer, bring it to the candidate contract (repo migrations 000-121)
without dropping or altering any Preview-only object or row.

Apply order (each part is ON_ERROR_STOP-safe):

1. `02_dependencies.sql`: six candidate helper functions the approved objects call.
2. `01_additive_objects.sql`: the 24 approved additive objects (13 tables, 11 views), generated from the candidate.
3. `03_functions.sql`: function changes (ADOPT, MERGE and ADD functions the application calls, plus the guard merge and
   the meeting-manager change). Excludes `transition_profile_status` and `admin_link_profile_to_person`: Preview keeps its
   stronger `set_member_status` and `link_pending_profile_to_person` workflows.
4. `04_policies.sql`: policy changes (ADOPT, MERGE, ADD and REMOVE). Conflict keys are not changed.
5. `05_triggers.sql`: the nine candidate triggers Preview lacks (contact-person linking, follow-up assignee guards,
   profile mirroring, website role guards), with the helper functions they call.

Verification run (clean copy of the certification baseline, PostgreSQL 16, ON_ERROR_STOP):
- all five parts apply with no errors;
- `check_convergence.py candidate pv`: 0 tables or views missing on Preview; exactly the 19 approved certification-only
  tables extra; RLS matches on every table; 5 application RPCs still missing (open conflict C2); 37 certification-only
  triggers extra; 0 candidate triggers missing.
- no statement in these parts alters or drops any of the 19 certification-only tables.

Open conflicts (not applied; need an owner decision):
- C1 `meeting_attendance_normalise`: Preview forbids resetting a recorded outcome. The app's reset path needs it.
- C2 announcement dispatch RPCs (5): the candidate scopes announcements by `cell_id`, which Preview lacks.
- `cells.cells_manage`: Preview admin-or-coordinator, candidate coordinator-only.
- `people.people_read`: the candidate limits reads; the quick-add read-back needs a scoped read path.
- Meeting audience (`publish_meeting`, `set_meeting_audience`): present on Preview only; the candidate lacks the engine.

Convergence delta to adopt on the candidate (requires a candidate migration and a golden regeneration):
- `prayer_requests.prayers_leadership_staff` on Preview adds an active-author gate. Preview is stricter; the candidate
  should adopt it.

Not in scope, by decision: the 55 candidate-only website CMS functions. Their tables are present on Preview, and no
approved object depends on those functions.

Data preservation was not tested with real rows: the rehearsal copy holds no data. Run a data snapshot probe before any
hosted application.
