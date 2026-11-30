--
-- PostgreSQL database dump
--

\restrict erKF4Bp3QDriRFb70wp1NZhN8g7tJPwJFFMPE9Yhk2aiI9C8sCLnt1LkyaD7HAo

-- Dumped from database version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: announcement_dispatches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.announcement_dispatches (
    announcement_id uuid NOT NULL,
    claimed_by uuid,
    claimed_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'claimed'::text NOT NULL,
    sent_count integer DEFAULT 0 NOT NULL,
    failed_count integer DEFAULT 0 NOT NULL,
    sending_at timestamp with time zone,
    finished_at timestamp with time zone,
    CONSTRAINT announcement_dispatches_failed_count_check CHECK ((failed_count >= 0)),
    CONSTRAINT announcement_dispatches_sent_count_check CHECK ((sent_count >= 0)),
    CONSTRAINT announcement_dispatches_status_check CHECK ((status = ANY (ARRAY['claimed'::text, 'sending'::text, 'completed'::text, 'partial'::text])))
);


--
-- Name: contacts_bsc_view; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.contacts_bsc_view WITH (security_invoker='true') AS
 SELECT id,
    cell_id,
    person_id,
    contact_name,
    email,
    phone_hidden,
    tag,
    follow_up_status,
    follow_up_assignee,
    date_contacted,
    is_member,
    member_id,
    logged_by,
    archived,
    created_at,
    updated_at,
        CASE
            WHEN ((logged_by = auth.uid()) OR public.is_core_admin() OR public.is_cell_leader_of(cell_id) OR public.is_bsc_leader_for_logger(logged_by)) THEN contact_phone
            ELSE NULL::text
        END AS contact_phone,
        CASE
            WHEN ((logged_by = auth.uid()) OR public.is_core_admin() OR public.is_cell_leader_of(cell_id) OR public.is_bsc_leader_for_logger(logged_by)) THEN notes
            ELSE NULL::text
        END AS notes,
    (NOT ((logged_by = auth.uid()) OR public.is_core_admin() OR public.is_cell_leader_of(cell_id) OR public.is_bsc_leader_for_logger(logged_by))) AS sensitive_hidden
   FROM public.contacts c;


--
-- Name: membership_reconciliation_review; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.membership_reconciliation_review WITH (security_invoker='true') AS
 WITH active_memberships AS (
         SELECT m.id,
            m.person_id,
            m.joined_at,
            m.role,
            m.status,
            m.cell_id,
            m.created_at,
            m.updated_at
           FROM public.memberships m
          WHERE (m.status = 'active'::text)
        ), linked AS (
         SELECT COALESCE(p.person_id, m.person_id) AS person_id,
            p.id AS account_id,
            p.email AS account_email,
            p.status AS account_approval_status,
            p.role AS account_role,
            p.cell_id AS account_cell_id,
            m.id AS membership_id,
            m.status AS membership_status,
            m.role AS membership_role,
            m.cell_id AS membership_cell_id
           FROM (public.profiles p
             FULL JOIN active_memberships m ON ((m.person_id = p.person_id)))
        )
 SELECT l.person_id,
    l.account_id,
    l.account_email,
    l.account_approval_status,
    l.account_role,
    l.account_cell_id,
    l.membership_id,
    l.membership_status,
    l.membership_role,
    l.membership_cell_id,
    pe.full_name,
    pe.email AS person_email,
        CASE
            WHEN (l.person_id IS NULL) THEN 'account_without_person'::text
            WHEN (l.account_id IS NULL) THEN 'active_membership_without_account'::text
            WHEN ((l.membership_id IS NULL) AND (l.account_approval_status = 'active'::text)) THEN 'approved_account_without_active_membership'::text
            WHEN ((l.membership_id IS NOT NULL) AND (l.account_approval_status IS DISTINCT FROM 'active'::text)) THEN 'active_membership_without_approved_account'::text
            WHEN (l.account_role IS DISTINCT FROM l.membership_role) THEN 'role_mismatch'::text
            WHEN (l.account_cell_id IS DISTINCT FROM l.membership_cell_id) THEN 'cell_mismatch'::text
            ELSE NULL::text
        END AS discrepancy_code
   FROM (linked l
     LEFT JOIN public.people pe ON ((pe.id = l.person_id)))
  WHERE (public.is_admin_or_coordinator() AND ((l.person_id IS NULL) OR (l.account_id IS NULL) OR ((l.membership_id IS NULL) AND (l.account_approval_status = 'active'::text)) OR ((l.membership_id IS NOT NULL) AND (l.account_approval_status IS DISTINCT FROM 'active'::text)) OR (l.account_role IS DISTINCT FROM l.membership_role) OR (l.account_cell_id IS DISTINCT FROM l.membership_cell_id)));


