--
-- PostgreSQL database dump
--

\restrict H0UjXyO2vdfL7o7lgdDSiLP2YpPTU4vplefxIShLp7AsMbgr5VedUMtlc9j9Ptf

-- Dumped from database version 17.12 (82f091e)
-- Dumped by pg_dump version 18.3

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: grp; Type: SCHEMA; Schema: -; Owner: neondb_owner
--

CREATE SCHEMA grp;


ALTER SCHEMA grp OWNER TO neondb_owner;

--
-- Name: pg_trgm; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public;


--
-- Name: EXTENSION pg_trgm; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pg_trgm IS 'text similarity measurement and index searching based on trigrams';


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: ai_extractions; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.ai_extractions (
    extraction_id bigint NOT NULL,
    ai_request_id bigint,
    model_name character varying(100),
    prompt_version character varying(50),
    extracted_json jsonb NOT NULL,
    confidence numeric(5,2),
    validation_errors jsonb,
    created_at timestamp without time zone DEFAULT now()
);


ALTER TABLE grp.ai_extractions OWNER TO neondb_owner;

--
-- Name: ai_extractions_extraction_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.ai_extractions_extraction_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.ai_extractions_extraction_id_seq OWNER TO neondb_owner;

--
-- Name: ai_extractions_extraction_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.ai_extractions_extraction_id_seq OWNED BY grp.ai_extractions.extraction_id;


--
-- Name: ai_requests; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.ai_requests (
    ai_request_id bigint NOT NULL,
    created_by_user_id bigint,
    source_channel character varying(30),
    input_language character varying(30),
    input_mode character varying(20),
    raw_text text,
    translated_text text,
    audio_url text,
    created_at timestamp without time zone DEFAULT now(),
    CONSTRAINT ai_requests_input_mode_check CHECK (((input_mode)::text = ANY (ARRAY[('TEXT'::character varying)::text, ('VOICE'::character varying)::text])))
);


ALTER TABLE grp.ai_requests OWNER TO neondb_owner;

--
-- Name: ai_requests_ai_request_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.ai_requests_ai_request_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.ai_requests_ai_request_id_seq OWNER TO neondb_owner;

--
-- Name: ai_requests_ai_request_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.ai_requests_ai_request_id_seq OWNED BY grp.ai_requests.ai_request_id;


--
-- Name: alembic_version; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.alembic_version (
    version_num character varying(32) NOT NULL
);


ALTER TABLE grp.alembic_version OWNER TO neondb_owner;

--
-- Name: countries; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.countries (
    country_id bigint NOT NULL,
    country_code character varying(3) NOT NULL,
    country_name character varying(100) NOT NULL,
    phone_code character varying(10),
    currency_code character varying(3),
    is_service_country boolean DEFAULT false,
    is_active boolean DEFAULT true,
    created_at timestamp without time zone DEFAULT now()
);


ALTER TABLE grp.countries OWNER TO neondb_owner;

--
-- Name: countries_country_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

ALTER TABLE grp.countries ALTER COLUMN country_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME grp.countries_country_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: departments; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.departments (
    department_id bigint NOT NULL,
    dept_code character varying(50) NOT NULL,
    dept_name character varying(150) NOT NULL,
    is_active boolean DEFAULT true
);


ALTER TABLE grp.departments OWNER TO neondb_owner;

--
-- Name: departments_department_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.departments_department_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.departments_department_id_seq OWNER TO neondb_owner;

--
-- Name: departments_department_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.departments_department_id_seq OWNED BY grp.departments.department_id;


--
-- Name: emp_dept_map; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.emp_dept_map (
    user_id bigint NOT NULL,
    department_id bigint NOT NULL,
    is_primary boolean DEFAULT false
);


ALTER TABLE grp.emp_dept_map OWNER TO neondb_owner;

--
-- Name: emp_roles; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.emp_roles (
    role_id bigint NOT NULL,
    role_name character varying(60) NOT NULL
);


ALTER TABLE grp.emp_roles OWNER TO neondb_owner;

--
-- Name: emp_roles_map; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.emp_roles_map (
    user_id bigint NOT NULL,
    role_id bigint NOT NULL
);


ALTER TABLE grp.emp_roles_map OWNER TO neondb_owner;

