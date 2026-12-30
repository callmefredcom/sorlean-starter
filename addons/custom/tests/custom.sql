\set ON_ERROR_STOP 1
-- The add-on's own rules, exercised as the API role on a freshly started database (./test.sh): what each rule does,
-- what it refuses, and what a user without the permission gets. Every new rule adds its assertions below.
do $$ begin if not exists (select from pg_roles where rolname = 'erp_login') then create role erp_login login; end if; end $$;
-- the test session stands in for the gateway's owner-side code, which is what sets the identity settings
grant execute on function pg_catalog.set_config(text, text, boolean) to erp_login;
grant erp_api to erp_login;

-- fixtures: the administrator the first start created, and an employee without administration rights
select id as admin_id, company_id from core.app_user where login = 'admin' \gset
insert into core.party (name, kind, company_id) values ('Tess Tester', 'person', :company_id) returning id as tess_party \gset
insert into core.app_user (login, party_id, kind, company_id) values ('tess', :tess_party, 'internal', :company_id) returning id as tess_id \gset
insert into core.user_role select :tess_id, id from core.role where code = 'employee';

create or replace function pg_temp.eq(a anyelement, b anyelement, msg text) returns void language plpgsql as $$
begin if a is distinct from b then raise exception 'ASSERT % : got %, expected %', msg, a, b; end if; raise notice 'ok  %', msg; end $$;
create or replace function pg_temp.denied(p_sql text, p_states text[], msg text) returns void language plpgsql as $$
declare v_state text;
begin
  begin execute p_sql; exception when others then get stacked diagnostics v_state = returned_sqlstate; end;
  if v_state is null or not v_state = any(p_states) then raise exception 'ASSERT % : expected one of %, got %', msg, p_states, coalesce(v_state, 'success'); end if;
  raise notice 'ok  %', msg;
end $$;

-- from here on as the API role. To change user: reset role, set the identity, set role (the owner-side code of the
-- gateway is what sets the identity; the API role cannot)
set session authorization erp_login;

-- custom.status
select set_config('app.user_id', :'admin_id', false), set_config('app.company_ids', :'company_id', false) \g /dev/null
set role erp_api;
select pg_temp.eq(custom.status() -> 'addons' @> '[{"addon": "custom", "version": 1}]', true, 'an administrator reads what is installed');
select pg_temp.eq((custom.status() ->> 'sorlean_migration')::int > 0, true, 'the status names SORlean''s migration version');
reset role;
select set_config('app.user_id', :'tess_id', false) \g /dev/null
set role erp_api;
select pg_temp.denied('select custom.status()', array['42501'], 'an employee may not read what is installed');

-- the API role uses the schema, it never changes it
select pg_temp.denied('create table custom.sneaky (id int)', array['42501'], 'the API role cannot create tables in custom');
select pg_temp.denied('select * from public.sorlean_addon_migration', array['42501'], 'the API role cannot read the migration ledger directly');
select pg_temp.denied($$select set_config('app.user_id', '1', false)$$, array['42501'], 'the API role cannot change who it acts for');