--
-- Name: organizational_member_directory; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.organizational_member_directory WITH (security_invoker='true') AS
 SELECT pe.id AS person_id,
    m.id AS membership_id,
    pe.full_name,
    pe.email,
    pe.phone,
    m.joined_at,
    m.role AS membership_role,
    m.status AS membership_status,
    m.cell_id,
    p.id AS account_id,
    p.status AS account_approval_status,
    p.role AS account_role,
    p.avatar_url
   FROM ((public.memberships m
     JOIN public.people pe ON ((pe.id = m.person_id)))
     LEFT JOIN public.profiles p ON ((p.person_id = pe.id)))
  WHERE ((m.status = 'active'::text) AND public.is_admin_or_coordinator());


--
-- Name: v_announcement_dispatch_attention; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_announcement_dispatch_attention AS
 SELECT announcement_id,
    status,
    claimed_at,
    sending_at,
    finished_at,
    sent_count,
    failed_count
   FROM public.announcement_dispatches d
  WHERE (public.is_admin_or_coordinator() AND ((status = 'partial'::text) OR ((status = 'sending'::text) AND (sending_at < (now() - '00:15:00'::interval)))));


--
-- Name: v_cell_member_directory; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_cell_member_directory WITH (security_barrier='true') AS
 SELECT public.member_roster_key(p.id) AS member_key,
    p.full_name,
    p.cell_id,
    p.email,
    up.phone,
    up.bio,
    p.avatar_url
   FROM (public.profiles p
     LEFT JOIN public.user_profiles up ON ((up.user_id = p.id)))
  WHERE ((p.status = 'active'::text) AND public.is_cell_leader_of(p.cell_id));


--
-- Name: v_meeting_attendance_classification; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_meeting_attendance_classification WITH (security_invoker='true') AS
 SELECT id,
    meeting_id,
    user_id,
    attendance_status,
    attended,
        CASE
            WHEN (attendance_status = 'attended'::text) THEN 'attended'::text
            WHEN (attendance_status = 'absent'::text) THEN 'absent'::text
            WHEN (attendance_status = 'excused'::text) THEN 'excused'::text
            WHEN (attendance_status = 'invited'::text) THEN 'invited'::text
            WHEN ((attendance_status = 'confirmed'::text) AND (attended IS FALSE)) THEN 'legacy_unverified'::text
            WHEN (attendance_status = 'confirmed'::text) THEN 'confirmed'::text
            ELSE 'unclassified'::text
        END AS target_state
   FROM public.meeting_attendances a
  WHERE public.is_admin_or_coordinator();


--
-- Name: v_prayer_requests_visible; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_prayer_requests_visible WITH (security_barrier='true') AS
 SELECT id,
    content,
    visibility,
    is_active,
    is_anonymous,
    created_at,
    updated_at,
    answered_at,
        CASE
            WHEN is_anonymous THEN NULL::text
            ELSE author_name
        END AS author_name
   FROM public.prayer_requests p
  WHERE (is_active AND (((visibility = 'shared'::text) AND public.is_active_member()) OR ((visibility = 'leadership'::text) AND (NOT is_anonymous) AND public.is_cell_leader_of_user(author_id) AND (EXISTS ( SELECT 1
           FROM public.profiles a
          WHERE ((a.id = p.author_id) AND (a.status = 'active'::text)))))));