--
-- Name: escalation_rules; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.escalation_rules (
    escalation_rule_id bigint NOT NULL,
    dept_id bigint,
    priority character varying(15),
    breach_after_hours integer NOT NULL,
    escalate_to_level character varying(20),
    escalate_to_role character varying(60),
    is_active boolean DEFAULT true,
    CONSTRAINT escalation_rules_escalate_to_level_check CHECK (((escalate_to_level)::text = ANY (ARRAY[('MANDAL'::character varying)::text, ('DISTRICT'::character varying)::text, ('STATE'::character varying)::text])))
);


ALTER TABLE grp.escalation_rules OWNER TO neondb_owner;

--
-- Name: escalation_rules_escalation_rule_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.escalation_rules_escalation_rule_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.escalation_rules_escalation_rule_id_seq OWNER TO neondb_owner;

--
-- Name: escalation_rules_escalation_rule_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.escalation_rules_escalation_rule_id_seq OWNED BY grp.escalation_rules.escalation_rule_id;


--
-- Name: field_visits; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.field_visits (
    visit_id bigint NOT NULL,
    ticket_id bigint,
    visited_by bigint,
    visit_time timestamp without time zone DEFAULT now(),
    notes text,
    photo_url text
);


ALTER TABLE grp.field_visits OWNER TO neondb_owner;

--
-- Name: field_visits_visit_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.field_visits_visit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.field_visits_visit_id_seq OWNER TO neondb_owner;

--
-- Name: field_visits_visit_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.field_visits_visit_id_seq OWNED BY grp.field_visits.visit_id;


--
-- Name: issue_categories; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.issue_categories (
    category_id bigint NOT NULL,
    dept_id bigint,
    category_name character varying(150) NOT NULL,
    subcategory_name character varying(150),
    is_active boolean DEFAULT true
);


ALTER TABLE grp.issue_categories OWNER TO neondb_owner;

--
-- Name: issue_categories_category_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.issue_categories_category_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.issue_categories_category_id_seq OWNER TO neondb_owner;

--
-- Name: issue_categories_category_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.issue_categories_category_id_seq OWNED BY grp.issue_categories.category_id;


--
-- Name: org_units; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.org_units (
    org_unit_id bigint NOT NULL,
    org_type character varying(30),
    org_name character varying(150),
    org_code character varying(50),
    parent_org_unit_id bigint,
    latitude numeric(10,6),
    longitude numeric(10,6),
    is_active boolean DEFAULT true,
    created_at timestamp without time zone DEFAULT now()
);


ALTER TABLE grp.org_units OWNER TO neondb_owner;

--
-- Name: org_units_org_unit_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.org_units_org_unit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.org_units_org_unit_id_seq OWNER TO neondb_owner;

--
-- Name: org_units_org_unit_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.org_units_org_unit_id_seq OWNED BY grp.org_units.org_unit_id;


--
-- Name: roles_role_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.roles_role_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.roles_role_id_seq OWNER TO neondb_owner;

--
-- Name: roles_role_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.roles_role_id_seq OWNED BY grp.emp_roles.role_id;


--
-- Name: routing_rules; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.routing_rules (
    rule_id bigint NOT NULL,
    dept_id bigint,
    category_id bigint,
    priority character varying(15),
    org_type character varying(30),
    keyword_pattern text,
    target_role character varying(60),
    target_level character varying(20),
    sla_hours integer DEFAULT 48,
    is_active boolean DEFAULT true,
    CONSTRAINT routing_rules_target_level_check CHECK (((target_level)::text = ANY (ARRAY[('GP'::character varying)::text, ('MANDAL'::character varying)::text, ('DISTRICT'::character varying)::text, ('STATE'::character varying)::text])))
);


ALTER TABLE grp.routing_rules OWNER TO neondb_owner;

--
-- Name: routing_rules_rule_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.routing_rules_rule_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.routing_rules_rule_id_seq OWNER TO neondb_owner;

--
-- Name: routing_rules_rule_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.routing_rules_rule_id_seq OWNED BY grp.routing_rules.rule_id;


--
-- Name: sys_user_roles; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.sys_user_roles (
    id integer NOT NULL,
    role character varying(100)
);


ALTER TABLE grp.sys_user_roles OWNER TO neondb_owner;

