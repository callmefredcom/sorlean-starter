-- EXAMPLE, not installed: copy it to addons/custom/migrations/NNNN_order_approval.sql (the next free number) with
-- its test (test.sql, to addons/custom/tests/order_approval.sql) to install it, or read it as the pattern for a rule.
--
-- Rule: a sales order whose total before tax is above its company's threshold cannot be confirmed until a sales
-- manager approves it.
--
--   requirement                                control                                           test
--   a sales manager sets the threshold         custom.approval_threshold_set (@action)           "a sales manager sets the threshold", "... may not set"
--   an order above it waits for approval       hook custom.order_check_approval on               "an order above the threshold is held"
--                                              sales.sales_order.confirmed, core.fail
--   only a sales manager approves              custom.order_approve (@action), core.require      "a salesperson may not approve", "... approves"
--   other companies see and change nothing     core.require_row, row-level security on company   "another company's manager ..."
--   approvals are written by the action only   tables flagged append-only                        "the API role cannot write an approval"
--   sales people read them                     core.role_grant: read on the domain custom        "the threshold is readable by sales people"
--
-- Everything is in the schema custom; SORlean's objects are used, never changed. The tables are written like SORlean's
-- own and the last line, core.apply_extension_conventions, writes their row-level security, grants and indexes.
-- Data this migration adds: two rows in core.role_grant (the sales roles read the domain custom) and one in core.hook.

create table custom.approval_threshold (
  like core._base including all,
  company_id bigint not null unique default core.company_id() references core.company on delete cascade,
  amount     numeric not null check (amount > 0)
);
comment on table custom.approval_threshold is 'Per company: sales orders whose total before tax exceeds amount need an approval before confirmation. | flags: append-only';
comment on column custom.approval_threshold.company_id is 'Company the threshold applies to.';
comment on column custom.approval_threshold.amount is 'Total before tax, in the company''s currency, above which an order waits for approval.';

create table custom.order_approval (
  like core._base including all,
  order_id    bigint not null unique references sales.sales_order on delete cascade,
  company_id  bigint not null references core.company,
  approved_by bigint not null default core.uid() references core.app_user,
  approved_at timestamptz not null default now()
);
comment on table custom.order_approval is 'A sales manager''s approval of one sales order above the threshold. | flags: append-only';
comment on column custom.order_approval.order_id is 'The approved sales order.';
comment on column custom.order_approval.company_id is 'Company of the order.';
comment on column custom.order_approval.approved_by is 'The sales manager who approved (server set).';
comment on column custom.order_approval.approved_at is 'When the order was approved (server set).';

-- read: people who work with sales, in the companies of their request. Written by the actions below only.
insert into core.role_grant (role_id, domain, level, scope)
select id, 'custom', 'read', 'all' from core.role where code in ('sales_user', 'sales_manager') on conflict do nothing;

create function custom.approval_threshold_set(p_amount numeric) returns numeric language plpgsql set app.action = 'on' as $$
declare v_company bigint := core.company_id();
begin
  perform core.require('sales', 'admin');
  if v_company is null then
    perform core.fail('company_required', 'no active company', 'Send the company in X-Company-Ids.');
  end if;
  if p_amount is null then
    delete from custom.approval_threshold where company_id = v_company;
  elsif p_amount <= 0 then
    perform core.fail('threshold_invalid', 'the threshold must be above zero', 'Send a positive amount, or null to stop asking for approvals.', 'amount');
  else
    insert into custom.approval_threshold (company_id, amount) values (v_company, p_amount)
    on conflict (company_id) do update set amount = excluded.amount;
  end if;
  perform core.emit('custom.approval_threshold.changed', 'core.company', v_company, jsonb_build_object('amount', p_amount), v_company);
  return p_amount;
end $$;
comment on function custom.approval_threshold_set(numeric) is '@action Set the total before tax above which the active company''s sales orders need an approval; null removes it. For sales managers. Returns the amount.';

-- runs inside core.emit, in the confirming transaction: raising refuses the confirmation and rolls it back
create function custom.order_check_approval(p_order_id bigint, p_payload jsonb) returns void language plpgsql as $$
declare o record; v_limit numeric;
begin
  select id, name, company_id, net_total into o from sales.sales_order where id = p_order_id;
  select amount into v_limit from custom.approval_threshold where company_id = o.company_id;
  if v_limit is not null and o.net_total > v_limit and not exists (select 1 from custom.order_approval where order_id = o.id) then
    perform core.fail('approval_required', format('%s is over the approval threshold of %s', coalesce(o.name, 'the order'), v_limit),
                      format('A sales manager approves it first: POST /extensions/custom/actions/order_approve with {"order_id": %s}.', o.id));
  end if;
end $$;
insert into core.hook (topic, handler, sequence) values ('sales.sales_order.confirmed', 'custom.order_check_approval', 1);

create function custom.order_approve(p_order_id bigint) returns text language plpgsql set app.action = 'on' as $$
declare o record;
begin
  perform core.require_row('sales.sales_order', p_order_id, 'read');
  perform core.require('sales', 'admin');
  select id, name, state, company_id into o from sales.sales_order where id = p_order_id for update;
  if o.state not in ('draft', 'sent') then
    perform core.fail('order_not_quotation', format('the order is %s; only a quotation waits for an approval', o.state),
                      'Nothing to approve: the order is already confirmed or cancelled.');
  end if;
  insert into custom.order_approval (order_id, company_id, approved_by) values (o.id, o.company_id, core.uid())
  on conflict (order_id) do nothing;
  perform core.emit('custom.order.approved', 'sales.sales_order', o.id, '{}'::jsonb, o.company_id);
  return o.name;
end $$;
comment on function custom.order_approve(bigint) is '@action Approve a sales order above the approval threshold, so that it can be confirmed. For sales managers. Returns the order''s name.';

-- row-level security, grants, indexes; the functions that change data run with definer rights, the actions are callable
select core.apply_extension_conventions('custom');