--
-- Name: web_content; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_content (
    kind text NOT NULL,
    key text NOT NULL,
    draft jsonb DEFAULT '{}'::jsonb NOT NULL,
    draft_version integer DEFAULT 1 NOT NULL,
    published_version_id uuid,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_content_draft_check CHECK ((jsonb_typeof(draft) = 'object'::text)),
    CONSTRAINT web_content_draft_version_check CHECK ((draft_version >= 1)),
    CONSTRAINT web_content_key_allowed CHECK ((((kind = 'page'::text) AND (key = ANY (ARRAY['home'::text, 'about'::text, 'what_we_do'::text, 'foundation_school'::text, 'new_here'::text, 'contact'::text]))) OR ((kind = 'settings'::text) AND (key = 'site'::text)) OR ((kind = 'navigation'::text) AND (key = 'primary'::text)))),
    CONSTRAINT web_content_kind_check CHECK ((kind = ANY (ARRAY['page'::text, 'settings'::text, 'navigation'::text])))
);


--
-- Name: web_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_versions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    key text NOT NULL,
    version_no integer NOT NULL,
    body jsonb NOT NULL,
    note text DEFAULT ''::text NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_versions_body_check CHECK ((jsonb_typeof(body) = 'object'::text)),
    CONSTRAINT web_versions_note_check CHECK ((char_length(note) <= 200)),
    CONSTRAINT web_versions_version_no_check CHECK ((version_no >= 1))
);


--
-- Name: v_public_content; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_public_content WITH (security_barrier='true') AS
 SELECT c.kind,
    c.key,
    v.body,
    v.version_no,
    v.created_at AS published_at
   FROM (public.web_content c
     JOIN public.web_versions v ON ((v.id = c.published_version_id)));


--
-- Name: web_rhapsody_editions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_rhapsody_editions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    period_start date NOT NULL,
    title text NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    pdf_media_id uuid,
    authorized_by text,
    authorized_at timestamp with time zone,
    status text DEFAULT 'draft'::text NOT NULL,
    version integer DEFAULT 1 NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_rhapsody_editions_authorized_by_check CHECK (((authorized_by IS NULL) OR ((char_length(btrim(authorized_by)) >= 1) AND (char_length(btrim(authorized_by)) <= 120)))),
    CONSTRAINT web_rhapsody_editions_description_check CHECK ((char_length(description) <= 500)),
    CONSTRAINT web_rhapsody_editions_kind_check CHECK ((kind = ANY (ARRAY['monthly'::text, 'daily'::text]))),
    CONSTRAINT web_rhapsody_editions_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'archived'::text]))),
    CONSTRAINT web_rhapsody_editions_title_check CHECK (((char_length(btrim(title)) >= 1) AND (char_length(btrim(title)) <= 80))),
    CONSTRAINT web_rhapsody_editions_version_check CHECK ((version >= 1)),
    CONSTRAINT web_rhapsody_published_requires_authorization CHECK (((status <> 'published'::text) OR ((authorized_by IS NOT NULL) AND (authorized_at IS NOT NULL) AND (pdf_media_id IS NOT NULL))))
);


--
-- Name: v_public_editions; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_public_editions WITH (security_barrier='true') AS
 SELECT id AS edition_id,
    kind,
    period_start,
    title,
    description,
    authorized_by
   FROM public.web_rhapsody_editions e
  WHERE ((status = 'published'::text) AND (authorized_at IS NOT NULL));


--
-- Name: web_event_publications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_event_publications (
    event_id uuid NOT NULL,
    is_public boolean DEFAULT false NOT NULL,
    featured boolean DEFAULT false NOT NULL,
    slug text NOT NULL,
    public_title text,
    public_summary text DEFAULT ''::text NOT NULL,
    registration_url text,
    version integer DEFAULT 1 NOT NULL,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_event_publications_public_summary_check CHECK ((char_length(public_summary) <= 300)),
    CONSTRAINT web_event_publications_public_title_check CHECK (((public_title IS NULL) OR ((char_length(btrim(public_title)) >= 1) AND (char_length(btrim(public_title)) <= 120)))),
    CONSTRAINT web_event_publications_registration_url_check CHECK (((registration_url IS NULL) OR (registration_url ~ '^https://[^\s@/:]+(/[^\s]*)?$'::text))),
    CONSTRAINT web_event_publications_slug_check CHECK ((slug ~ '^[a-z0-9][a-z0-9-]{2,79}$'::text)),
    CONSTRAINT web_event_publications_version_check CHECK ((version >= 1))
);


