-- The company's own rules live in this add-on, in the schema "custom". SORlean's objects are used, never changed, so
-- a SORlean upgrade leaves these rules working. Applied by server/bootstrap.py after SORlean's own migrations, in one
-- transaction, and recorded in public.sorlean_addon_migration: this file is never edited once applied. The next
-- change is 0002_<what>.sql.
create schema custom;
comment on schema custom is 'Add-on custom: this company''s own tables, rules and actions.';
grant usage on schema custom to erp_api;

-- The grant above makes the schema an extension: every function of it whose comment starts with "@action" is served
-- by SORlean at POST /extensions/custom/actions/<function name>, as the caller. This first one says what is installed.
create function custom.status() returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public as $$
begin
  perform core.require('core', 'admin');
  return jsonb_build_object(
    'sorlean_migration', (select max(version) from public.sorlean_migration),
    'addons', (select coalesce(jsonb_agg(jsonb_build_object('addon', addon, 'version', version, 'name', name, 'applied_at', applied_at)
                                         order by addon, version), '[]'::jsonb)
                 from public.sorlean_addon_migration));
end $$;
comment on function custom.status() is '@action What this installation runs: SORlean''s migration version and every add-on migration applied, with its date. For administrators.';
revoke execute on function custom.status() from public;
grant execute on function custom.status() to erp_api;