--
-- Name: sys_user_roles_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

ALTER TABLE grp.sys_user_roles ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME grp.sys_user_roles_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: ticket_assignments; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.ticket_assignments (
    assignment_id bigint NOT NULL,
    ticket_id bigint,
    assigned_to_user_id bigint,
    assigned_to_org_unit_id bigint,
    assigned_dept_id bigint,
    assigned_role character varying(60),
    assigned_by_user_id bigint,
    assigned_at timestamp without time zone DEFAULT now(),
    unassigned_at timestamp without time zone,
    assignment_type character varying(30) DEFAULT 'AUTO'::character varying,
    CONSTRAINT ticket_assignments_assignment_type_check CHECK (((assignment_type)::text = ANY (ARRAY[('AUTO'::character varying)::text, ('MANUAL'::character varying)::text, ('ESCALATION'::character varying)::text])))
);


ALTER TABLE grp.ticket_assignments OWNER TO neondb_owner;

--
-- Name: ticket_assignments_assignment_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.ticket_assignments_assignment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.ticket_assignments_assignment_id_seq OWNER TO neondb_owner;

--
-- Name: ticket_assignments_assignment_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.ticket_assignments_assignment_id_seq OWNED BY grp.ticket_assignments.assignment_id;


--
-- Name: ticket_attachments; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.ticket_attachments (
    attachment_id bigint NOT NULL,
    ticket_id bigint,
    file_name character varying(255),
    file_type character varying(80),
    file_url text,
    uploaded_by bigint,
    uploaded_at timestamp without time zone DEFAULT now()
);


ALTER TABLE grp.ticket_attachments OWNER TO neondb_owner;

--
-- Name: ticket_attachments_attachment_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.ticket_attachments_attachment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.ticket_attachments_attachment_id_seq OWNER TO neondb_owner;

--
-- Name: ticket_attachments_attachment_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.ticket_attachments_attachment_id_seq OWNED BY grp.ticket_attachments.attachment_id;


--
-- Name: ticket_comments; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.ticket_comments (
    comment_id bigint NOT NULL,
    ticket_id bigint,
    commented_by bigint,
    comment_text text NOT NULL,
    visibility character varying(20) DEFAULT 'PUBLIC'::character varying,
    created_at timestamp without time zone DEFAULT now(),
    CONSTRAINT ticket_comments_visibility_check CHECK (((visibility)::text = ANY (ARRAY[('PUBLIC'::character varying)::text, ('INTERNAL'::character varying)::text])))
);


ALTER TABLE grp.ticket_comments OWNER TO neondb_owner;

--
-- Name: ticket_comments_comment_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.ticket_comments_comment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.ticket_comments_comment_id_seq OWNER TO neondb_owner;

--
-- Name: ticket_comments_comment_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.ticket_comments_comment_id_seq OWNED BY grp.ticket_comments.comment_id;


--
-- Name: ticket_status_history; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.ticket_status_history (
    status_hist_id bigint NOT NULL,
    ticket_id bigint,
    old_status character varying(30),
    new_status character varying(30) NOT NULL,
    changed_by bigint,
    change_reason text,
    changed_at timestamp without time zone DEFAULT now()
);


ALTER TABLE grp.ticket_status_history OWNER TO neondb_owner;

--
-- Name: ticket_status_history_status_hist_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.ticket_status_history_status_hist_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.ticket_status_history_status_hist_id_seq OWNER TO neondb_owner;

--
-- Name: ticket_status_history_status_hist_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.ticket_status_history_status_hist_id_seq OWNED BY grp.ticket_status_history.status_hist_id;