--
-- Name: v_public_events; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_public_events WITH (security_barrier='true') AS
 SELECT pub.slug,
    COALESCE(pub.public_title, e.title) AS title,
    pub.public_summary AS summary,
    e.date AS event_date,
    e."time" AS event_time,
    e.location,
    e.category,
    pub.featured,
    pub.registration_url
   FROM (public.web_event_publications pub
     JOIN public.events e ON ((e.id = pub.event_id)))
  WHERE (pub.is_public AND (e.audience = 'all'::text));


--
-- Name: web_posts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_posts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    title text NOT NULL,
    excerpt text DEFAULT ''::text NOT NULL,
    body text DEFAULT ''::text NOT NULL,
    category text DEFAULT 'Uncategorised'::text NOT NULL,
    author_display text DEFAULT 'BLW York'::text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    publish_at timestamp with time zone,
    published_at timestamp with time zone,
    version integer DEFAULT 1 NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_posts_author_display_check CHECK (((char_length(author_display) >= 1) AND (char_length(author_display) <= 80))),
    CONSTRAINT web_posts_body_check CHECK ((char_length(body) <= 40000)),
    CONSTRAINT web_posts_category_check CHECK (((char_length(category) >= 1) AND (char_length(category) <= 60))),
    CONSTRAINT web_posts_excerpt_check CHECK ((char_length(excerpt) <= 300)),
    CONSTRAINT web_posts_publish_requires_status CHECK (((publish_at IS NULL) OR (status = 'published'::text))),
    CONSTRAINT web_posts_slug_check CHECK ((slug ~ '^[a-z0-9][a-z0-9-]{2,99}$'::text)),
    CONSTRAINT web_posts_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'archived'::text]))),
    CONSTRAINT web_posts_title_check CHECK (((char_length(btrim(title)) >= 1) AND (char_length(btrim(title)) <= 140))),
    CONSTRAINT web_posts_version_check CHECK ((version >= 1))
);


--
-- Name: v_public_posts; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_public_posts WITH (security_barrier='true') AS
 SELECT slug,
    title,
    excerpt,
    body,
    category,
    author_display,
    COALESCE(published_at, updated_at) AS published_at
   FROM public.web_posts p
  WHERE ((status = 'published'::text) AND ((publish_at IS NULL) OR (publish_at <= now())));


--
-- Name: web_audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_audit_log (
    id bigint NOT NULL,
    actor_id uuid,
    actor_type text NOT NULL,
    action text NOT NULL,
    target text,
    details jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_audit_log_action_check CHECK (((char_length(action) >= 1) AND (char_length(action) <= 80))),
    CONSTRAINT web_audit_log_actor_type_check CHECK ((actor_type = ANY (ARRAY['core_admin'::text, 'website_role'::text, 'public'::text]))),
    CONSTRAINT web_audit_log_details_check CHECK ((jsonb_typeof(details) = 'object'::text))
);


