\set ON_ERROR_STOP 1
-- Order approval, exercised as the API role: the rule, each refusal, a user without the permission, another company.
do $$ begin if not exists (select from pg_roles where rolname = 'erp_login') then create role erp_login login; end if; end $$;
grant execute on function pg_catalog.set_config(text, text, boolean) to erp_login;
grant erp_api to erp_login;

create or replace function pg_temp.eq(a anyelement, b anyelement, msg text) returns void language plpgsql as $$
begin if a is distinct from b then raise exception 'ASSERT % : got %, expected %', msg, a, b; end if; raise notice 'ok  %', msg; end $$;
-- p_code is the code of a refusal (core.fail), or the SQLSTATE of any other error (42501 = permission denied)
create or replace function pg_temp.fails(p_sql text, p_code text, msg text) returns void language plpgsql as $$
declare v_detail text; v_state text;
begin
  begin execute p_sql; exception when others then get stacked diagnostics v_detail = pg_exception_detail, v_state = returned_sqlstate; end;
  if coalesce(case when v_state = 'ERP01' then v_detail else v_state end, 'success') <> p_code then
    raise exception 'ASSERT % : expected %, got %', msg, p_code, coalesce(case when v_state = 'ERP01' then v_detail else v_state end, 'success');
  end if;
  raise notice 'ok  %', msg;
end $$;

-- fixtures, as the owner: a customer, a service to sell, a sales manager and a salesperson, and a second company
select id as company_id from core.company order by id limit 1 \gset
select set_config('app.user_id', '', false), set_config('app.company_ids', :'company_id', false) \g /dev/null
insert into core.unit (name, factor) values ('Approval test unit', 1) returning id as unit_id \gset
insert into catalog.category (name, costing_method) values ('Approval test', 'average') returning id as category_id \gset
insert into catalog.product (name, kind, is_stocked, category_id, unit_id, sales_price, service_creates)
  values ('Approval test service', 'service', false, :category_id, :unit_id, 6000, 'nothing') returning id as product_id \gset
select id as variant_id from catalog.variant where product_id = :product_id \gset
insert into core.party (name, is_customer) values ('Approval Test Customer', true) returning id as customer_id \gset
insert into core.party (name, kind) values ('Mona Manager', 'person') returning id as mona_party \gset
insert into core.party (name, kind) values ('Sal Seller', 'person') returning id as sal_party \gset
insert into core.app_user (login, party_id, kind, company_id) values ('mona.approval', :mona_party, 'internal', :company_id) returning id as mona_id \gset
insert into core.app_user (login, party_id, kind, company_id) values ('sal.approval', :sal_party, 'internal', :company_id) returning id as sal_id \gset
insert into core.user_role select :mona_id, id from core.role where code in ('employee', 'sales_manager');
insert into core.user_role select :sal_id, id from core.role where code in ('employee', 'sales_user');
select core.company_open('Approval Other Co', 'GB') as other_company \gset
insert into core.party (name, kind) values ('Olga Other', 'person') returning id as olga_party \gset
insert into core.app_user (login, party_id, kind, company_id) values ('olga.approval', :olga_party, 'internal', :other_company) returning id as olga_id \gset
insert into core.user_role select :olga_id, id from core.role where code in ('employee', 'sales_manager');

-- from here on as the API role. To change user: reset role, set the identity, set role.
set session authorization erp_login;

-- the salesperson writes two quotations: one of 12000 before tax, one of 6000
select set_config('app.user_id', :'sal_id', false), set_config('app.company_ids', :'company_id', false) \g /dev/null
set role erp_api;
insert into sales.sales_order (party_id) values (:customer_id) returning id as big_order \gset
insert into sales.sales_order_line (order_id, variant_id, quantity) values (:big_order, :variant_id, 2);
insert into sales.sales_order (party_id) values (:customer_id) returning id as small_order \gset
insert into sales.sales_order_line (order_id, variant_id, quantity) values (:small_order, :variant_id, 1);
select pg_temp.eq((select net_total from sales.sales_order where id = :big_order), 12000::numeric, 'the large quotation totals 12000 before tax');
select pg_temp.fails(format('select custom.approval_threshold_set(%s)', 10000), '42501', 'a salesperson may not set the threshold');

-- the sales manager sets the threshold
reset role;
select set_config('app.user_id', :'mona_id', false) \g /dev/null
set role erp_api;
select pg_temp.fails('select custom.approval_threshold_set(-5)', 'threshold_invalid', 'a threshold of zero or less is refused');
select pg_temp.eq(custom.approval_threshold_set(10000), 10000::numeric, 'a sales manager sets the threshold');
select pg_temp.eq((select amount from custom.approval_threshold), 10000::numeric, 'the threshold is readable by sales people of the company');
select pg_temp.fails(format('insert into custom.order_approval (order_id, company_id, approved_by) values (%s, %s, %s)', :big_order, :company_id, :mona_id),
                     '42501', 'the API role cannot write an approval, even for a sales manager');

-- the salesperson: the large order is held, the small one goes through
reset role;
select set_config('app.user_id', :'sal_id', false) \g /dev/null
set role erp_api;
select pg_temp.fails(format('select sales.order_confirm(%s)', :big_order), 'approval_required', 'an order above the threshold is held');
select pg_temp.eq((select state from sales.sales_order where id = :big_order), 'draft', 'the held order is still a quotation');
select pg_temp.fails(format('select custom.order_approve(%s)', :big_order), '42501', 'a salesperson may not approve');
select sales.order_confirm(:small_order) \g /dev/null
select pg_temp.eq((select state from sales.sales_order where id = :small_order), 'confirmed', 'an order under the threshold is confirmed without approval');

-- another company's sales manager sees nothing of it
reset role;
select set_config('app.user_id', :'olga_id', false), set_config('app.company_ids', :'other_company', false) \g /dev/null
set role erp_api;
select pg_temp.fails(format('select custom.order_approve(%s)', :big_order), 'not_found', 'another company''s manager cannot approve the order');
select pg_temp.eq((select count(*) from custom.approval_threshold), 0::bigint, 'another company''s manager does not see the threshold');

-- the sales manager approves, the salesperson confirms
reset role;
select set_config('app.user_id', :'mona_id', false), set_config('app.company_ids', :'company_id', false) \g /dev/null
set role erp_api;
select pg_temp.eq(custom.order_approve(:big_order) is not distinct from (select name from sales.sales_order where id = :big_order), true, 'a sales manager approves the order');
select pg_temp.eq((select approved_by from custom.order_approval where order_id = :big_order), :mona_id::bigint, 'the approval records who approved');
reset role;
select set_config('app.user_id', :'sal_id', false) \g /dev/null
set role erp_api;
select sales.order_confirm(:big_order) \g /dev/null
select pg_temp.eq((select state from sales.sales_order where id = :big_order), 'confirmed', 'once approved, the order is confirmed');
select pg_temp.fails(format('select custom.order_approve(%s)', :small_order), '42501', 'a salesperson still may not approve');
reset role;
select set_config('app.user_id', :'mona_id', false) \g /dev/null
set role erp_api;
select pg_temp.fails(format('select custom.order_approve(%s)', :big_order), 'order_not_quotation', 'a confirmed order has nothing left to approve');
select pg_temp.eq(custom.approval_threshold_set(null) is null, true, 'null removes the threshold');
select pg_temp.eq((select count(*) from custom.approval_threshold), 0::bigint, 'no threshold is left');