--
-- Name: tickets; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.tickets (
    ticket_id bigint NOT NULL,
    ticket_number character varying(40) NOT NULL,
    created_by_user_id bigint,
    org_unit_id bigint,
    address_text text,
    ward_no character varying(30),
    landmark character varying(200),
    latitude numeric(10,6),
    longitude numeric(10,6),
    department_id bigint,
    category_id bigint,
    priority character varying(15) NOT NULL,
    title character varying(200),
    description text NOT NULL,
    source_channel character varying(30),
    current_status character varying(30) NOT NULL,
    reopened_count integer DEFAULT 0,
    sla_due_at timestamp without time zone,
    resolved_at timestamp without time zone,
    closed_at timestamp without time zone,
    ai_confidence numeric(5,2),
    ai_used boolean DEFAULT false,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    CONSTRAINT tickets_current_status_check CHECK (((current_status)::text = ANY (ARRAY[('OPEN'::character varying)::text, ('ASSIGNED'::character varying)::text, ('IN_PROGRESS'::character varying)::text, ('ON_HOLD'::character varying)::text, ('RESOLVED'::character varying)::text, ('CLOSED'::character varying)::text, ('REJECTED'::character varying)::text]))),
    CONSTRAINT tickets_priority_check CHECK (((priority)::text = ANY (ARRAY[('LOW'::character varying)::text, ('MEDIUM'::character varying)::text, ('HIGH'::character varying)::text, ('CRITICAL'::character varying)::text]))),
    CONSTRAINT tickets_source_channel_check CHECK (((source_channel)::text = ANY (ARRAY[('WEB'::character varying)::text, ('MOBILE'::character varying)::text, ('CALL'::character varying)::text, ('WHATSAPP'::character varying)::text, ('IVR'::character varying)::text, ('OFFICE'::character varying)::text])))
);


ALTER TABLE grp.tickets OWNER TO neondb_owner;

--
-- Name: tickets_ticket_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.tickets_ticket_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.tickets_ticket_id_seq OWNER TO neondb_owner;

--
-- Name: tickets_ticket_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.tickets_ticket_id_seq OWNED BY grp.tickets.ticket_id;


--
-- Name: user_type; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.user_type (
    user_type_id character varying(100) NOT NULL,
    user_type character varying(100)
);


ALTER TABLE grp.user_type OWNER TO neondb_owner;

--
-- Name: users; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.users (
    user_id bigint NOT NULL,
    phone character varying(30),
    email character varying(255) NOT NULL,
    password_hash text NOT NULL,
    is_verified boolean DEFAULT false,
    is_active boolean DEFAULT true,
    created_at timestamp without time zone DEFAULT now(),
    display_name character varying(100),
    first_name character varying(100) NOT NULL,
    last_name character varying(100) NOT NULL,
    address_line1 character varying(255) NOT NULL,
    address_line2 character varying(255),
    city character varying(100) NOT NULL,
    state character varying(100) NOT NULL,
    postal_code character varying(20) NOT NULL,
    sub_district character varying(100) NOT NULL,
    district character varying(100) NOT NULL,
    local_body character varying(100) NOT NULL,
    user_type character varying(100),
    country_id bigint NOT NULL
);


ALTER TABLE grp.users OWNER TO neondb_owner;

--
-- Name: users_user_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.users_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.users_user_id_seq OWNER TO neondb_owner;

--
-- Name: users_user_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.users_user_id_seq OWNED BY grp.users.user_id;


--
-- Name: vw_assignee_workload; Type: VIEW; Schema: grp; Owner: neondb_owner
--

CREATE VIEW grp.vw_assignee_workload AS
 SELECT a.assigned_to_user_id,
    count(*) FILTER (WHERE ((t.current_status)::text = ANY (ARRAY[('OPEN'::character varying)::text, ('ASSIGNED'::character varying)::text, ('IN_PROGRESS'::character varying)::text]))) AS active_tickets,
    count(*) FILTER (WHERE ((t.current_status)::text = ANY (ARRAY[('RESOLVED'::character varying)::text, ('CLOSED'::character varying)::text]))) AS closed_tickets
   FROM (grp.ticket_assignments a
     JOIN grp.tickets t ON ((t.ticket_id = a.ticket_id)))
  WHERE (a.unassigned_at IS NULL)
  GROUP BY a.assigned_to_user_id;


ALTER VIEW grp.vw_assignee_workload OWNER TO neondb_owner;

--
-- Name: vw_daily_ticket_trend; Type: VIEW; Schema: grp; Owner: neondb_owner
--

CREATE VIEW grp.vw_daily_ticket_trend AS
 SELECT date(created_at) AS day,
    department_id,
    count(*) AS tickets_created
   FROM grp.tickets t
  GROUP BY (date(created_at)), department_id;


ALTER VIEW grp.vw_daily_ticket_trend OWNER TO neondb_owner;

--
-- Name: vw_ticket_sla; Type: VIEW; Schema: grp; Owner: neondb_owner
--