--
-- Name: web_audit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.web_audit_log ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.web_audit_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: web_client_rate_limits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_client_rate_limits (
    client_hash text NOT NULL,
    scope text NOT NULL,
    window_start timestamp with time zone NOT NULL,
    hits integer NOT NULL,
    CONSTRAINT web_client_rate_limits_client_hash_check CHECK ((client_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT web_client_rate_limits_hits_check CHECK ((hits >= 0)),
    CONSTRAINT web_client_rate_limits_scope_check CHECK (((char_length(scope) >= 1) AND (char_length(scope) <= 60)))
);


--
-- Name: web_download_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_download_events (
    id bigint NOT NULL,
    edition_id uuid NOT NULL,
    occurred_on date DEFAULT CURRENT_DATE NOT NULL,
    source text,
    utm_source text,
    utm_campaign text,
    visitor_hash text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_download_events_source_check CHECK (((source IS NULL) OR (char_length(source) <= 80))),
    CONSTRAINT web_download_events_utm_campaign_check CHECK (((utm_campaign IS NULL) OR (char_length(utm_campaign) <= 80))),
    CONSTRAINT web_download_events_utm_source_check CHECK (((utm_source IS NULL) OR (char_length(utm_source) <= 80))),
    CONSTRAINT web_download_events_visitor_hash_check CHECK ((visitor_hash ~ '^[0-9a-f]{64}$'::text))
);


--
-- Name: web_download_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.web_download_events ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.web_download_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: web_inbound_submissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_inbound_submissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    name text NOT NULL,
    email text,
    phone text,
    message text NOT NULL,
    topic text,
    consent_version text NOT NULL,
    consent_text_hash text NOT NULL,
    status text DEFAULT 'new'::text NOT NULL,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    retain_until timestamp with time zone DEFAULT (now() + '90 days'::interval) NOT NULL,
    CONSTRAINT web_inbound_submissions_consent_text_hash_check CHECK ((consent_text_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT web_inbound_submissions_consent_version_check CHECK (((char_length(consent_version) >= 1) AND (char_length(consent_version) <= 40))),
    CONSTRAINT web_inbound_submissions_email_check CHECK (((email IS NULL) OR ((char_length(email) <= 254) AND (email ~ '^[^@\s]{1,64}@[^@\s]{1,190}\.[^@\s]{2,20}$'::text)))),
    CONSTRAINT web_inbound_submissions_kind_check CHECK ((kind = ANY (ARRAY['contact'::text, 'new_here'::text, 'prayer'::text]))),
    CONSTRAINT web_inbound_submissions_message_check CHECK (((char_length(btrim(message)) >= 1) AND (char_length(btrim(message)) <= 2000))),
    CONSTRAINT web_inbound_submissions_name_check CHECK (((char_length(btrim(name)) >= 1) AND (char_length(btrim(name)) <= 120))),
    CONSTRAINT web_inbound_submissions_phone_check CHECK (((phone IS NULL) OR (char_length(phone) <= 40))),
    CONSTRAINT web_inbound_submissions_status_check CHECK ((status = ANY (ARRAY['new'::text, 'in_review'::text, 'closed'::text]))),
    CONSTRAINT web_inbound_submissions_topic_check CHECK (((topic IS NULL) OR (char_length(topic) <= 80)))
);


--
-- Name: web_media; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_media (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    bucket text NOT NULL,
    storage_path text NOT NULL,
    mime text NOT NULL,
    bytes bigint NOT NULL,
    alt_text text DEFAULT ''::text NOT NULL,
    caption text DEFAULT ''::text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    uploaded_by uuid,
    uploaded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT web_media_alt_text_check CHECK ((char_length(alt_text) <= 300)),
    CONSTRAINT web_media_bucket_check CHECK ((bucket = ANY (ARRAY['site-media'::text, 'rhapsody-pdfs'::text]))),
    CONSTRAINT web_media_bytes_check CHECK ((bytes > 0)),
    CONSTRAINT web_media_caption_check CHECK ((char_length(caption) <= 300)),
    CONSTRAINT web_media_kind_matches_bucket CHECK ((((bucket = 'site-media'::text) AND (mime ~~ 'image/%'::text)) OR ((bucket = 'rhapsody-pdfs'::text) AND (mime = 'application/pdf'::text)))),
    CONSTRAINT web_media_mime_check CHECK ((mime = ANY (ARRAY['image/jpeg'::text, 'image/png'::text, 'image/webp'::text, 'application/pdf'::text]))),
    CONSTRAINT web_media_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text]))),
    CONSTRAINT web_media_storage_path_check CHECK (((char_length(storage_path) >= 3) AND (char_length(storage_path) <= 300)))
);


--
-- Name: web_permission_catalogue; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_permission_catalogue (
    key text NOT NULL,
    label text NOT NULL,
    grp text NOT NULL,
    CONSTRAINT web_permission_catalogue_grp_check CHECK (((char_length(grp) >= 1) AND (char_length(grp) <= 60))),
    CONSTRAINT web_permission_catalogue_key_check CHECK ((key ~ '^website\.[a-z]+\.[a-z]+$'::text)),
    CONSTRAINT web_permission_catalogue_label_check CHECK (((char_length(label) >= 1) AND (char_length(label) <= 200)))
);


