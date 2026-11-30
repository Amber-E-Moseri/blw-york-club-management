-- Preview reconciliation, policy layer (04). Preview lineage only. Apply last. CONFLICT keys (cells.cells_manage, people.people_read,
-- announcements.announcements_manage_cell_leader) are deliberately not changed here.
-- Agent B proposed policy reconciliation for the Preview lineage.
-- Scope: policy-only DROP POLICY IF EXISTS / CREATE POLICY on the named table. No table, column or row is dropped.
-- Rehearse only against a copy of preview_rehearsal (agent_b_scratch). Do not apply to a live database without owner sign-off.
-- Keys in comments match the table.policy keys in findings.md. CONFLICT keys are deliberately NOT changed here.
BEGIN;

-- announcements.announcements_manage  [REMOVE_PREVIEW_ONLY]
-- Narrowed to target contract: the author-based member path is dropped; staff access is re-added below as announcements_manage_staff.
DROP POLICY IF EXISTS announcements_manage ON public.announcements;

-- announcements.announcements_manage_staff  [ADD_TARGET_ONLY]
DROP POLICY IF EXISTS announcements_manage_staff ON public.announcements;
CREATE POLICY announcements_manage_staff ON public.announcements AS PERMISSIVE FOR ALL TO authenticated
  USING (is_admin_or_coordinator())
  WITH CHECK (is_admin_or_coordinator());

-- audience_specs.audience_specs_insert  [ADOPT_TARGET]
-- Direct inserts restricted to staff. Application inserts happen inside SECURITY DEFINER RPCs (create_audience_spec, send_message,
-- set_meeting_audience_apply), which are not affected by this policy.
DROP POLICY IF EXISTS audience_specs_insert ON public.audience_specs;
CREATE POLICY audience_specs_insert ON public.audience_specs AS PERMISSIVE FOR INSERT TO public
  WITH CHECK (is_admin_or_coordinator());

-- devotional_views.devotional_views_select_own_or_admin  [MERGE]
-- Self (active), active staff, or the leader of the member's cell (cells.leader_id). Replaces the BSC-leader path of can_view_member().
DROP POLICY IF EXISTS devotional_views_select_own_or_admin ON public.devotional_views;
CREATE POLICY devotional_views_select_own_or_admin ON public.devotional_views AS PERMISSIVE FOR SELECT TO public
  USING (
    (auth.uid() = member_id AND is_active_member())
    OR (is_devotional_admin() AND is_active_profile(member_id))
    OR (is_active_member() AND EXISTS (
          SELECT 1
          FROM public.profiles m
          JOIN public.cells c ON c.id = m.cell_id
          WHERE m.id = devotional_views.member_id
            AND m.status = 'active'
            AND c.leader_id = auth.uid()))
  );

-- events.events_read  [MERGE]
-- Keeps the Preview audience gating; the open ('all') branch now also requires an active member (the target contract).
DROP POLICY IF EXISTS events_read ON public.events;
CREATE POLICY events_read ON public.events AS PERMISSIVE FOR SELECT TO public
  USING (
    (is_active_member() AND (audience = 'all'::text) AND (audience_spec_id IS NULL))
    OR is_admin_or_coordinator()
    OR (is_active_member() AND (
          ((audience_spec_id IS NULL) AND (audience = 'meeting'::text) AND (audience_meeting_id IS NOT NULL)
            AND (is_meeting_manager(audience_meeting_id) OR is_meeting_participant(audience_meeting_id)))
          OR ((audience_spec_id IS NOT NULL) AND is_audience_recipient('event'::text, id))))
  );

-- meeting_attendances.meeting_attendances_insert_own_visible  [MERGE]
-- Preview's rules plus the target's attended IS NULL guard, so a member cannot self-report attendance.
DROP POLICY IF EXISTS meeting_attendances_insert_own_visible ON public.meeting_attendances;
CREATE POLICY meeting_attendances_insert_own_visible ON public.meeting_attendances AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (
    is_active_member() AND (
      ((user_id = auth.uid()) AND (invited_via = 'self'::text)
        AND (attendance_status = ANY (ARRAY['confirmed'::text, 'excused'::text]))
        AND (attended IS NULL)
        AND can_view_meeting(meeting_id))
      OR ((user_id <> auth.uid()) AND is_active_profile(user_id) AND (invited_via <> 'self'::text)
        AND (is_meeting_manager(meeting_id) OR is_meeting_creator(meeting_id))
        AND ((audience_spec_id IS NULL) OR meeting_roster_allowed(meeting_id, audience_spec_id, user_id)))
    )
  );