CREATE VIEW grp.vw_ticket_sla AS
 SELECT ticket_id,
    ticket_number,
    department_id,
    priority,
    current_status,
    created_at,
    sla_due_at,
        CASE
            WHEN ((current_status)::text = ANY (ARRAY[('RESOLVED'::character varying)::text, ('CLOSED'::character varying)::text])) THEN (resolved_at <= sla_due_at)
            ELSE (now() <= sla_due_at)
        END AS within_sla
   FROM grp.tickets t;


ALTER VIEW grp.vw_ticket_sla OWNER TO neondb_owner;

--
-- Name: work_orders; Type: TABLE; Schema: grp; Owner: neondb_owner
--

CREATE TABLE grp.work_orders (
    work_order_id bigint NOT NULL,
    ticket_id bigint,
    work_type character varying(100),
    estimated_cost numeric(12,2),
    vendor_name character varying(150),
    status character varying(30) DEFAULT 'CREATED'::character varying,
    created_at timestamp without time zone DEFAULT now(),
    CONSTRAINT work_orders_status_check CHECK (((status)::text = ANY (ARRAY[('CREATED'::character varying)::text, ('APPROVED'::character varying)::text, ('IN_PROGRESS'::character varying)::text, ('COMPLETED'::character varying)::text, ('CANCELLED'::character varying)::text])))
);


ALTER TABLE grp.work_orders OWNER TO neondb_owner;

--
-- Name: work_orders_work_order_id_seq; Type: SEQUENCE; Schema: grp; Owner: neondb_owner
--

CREATE SEQUENCE grp.work_orders_work_order_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE grp.work_orders_work_order_id_seq OWNER TO neondb_owner;

--
-- Name: work_orders_work_order_id_seq; Type: SEQUENCE OWNED BY; Schema: grp; Owner: neondb_owner
--

ALTER SEQUENCE grp.work_orders_work_order_id_seq OWNED BY grp.work_orders.work_order_id;


--
-- Name: ai_extractions extraction_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ai_extractions ALTER COLUMN extraction_id SET DEFAULT nextval('grp.ai_extractions_extraction_id_seq'::regclass);


--
-- Name: ai_requests ai_request_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ai_requests ALTER COLUMN ai_request_id SET DEFAULT nextval('grp.ai_requests_ai_request_id_seq'::regclass);


--
-- Name: departments department_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.departments ALTER COLUMN department_id SET DEFAULT nextval('grp.departments_department_id_seq'::regclass);


--
-- Name: emp_roles role_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_roles ALTER COLUMN role_id SET DEFAULT nextval('grp.roles_role_id_seq'::regclass);


--
-- Name: escalation_rules escalation_rule_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.escalation_rules ALTER COLUMN escalation_rule_id SET DEFAULT nextval('grp.escalation_rules_escalation_rule_id_seq'::regclass);


--
-- Name: field_visits visit_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.field_visits ALTER COLUMN visit_id SET DEFAULT nextval('grp.field_visits_visit_id_seq'::regclass);


--
-- Name: issue_categories category_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.issue_categories ALTER COLUMN category_id SET DEFAULT nextval('grp.issue_categories_category_id_seq'::regclass);


--
-- Name: org_units org_unit_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.org_units ALTER COLUMN org_unit_id SET DEFAULT nextval('grp.org_units_org_unit_id_seq'::regclass);


--
-- Name: routing_rules rule_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.routing_rules ALTER COLUMN rule_id SET DEFAULT nextval('grp.routing_rules_rule_id_seq'::regclass);


--
-- Name: ticket_assignments assignment_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments ALTER COLUMN assignment_id SET DEFAULT nextval('grp.ticket_assignments_assignment_id_seq'::regclass);


--
-- Name: ticket_attachments attachment_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_attachments ALTER COLUMN attachment_id SET DEFAULT nextval('grp.ticket_attachments_attachment_id_seq'::regclass);


--
-- Name: ticket_comments comment_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_comments ALTER COLUMN comment_id SET DEFAULT nextval('grp.ticket_comments_comment_id_seq'::regclass);


--
-- Name: ticket_status_history status_hist_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_status_history ALTER COLUMN status_hist_id SET DEFAULT nextval('grp.ticket_status_history_status_hist_id_seq'::regclass);