--
-- Name: web_rate_limits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.web_rate_limits (
    bucket text NOT NULL,
    window_start timestamp with time zone NOT NULL,
    hits integer DEFAULT 0 NOT NULL,
    CONSTRAINT web_rate_limits_bucket_check CHECK (((char_length(bucket) >= 1) AND (char_length(bucket) <= 200))),
    CONSTRAINT web_rate_limits_hits_check CHECK ((hits >= 0))
);


--
-- Name: announcement_dispatches announcement_dispatches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.announcement_dispatches
    ADD CONSTRAINT announcement_dispatches_pkey PRIMARY KEY (announcement_id);


--
-- Name: web_audit_log web_audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_audit_log
    ADD CONSTRAINT web_audit_log_pkey PRIMARY KEY (id);


--
-- Name: web_client_rate_limits web_client_rate_limits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_client_rate_limits
    ADD CONSTRAINT web_client_rate_limits_pkey PRIMARY KEY (client_hash, scope);


--
-- Name: web_content web_content_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_content
    ADD CONSTRAINT web_content_pkey PRIMARY KEY (kind, key);


--
-- Name: web_download_events web_download_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_download_events
    ADD CONSTRAINT web_download_events_pkey PRIMARY KEY (id);


--
-- Name: web_event_publications web_event_publications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_event_publications
    ADD CONSTRAINT web_event_publications_pkey PRIMARY KEY (event_id);


--
-- Name: web_event_publications web_event_publications_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_event_publications
    ADD CONSTRAINT web_event_publications_slug_key UNIQUE (slug);


--
-- Name: web_inbound_submissions web_inbound_submissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_inbound_submissions
    ADD CONSTRAINT web_inbound_submissions_pkey PRIMARY KEY (id);


--
-- Name: web_media web_media_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_media
    ADD CONSTRAINT web_media_pkey PRIMARY KEY (id);


--
-- Name: web_media web_media_storage_path_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_media
    ADD CONSTRAINT web_media_storage_path_key UNIQUE (storage_path);


--
-- Name: web_permission_catalogue web_permission_catalogue_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_permission_catalogue
    ADD CONSTRAINT web_permission_catalogue_pkey PRIMARY KEY (key);


--
-- Name: web_posts web_posts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_posts
    ADD CONSTRAINT web_posts_pkey PRIMARY KEY (id);


--
-- Name: web_posts web_posts_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_posts
    ADD CONSTRAINT web_posts_slug_key UNIQUE (slug);


--
-- Name: web_rate_limits web_rate_limits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_rate_limits
    ADD CONSTRAINT web_rate_limits_pkey PRIMARY KEY (bucket);


--
-- Name: web_rhapsody_editions web_rhapsody_editions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_rhapsody_editions
    ADD CONSTRAINT web_rhapsody_editions_pkey PRIMARY KEY (id);


--
-- Name: web_versions web_versions_kind_key_version_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_versions
    ADD CONSTRAINT web_versions_kind_key_version_no_key UNIQUE (kind, key, version_no);


--
-- Name: web_versions web_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_versions
    ADD CONSTRAINT web_versions_pkey PRIMARY KEY (id);


--
-- Name: web_download_events_edition_day; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX web_download_events_edition_day ON public.web_download_events USING btree (edition_id, occurred_on);


--
-- Name: web_rhapsody_editions_period; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX web_rhapsody_editions_period ON public.web_rhapsody_editions USING btree (kind, period_start);


--
-- Name: web_audit_log web_audit_log_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER web_audit_log_append_only BEFORE DELETE OR UPDATE ON public.web_audit_log FOR EACH ROW EXECUTE FUNCTION public._web_refuse_audit_mutation();


--
-- Name: web_audit_log web_audit_log_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER web_audit_log_no_truncate BEFORE TRUNCATE ON public.web_audit_log FOR EACH STATEMENT EXECUTE FUNCTION public._web_refuse_audit_mutation();


--
-- Name: web_download_events web_download_events_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER web_download_events_append_only BEFORE DELETE OR UPDATE ON public.web_download_events FOR EACH ROW EXECUTE FUNCTION public._web_refuse_audit_mutation();


