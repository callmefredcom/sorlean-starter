You are working on one company's own SORlean. SORlean is a schema-first, headless ERP: every business rule,
permission and state machine lives in the PostgreSQL schema. This repository does not contain SORlean. It names the
release to run (SORLEAN_VERSION) and holds what this company adds to it (addons/). A push to main deploys it.

WHERE THINGS LIVE
- SORLEAN_VERSION: the SORlean release this installation runs, e.g. v0.5.0. Changing it is an upgrade.
- addons/custom/: the company's own rules, in the schema "custom".
  migrations/NNNN_<what>.sql: one file per change, applied in order when a deployment starts, never edited afterwards.
  SORlean's gateway serves the schema as an extension: GET /extensions lists its actions and tables, and the web
  client shows them on its Custom screen. There is no Python to write for that.
  tests/*.sql: the assertions for every rule.
- examples/order_approval/: a complete rule with its test (not installed). The pattern to copy.
- tests/smoke.py: the running gateway checked over HTTP. ./test.sh: runs everything, the way a deployment would.
- Dockerfile: SORlean at the pinned release plus addons/. .railway/railway.ts: the deployment, as code.
- .sorlean/<version>/: SORlean itself, fetched by ./test.sh (ignored by git, read-only for you). Read before your
  first change: client/public/docs/extending.md, vocabulary.md and architecture.md in it, and the schema in sql/.

WHICH KIND OF CHANGE IS IT
1. Data and settings: a custom field, a workflow, a dashboard, a user, a role, a price list. No code. Do it through the
   API or the MCP server with the person's key (docs: /docs/extending "Custom fields without DDL", /docs/workflows,
   /docs/mcp on the installation). Prefer this whenever it is enough.
2. A rule, a table, an action or an integration of the company's own: a migration in addons/custom/, with its test.
   This file is about that.
3. A change to SORlean's own tables, functions or screens: not here. Never alter an object outside your add-on's
   schema: the next upgrade compares SORlean's schema with a fresh install and refuses to start. Say so, and propose
   a hook, a custom field or a request to the SORlean project instead.

HOW A RULE IS WRITTEN
- SQL only. Add addons/custom/migrations/NNNN_<what>.sql with the next number (no gaps; lower-case words). Start it
  with a comment: the rule in one sentence, then one line per requirement -> control -> test. Add its assertions to
  addons/custom/tests/. Python only moves data to outside services; a rule in Python fails review.
- Use SORlean, never change it. React to its events with a row in core.hook (the handler takes
  (entity_id bigint, payload jsonb); raising inside it refuses the action that emitted the event and rolls it back).
  Refuse with core.fail(code, message, hint, field): a stable snake_case code and a hint that says how to recover.
  Check permissions with core.require(domain, level), core.require_row(entity, id, level) and core.perm_scope.
  Announce with core.emit('custom.<entity>.<verb>', entity, id, payload, company_id), a literal topic.
  Rows you add to core.hook, core.role, core.role_grant, core.job and core.setting_definition are data, and allowed.
- An action is a function in "custom" whose comment starts with "@action". Name it <entity>_<verb>, name its
  arguments p_<name>, declare it once (no second function of the same name), revoke execute from public and grant it
  to erp_api. It is then served at POST /extensions/custom/actions/<name> with the arguments as the JSON body, as
  the caller, and offered to agents (MCP) and on the Custom screen.
  A function that changes data is security definer with set search_path = pg_catalog, public and
  set app.action = 'on', and checks the caller's permission first. A read-only one is declared stable.
- core.apply_conventions() only covers SORlean's own schemas. On every table of yours: a comment on the table and on
  each column, company_id for company-owned rows, enable row-level security, a select policy for erp_api on
  company_id = any (core.company_ids()) and core.perm_scope(...), grant select only, and an index on each foreign key.
  Writes go through your actions.
- SORlean's vocabulary: party, journal entry, stock movement, transfer, tax regime, price list. Dates end in _on,
  timestamps in _at, booleans start with is_, references end in _id or _ids.
- A migration runs in one transaction, without a user, on a database that holds real data: no
  create index concurrently, no vacuum, and say in its header what data it changes and why.

MIGRATIONS ARE PERMANENT
- Never edit, rename or delete a migration that was deployed: the next start is refused ("changed after it was
  applied"). A correction is a new migration.
- Retiring a rule is a new migration too: drop its objects and delete its rows in core.hook. Deleting its files
  leaves the rule running in the database.
- A second add-on (a compliance extension from /docs/extensions, say) gets its own folder addons/<name>/ and its own
  schema <name>, granted to erp_api like "custom": it is served as a second extension.

TEST BEFORE YOU PUSH
- ./test.sh starts the pinned SORlean on a scratch database exactly as a deployment does (schema, add-on migrations,
  first company), runs every addons/*/tests/*.sql as the API role, then starts the gateway and runs tests/smoke.py.
  It needs python3, psql and a PostgreSQL 15+ you may create databases on (PGHOST, PGPORT, PGUSER, PGPASSWORD).
- Every rule has assertions for what it does, each refusal (by code), a user who lacks the permission, and a user of
  another company. Tests create their own fixtures. In a test, change user the way the gateway does: reset role, set
  app.user_id and app.company_ids with set_config, then set role erp_api (see examples/order_approval/test.sql).
- Never skip or weaken a test to get a pass. If ./test.sh fails, the deployment would be refused the same way.

HOW A CHANGE REACHES PRODUCTION
- Work on a branch and open a pull request; the tests run on it. A person approves the merge to main: the merge is
  the deployment, made once the tests have passed on main too (a push whose tests fail is skipped). On start, the new
  version applies its pending migrations; if one fails, nothing of it is kept, the start is refused and the version
  that was running keeps serving. Read the deployment's log before you report.
- After the deployment, confirm what runs: POST /extensions/custom/actions/status (administrators) lists every migration applied.
- Try a rule that changes how people work on a staging copy first, when there is one.

UPGRADING SORLEAN
1. Read /docs/whats-new and /docs/upgrades of the new release. A person takes a backup of the production database.
2. Put the new release in SORLEAN_VERSION and run SORLEAN_UPGRADE_FROM=<the old release> ./test.sh: it starts the old
   release with your add-ons, upgrades that database to the new one, then runs every test.
3. Push that one-line change on its own, with nothing else in the commit. Upgrades only go forward: deploying an
   older release onto an upgraded database is refused.
.github/workflows/follow-release.yml rehearses step 2 daily and proposes the change (a pull request, or a branch
sorlean-<release> and an issue). Merging it is the upgrade: a person approves it, after the backup.

A PERSON APPROVES FIRST
- The merge to main, and anything run against the production database by hand.
- Deleting or purging data, restoring a backup, changing roles or grants on the live installation.
- Anything that needs a secret. Secrets live only in the hosting platform's variables: never in this repository, in
  a file, in a log or in the conversation. Never print the value of SORLEAN_ADMIN_KEY or of any other variable.
- A new dependency (addons/<name>/requirements.txt) or a change to the Dockerfile.

DEFINITION OF DONE
1. ./test.sh passes, with new assertions for the new rule, its refusals, a user without the permission and another
   company.
2. The migration's header says what the rule is and maps each requirement to its control and its test.
3. No object outside your add-on's schema was altered, no deployed migration was touched, no secret was written.
4. Your report says what you changed, what you ran and the results, and plainly what you did not verify.