--
-- Name: tickets ticket_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets ALTER COLUMN ticket_id SET DEFAULT nextval('grp.tickets_ticket_id_seq'::regclass);


--
-- Name: users user_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.users ALTER COLUMN user_id SET DEFAULT nextval('grp.users_user_id_seq'::regclass);


--
-- Name: work_orders work_order_id; Type: DEFAULT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.work_orders ALTER COLUMN work_order_id SET DEFAULT nextval('grp.work_orders_work_order_id_seq'::regclass);


--
-- Name: ai_extractions ai_extractions_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ai_extractions
    ADD CONSTRAINT ai_extractions_pkey PRIMARY KEY (extraction_id);


--
-- Name: ai_requests ai_requests_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ai_requests
    ADD CONSTRAINT ai_requests_pkey PRIMARY KEY (ai_request_id);


--
-- Name: alembic_version alembic_version_pkc; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.alembic_version
    ADD CONSTRAINT alembic_version_pkc PRIMARY KEY (version_num);


--
-- Name: countries countries_country_code_uk; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.countries
    ADD CONSTRAINT countries_country_code_uk UNIQUE (country_code);


--
-- Name: countries countries_country_name_uk; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.countries
    ADD CONSTRAINT countries_country_name_uk UNIQUE (country_name);


--
-- Name: countries countries_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.countries
    ADD CONSTRAINT countries_pkey PRIMARY KEY (country_id);


--
-- Name: departments departments_dept_code_key; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.departments
    ADD CONSTRAINT departments_dept_code_key UNIQUE (dept_code);


--
-- Name: departments departments_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.departments
    ADD CONSTRAINT departments_pkey PRIMARY KEY (department_id);


--
-- Name: emp_dept_map emp_org_map_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_dept_map
    ADD CONSTRAINT emp_org_map_pkey PRIMARY KEY (user_id);


--
-- Name: escalation_rules escalation_rules_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.escalation_rules
    ADD CONSTRAINT escalation_rules_pkey PRIMARY KEY (escalation_rule_id);


--
-- Name: field_visits field_visits_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.field_visits
    ADD CONSTRAINT field_visits_pkey PRIMARY KEY (visit_id);


--
-- Name: issue_categories issue_categories_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.issue_categories
    ADD CONSTRAINT issue_categories_pkey PRIMARY KEY (category_id);


--
-- Name: org_units org_units_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.org_units
    ADD CONSTRAINT org_units_pkey PRIMARY KEY (org_unit_id);


--
-- Name: emp_roles roles_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (role_id);


--
-- Name: emp_roles roles_role_name_key; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_roles
    ADD CONSTRAINT roles_role_name_key UNIQUE (role_name);


--
-- Name: routing_rules routing_rules_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.routing_rules
    ADD CONSTRAINT routing_rules_pkey PRIMARY KEY (rule_id);


--
-- Name: sys_user_roles sys_user_roles_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.sys_user_roles
    ADD CONSTRAINT sys_user_roles_pkey PRIMARY KEY (id);


--
-- Name: ticket_assignments ticket_assignments_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments
    ADD CONSTRAINT ticket_assignments_pkey PRIMARY KEY (assignment_id);


--
-- Name: ticket_attachments ticket_attachments_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_attachments
    ADD CONSTRAINT ticket_attachments_pkey PRIMARY KEY (attachment_id);


--
-- Name: ticket_comments ticket_comments_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_comments
    ADD CONSTRAINT ticket_comments_pkey PRIMARY KEY (comment_id);


--
-- Name: ticket_status_history ticket_status_history_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_status_history
    ADD CONSTRAINT ticket_status_history_pkey PRIMARY KEY (status_hist_id);


--
-- Name: tickets tickets_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets
    ADD CONSTRAINT tickets_pkey PRIMARY KEY (ticket_id);


--
-- Name: tickets tickets_ticket_number_key; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets
    ADD CONSTRAINT tickets_ticket_number_key UNIQUE (ticket_number);


--
-- Name: emp_roles_map user_roles_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_roles_map
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (user_id, role_id);