--
-- Name: web_event_publications web_event_publications_audience_gate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER web_event_publications_audience_gate BEFORE INSERT OR UPDATE ON public.web_event_publications FOR EACH ROW EXECUTE FUNCTION public._web_check_event_publication();


--
-- Name: web_versions web_versions_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER web_versions_append_only BEFORE DELETE OR UPDATE ON public.web_versions FOR EACH ROW EXECUTE FUNCTION public._web_refuse_audit_mutation();


--
-- Name: web_versions web_versions_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER web_versions_no_truncate BEFORE TRUNCATE ON public.web_versions FOR EACH STATEMENT EXECUTE FUNCTION public._web_refuse_audit_mutation();


--
-- Name: announcement_dispatches announcement_dispatches_announcement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.announcement_dispatches
    ADD CONSTRAINT announcement_dispatches_announcement_id_fkey FOREIGN KEY (announcement_id) REFERENCES public.announcements(id) ON DELETE CASCADE;


--
-- Name: announcement_dispatches announcement_dispatches_claimed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.announcement_dispatches
    ADD CONSTRAINT announcement_dispatches_claimed_by_fkey FOREIGN KEY (claimed_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: web_content web_content_published_version_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_content
    ADD CONSTRAINT web_content_published_version_id_fkey FOREIGN KEY (published_version_id) REFERENCES public.web_versions(id);


--
-- Name: web_download_events web_download_events_edition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_download_events
    ADD CONSTRAINT web_download_events_edition_id_fkey FOREIGN KEY (edition_id) REFERENCES public.web_rhapsody_editions(id);


--
-- Name: web_event_publications web_event_publications_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_event_publications
    ADD CONSTRAINT web_event_publications_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE CASCADE;


--
-- Name: web_rhapsody_editions web_rhapsody_editions_pdf_media_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_rhapsody_editions
    ADD CONSTRAINT web_rhapsody_editions_pdf_media_id_fkey FOREIGN KEY (pdf_media_id) REFERENCES public.web_media(id);


--
-- Name: web_versions web_versions_content_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.web_versions
    ADD CONSTRAINT web_versions_content_fk FOREIGN KEY (kind, key) REFERENCES public.web_content(kind, key);


--
-- Name: announcement_dispatches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.announcement_dispatches ENABLE ROW LEVEL SECURITY;

--
-- Name: web_audit_log web_audit_core_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY web_audit_core_read ON public.web_audit_log FOR SELECT TO authenticated USING (public.web_is_core_admin());


--
-- Name: web_audit_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_audit_log ENABLE ROW LEVEL SECURITY;

--
-- Name: web_permission_catalogue web_catalogue_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY web_catalogue_read ON public.web_permission_catalogue FOR SELECT TO authenticated USING (public.is_active_member());


--
-- Name: web_client_rate_limits; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_client_rate_limits ENABLE ROW LEVEL SECURITY;

--
-- Name: web_content; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_content ENABLE ROW LEVEL SECURITY;

--
-- Name: web_download_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_download_events ENABLE ROW LEVEL SECURITY;

--
-- Name: web_event_publications; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_event_publications ENABLE ROW LEVEL SECURITY;

--
-- Name: web_inbound_submissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_inbound_submissions ENABLE ROW LEVEL SECURITY;

--
-- Name: web_media; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_media ENABLE ROW LEVEL SECURITY;

--
-- Name: web_permission_catalogue; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_permission_catalogue ENABLE ROW LEVEL SECURITY;

--
-- Name: web_posts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_posts ENABLE ROW LEVEL SECURITY;

--
-- Name: web_rate_limits; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_rate_limits ENABLE ROW LEVEL SECURITY;

--
-- Name: web_rhapsody_editions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_rhapsody_editions ENABLE ROW LEVEL SECURITY;

--
-- Name: web_versions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.web_versions ENABLE ROW LEVEL SECURITY;

--
-- PostgreSQL database dump complete
--

\unrestrict erKF4Bp3QDriRFb70wp1NZhN8g7tJPwJFFMPE9Yhk2aiI9C8sCLnt1LkyaD7HAo