-- meeting_attendances.meeting_attendances_select_scoped  [MERGE]
-- Preview's rules plus has_admin_permission('attendance.view_all'), which the target grants and the app relies on.
DROP POLICY IF EXISTS meeting_attendances_select_scoped ON public.meeting_attendances;
CREATE POLICY meeting_attendances_select_scoped ON public.meeting_attendances AS PERMISSIVE FOR SELECT TO authenticated
  USING (
    is_active_member() AND (
      is_admin_or_coordinator()
      OR has_admin_permission('attendance.view_all'::text)
      OR is_meeting_manager(meeting_id)
      OR is_meeting_creator(meeting_id)
      OR ((user_id = auth.uid()) AND can_view_meeting(meeting_id)))
  );

-- meeting_attendances.meeting_attendances_update_manager  [MERGE]
-- Preview's rules plus the target's WITH CHECK user_id <> auth.uid(), so a manager cannot edit their own attendance row.
DROP POLICY IF EXISTS meeting_attendances_update_manager ON public.meeting_attendances;
CREATE POLICY meeting_attendances_update_manager ON public.meeting_attendances AS PERMISSIVE FOR UPDATE TO authenticated
  USING (
    is_active_member() AND (
      has_admin_permission('attendance.view_all'::text)
      OR is_meeting_manager(meeting_id)
      OR is_meeting_creator(meeting_id))
  )
  WITH CHECK (
    is_active_member() AND (user_id <> auth.uid()) AND (
      has_admin_permission('attendance.view_all'::text)
      OR is_meeting_manager(meeting_id)
      OR is_meeting_creator(meeting_id))
  );

-- meetings.meetings_explicit_invitee_read  [REMOVE_PREVIEW_ONLY]
-- Target has no invitee read on meetings. Removing it narrows visibility to the target contract.
DROP POLICY IF EXISTS meetings_explicit_invitee_read ON public.meetings;

-- meetings.meetings_manage_scoped  [ADOPT_TARGET]
-- Drops the role-label branch (current_user_role() = 'cell_leader' AND created_by). Cell leadership derives from cells.leader_id only.
DROP POLICY IF EXISTS meetings_manage_scoped ON public.meetings;
CREATE POLICY meetings_manage_scoped ON public.meetings AS PERMISSIVE FOR ALL TO authenticated
  USING (is_admin_or_coordinator() OR is_cell_leader_of(cell_id))
  WITH CHECK (is_admin_or_coordinator() OR is_cell_leader_of(cell_id));

-- prayer_requests.prayers_leadership_read  [REMOVE_PREVIEW_ONLY]
-- Table-level leader read exposed anonymous rows (author_id, author_name). Leaders keep non-anonymous leadership prayers through
-- the approved view v_prayer_requests_visible, which owns that filter.
DROP POLICY IF EXISTS prayers_leadership_read ON public.prayer_requests;

-- prayer_requests.prayers_shared_read  [REMOVE_PREVIEW_ONLY]
-- Table-level read of shared prayers exposed anonymous authors. Members keep shared prayers through v_prayer_requests_visible.
DROP POLICY IF EXISTS prayers_shared_read ON public.prayer_requests;

-- prayer_requests.prayers_leadership_staff  [ADD_TARGET_ONLY, with Preview's active-author gate]
-- Staff read of leadership and shared prayers. The staff dashboard reads this table directly (src/lib/queries.ts getPrayerRequests).
DROP POLICY IF EXISTS prayers_leadership_staff ON public.prayer_requests;
CREATE POLICY prayers_leadership_staff ON public.prayer_requests AS PERMISSIVE FOR SELECT TO authenticated
  USING (
    (visibility = ANY (ARRAY['leadership'::text, 'shared'::text]))
    AND is_admin_or_coordinator()
    AND is_active_profile(author_id)
  );

COMMIT;