--
-- Name: user_type user_type_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.user_type
    ADD CONSTRAINT user_type_pkey PRIMARY KEY (user_type_id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (user_id);


--
-- Name: work_orders work_orders_pkey; Type: CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.work_orders
    ADD CONSTRAINT work_orders_pkey PRIMARY KEY (work_order_id);


--
-- Name: idx_ai_extract_json; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_ai_extract_json ON grp.ai_extractions USING gin (extracted_json);


--
-- Name: idx_assign_ticket; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_assign_ticket ON grp.ticket_assignments USING btree (ticket_id);


--
-- Name: idx_assign_user; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_assign_user ON grp.ticket_assignments USING btree (assigned_to_user_id);


--
-- Name: idx_org_units_parent; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_org_units_parent ON grp.org_units USING btree (parent_org_unit_id);


--
-- Name: idx_org_units_type; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_org_units_type ON grp.org_units USING btree (org_type);


--
-- Name: idx_status_ticket; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_status_ticket ON grp.ticket_status_history USING btree (ticket_id);


--
-- Name: idx_tickets_created_at; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_tickets_created_at ON grp.tickets USING btree (created_at);


--
-- Name: idx_tickets_dept; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_tickets_dept ON grp.tickets USING btree (department_id);


--
-- Name: idx_tickets_org; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_tickets_org ON grp.tickets USING btree (org_unit_id);


--
-- Name: idx_tickets_status; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_tickets_status ON grp.tickets USING btree (current_status);


--
-- Name: idx_users_email; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_users_email ON grp.users USING btree (email);


--
-- Name: idx_users_phone; Type: INDEX; Schema: grp; Owner: neondb_owner
--

CREATE INDEX idx_users_phone ON grp.users USING btree (phone);


--
-- Name: ai_extractions ai_extractions_ai_request_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ai_extractions
    ADD CONSTRAINT ai_extractions_ai_request_id_fkey FOREIGN KEY (ai_request_id) REFERENCES grp.ai_requests(ai_request_id) ON DELETE CASCADE;


--
-- Name: ai_requests ai_requests_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ai_requests
    ADD CONSTRAINT ai_requests_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES grp.users(user_id);


--
-- Name: escalation_rules escalation_rules_dept_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.escalation_rules
    ADD CONSTRAINT escalation_rules_dept_id_fkey FOREIGN KEY (dept_id) REFERENCES grp.departments(department_id);


--
-- Name: field_visits field_visits_ticket_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.field_visits
    ADD CONSTRAINT field_visits_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES grp.tickets(ticket_id) ON DELETE CASCADE;


--
-- Name: field_visits field_visits_visited_by_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.field_visits
    ADD CONSTRAINT field_visits_visited_by_fkey FOREIGN KEY (visited_by) REFERENCES grp.users(user_id);


--
-- Name: issue_categories issue_categories_dept_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.issue_categories
    ADD CONSTRAINT issue_categories_dept_id_fkey FOREIGN KEY (dept_id) REFERENCES grp.departments(department_id);


--
-- Name: org_units org_units_parent_org_unit_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.org_units
    ADD CONSTRAINT org_units_parent_org_unit_id_fkey FOREIGN KEY (parent_org_unit_id) REFERENCES grp.org_units(org_unit_id);


--
-- Name: routing_rules routing_rules_category_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.routing_rules
    ADD CONSTRAINT routing_rules_category_id_fkey FOREIGN KEY (category_id) REFERENCES grp.issue_categories(category_id);


--
-- Name: routing_rules routing_rules_dept_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.routing_rules
    ADD CONSTRAINT routing_rules_dept_id_fkey FOREIGN KEY (dept_id) REFERENCES grp.departments(department_id);


--
-- Name: ticket_assignments ticket_assignments_assigned_by_user_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments
    ADD CONSTRAINT ticket_assignments_assigned_by_user_id_fkey FOREIGN KEY (assigned_by_user_id) REFERENCES grp.users(user_id);


--
-- Name: ticket_assignments ticket_assignments_assigned_dept_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments
    ADD CONSTRAINT ticket_assignments_assigned_dept_id_fkey FOREIGN KEY (assigned_dept_id) REFERENCES grp.departments(department_id);


--
-- Name: ticket_assignments ticket_assignments_assigned_to_org_unit_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments
    ADD CONSTRAINT ticket_assignments_assigned_to_org_unit_id_fkey FOREIGN KEY (assigned_to_org_unit_id) REFERENCES grp.org_units(org_unit_id);


--
-- Name: ticket_assignments ticket_assignments_assigned_to_user_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments
    ADD CONSTRAINT ticket_assignments_assigned_to_user_id_fkey FOREIGN KEY (assigned_to_user_id) REFERENCES grp.users(user_id);


--
-- Name: ticket_assignments ticket_assignments_ticket_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_assignments
    ADD CONSTRAINT ticket_assignments_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES grp.tickets(ticket_id) ON DELETE CASCADE;


--
-- Name: ticket_attachments ticket_attachments_ticket_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_attachments
    ADD CONSTRAINT ticket_attachments_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES grp.tickets(ticket_id) ON DELETE CASCADE;


--
-- Name: ticket_attachments ticket_attachments_uploaded_by_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_attachments
    ADD CONSTRAINT ticket_attachments_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES grp.users(user_id);


--
-- Name: ticket_comments ticket_comments_commented_by_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_comments
    ADD CONSTRAINT ticket_comments_commented_by_fkey FOREIGN KEY (commented_by) REFERENCES grp.users(user_id);


--
-- Name: ticket_comments ticket_comments_ticket_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_comments
    ADD CONSTRAINT ticket_comments_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES grp.tickets(ticket_id) ON DELETE CASCADE;


--
-- Name: ticket_status_history ticket_status_history_changed_by_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_status_history
    ADD CONSTRAINT ticket_status_history_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES grp.users(user_id);


--
-- Name: ticket_status_history ticket_status_history_ticket_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.ticket_status_history
    ADD CONSTRAINT ticket_status_history_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES grp.tickets(ticket_id) ON DELETE CASCADE;


--
-- Name: tickets tickets_category_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets
    ADD CONSTRAINT tickets_category_id_fkey FOREIGN KEY (category_id) REFERENCES grp.issue_categories(category_id);


--
-- Name: tickets tickets_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets
    ADD CONSTRAINT tickets_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES grp.users(user_id);


--
-- Name: tickets tickets_department_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets
    ADD CONSTRAINT tickets_department_id_fkey FOREIGN KEY (department_id) REFERENCES grp.departments(department_id);


--
-- Name: tickets tickets_org_unit_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.tickets
    ADD CONSTRAINT tickets_org_unit_id_fkey FOREIGN KEY (org_unit_id) REFERENCES grp.org_units(org_unit_id);


--
-- Name: emp_dept_map user_org_map_department_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_dept_map
    ADD CONSTRAINT user_org_map_department_id_fkey FOREIGN KEY (department_id) REFERENCES grp.departments(department_id);


--
-- Name: emp_dept_map user_org_map_user_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_dept_map
    ADD CONSTRAINT user_org_map_user_id_fkey FOREIGN KEY (user_id) REFERENCES grp.users(user_id) ON DELETE CASCADE;


--
-- Name: emp_roles_map user_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_roles_map
    ADD CONSTRAINT user_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES grp.emp_roles(role_id) ON DELETE CASCADE;


--
-- Name: emp_roles_map user_roles_user_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.emp_roles_map
    ADD CONSTRAINT user_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES grp.users(user_id) ON DELETE CASCADE;


--
-- Name: users users_country_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.users
    ADD CONSTRAINT users_country_id_fkey FOREIGN KEY (country_id) REFERENCES grp.countries(country_id);


--
-- Name: work_orders work_orders_ticket_id_fkey; Type: FK CONSTRAINT; Schema: grp; Owner: neondb_owner
--

ALTER TABLE ONLY grp.work_orders
    ADD CONSTRAINT work_orders_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES grp.tickets(ticket_id) ON DELETE CASCADE;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: cloud_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE cloud_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO neon_superuser WITH GRANT OPTION;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: cloud_admin
--

ALTER DEFAULT PRIVILEGES FOR ROLE cloud_admin IN SCHEMA public GRANT ALL ON TABLES TO neon_superuser WITH GRANT OPTION;


--
-- PostgreSQL database dump complete
--

\unrestrict H0UjXyO2vdfL7o7lgdDSiLP2YpPTU4vplefxIShLp7AsMbgr5VedUMtlc9j9Ptf

