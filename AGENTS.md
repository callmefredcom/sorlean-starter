You are working on one company's own SORlean. SORlean is a schema-first, headless ERP: every business rule,
permission and state machine lives in the PostgreSQL schema. This repository does not contain SORlean. It names the
release to run (SORLEAN_VERSION) and holds what this company adds to it (addons/). A push to main deploys it.

WHERE THINGS LIVE
- SORLEAN_VERSION: the SORlean release this installation runs, e.g. v0.5.0. Changing it is an upgrade.
- addons/custom/: the company's own rules, in the schema "custom".
  migrations/NNNN_<what>.sql: one file per change, applied in order when a deployment starts, never edited afterwards.
  SORlean's gateway serves the schema as an extension: GET /extensions lists its actions and tables, and the web
  client shows them on its Custom screen. A table secured by SORlean's conventions (below) is a resource like
  SORlean's own, at /custom/<table>s, with its list and record screens. There is no Python to write for that.
  tests/*.sql: the assertions for every rule.
  public/ (optional, SORlean 0.9.0 and later): a front end of the company's own. Static files with an index.html,
  served at /heads/custom/ from the same origin as the API, under its content security policy: scripts, styles and
  fonts are files in that folder (no CDN, no inline script), in vanilla JavaScript. It holds no rule: it calls the
  API as the signed-in person and shows what the database answers, each refusal with its message and hint. The web
  client keeps the person's key for the browser tab in sessionStorage under "sorlean.key": the page reads it, and
  when there is none it sends the person to /app/ to sign in and come back. Never put a key in the page's files.
  Build one when the person asks for a screen of their own (a phone app for the field, a wallboard, a counter
  screen); the web client's Custom screen already lists and edits every table without it. Examples with their SQL:
  https://github.com/callmefredcom/sorlean-showcase
- examples/order_approval/: a complete rule with its test (not installed). The pattern to copy.
- tests/smoke.py: the running gateway checked over HTTP. ./test.sh: runs everything, the way a deployment would.
- Dockerfile: SORlean at the pinned release plus addons/. .railway/railway.ts: the deployment, as code.
- .sorlean/<version>/: SORlean itself, fetched by ./test.sh (ignored by git, read-only for you). Read before your
  first change: client/public/docs/extending.md, vocabulary.md and architecture.md in it, and the schema in sql/.

WHICH KIND OF CHANGE IS IT
1. Data and settings: a custom field, a workflow, a dashboard, a user, a role, a price list. No code. Do it through the
   API or the MCP server with the person's key (docs: /docs/extending "Custom fields without DDL", /docs/workflows,
   /docs/mcp on the installation). Prefer this whenever it is enough.
   Which of SORlean's business domains the company uses is a setting too (SORlean 0.8.0 and later): GET /core/domains
   lists them with what each covers, what it needs and whether it is on, and GET /me names the ones that are off. A
   domain that is off keeps its tables and rows and is closed to everyone. When the person asks for something a
   switched-off domain already does (stock, a point of sale, projects), propose switching it on before building a
   table of your own. Switching is the person's decision: they do it on the Domains screen, or approve
   POST /core/actions/domain_activate, domain_deactivate or domain_keep (docs: /docs/modules). SORLEAN_DOMAINS in
   .railway/railway.ts is read with the first company only; changing it later changes nothing.
2. A rule, a table, an action or an integration of the company's own: a migration in addons/custom/, with its test.
   This file is about that.
3. A change to SORlean's own tables, functions or screens: not here. Never alter an object outside your add-on's
   schema: the next upgrade compares SORlean's schema with a fresh install and refuses to start. Say so, say what
   can be done in this repository instead (a hook, a custom field, a table or an action of the company's own), and
   do that when it meets the need. When only a change to SORlean itself would, write the request as an issue text
   for the person to file at https://github.com/callmefredcom/sorlean/issues, with no company name, data or
   screenshot in it. Do not push to the SORlean repository, fork it or open a pull request there unless the person
   asks for exactly that; then it comes from their fork, and it reaches this installation only once it is merged,
   released and SORLEAN_VERSION is moved.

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
- A table is written like SORlean's own: like core._base including all; company_id bigint not null default
  core.company_id() references core.company for company-owned rows; owner_id for rows someone is responsible for;
  deleted_at for a trash; a comment on the table and on each column. The table comment may end with "| flags: ..."
  (audited, append-only = written by your actions alone, private, internal, shared), and the comment of a state
  column with [action-only].
- End every migration that adds or changes a table or a function with
    select core.apply_extension_conventions('custom');
  It writes the triggers, the row-level security, the grants and the indexes, and makes the functions that change data
  security definer. Never write policies, grants or those triggers by hand. It refuses, with the reason, a table
  without a comment, and a table without company_id that is neither a child of another row nor flagged shared.
  A table of an earlier migration that secures itself keeps doing so once its comment ends with "| flags: manual".
- Who reads and writes the rows: the schema's name is a permission domain. Administrators have it; every other role
  sees nothing until it holds a grant on "custom" (core.role_grant: level read or write, scope all, own or party). A
  grant is a decision of the person who owns the process: propose it, and they give it on the Custom screen ("Who
  may use it"), or it is a row in your migration when the rule itself needs it. Say in your report who can see a new
  table. Rows belong to the company in company_id; a request only sees its own companies.
- An action is a function in "custom" whose comment starts with "@action". Name it <entity>_<verb>, name its
  arguments p_<name> (p_<entity>_id for the row it acts on) and declare it once (no second function of the same
  name), with set app.action = 'on'. It checks its caller first: core.require_row('custom.<entity>', p_<entity>_id,
  'write') or core.require(domain, level). End its comment with [when state in (...)] when it applies in some states
  only. A read-only one is declared stable. It is served at POST /extensions/custom/actions/<name> with the
  arguments as the JSON body, as the caller, offered to agents (MCP), on the Custom screen and on the record.
- Mail is queued in SQL and sent by SORlean's worker, through the provider the person set in the hosting platform's
  variables (SORLEAN_EMAIL_PROVIDER with RESEND_API_KEY, BREVO_API_KEY or SORLEAN_SMTP_*, SORLEAN_MAIL_FROM,
  SORLEAN_BASE_URL; steps for the person: /docs/deploy "Set up e-mail"). To mail from a rule: a row in
  comms.template (code, name, entity,
  subject, body with {{column}} placeholders of that entity's row), then comms.send_template(code, row id) in your
  action; the mail goes to the row's party_id unless you pass party ids. comms.post_message(entity, id, body,
  'email_out', subject, party_ids) sends a body you wrote. Both leave a row in comms.delivery (queued, then sent, or
  failed with failure_reason). Never call a mail provider from Python, never ask for its key, and test the queued
  row, not the sending. When the variables are missing, nothing is mailed: tell the person which ones to set.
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
  schema <name>, secured by core.apply_extension_conventions('<name>') like "custom": a second extension.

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
- Deleting or purging data, restoring a backup, changing roles or grants on the live installation, switching a
  business domain on or off.
- Anything that needs a secret. Secrets live only in the hosting platform's variables: never in this repository, in
  a file, in a log or in the conversation. Never print the value of SORLEAN_ADMIN_KEY or of any other variable.
- A new dependency (addons/<name>/requirements.txt) or a change to the Dockerfile.

DEFINITION OF DONE
1. ./test.sh passes, with new assertions for the new rule, its refusals, a user without the permission and another
   company.
2. The migration's header says what the rule is and maps each requirement to its control and its test.
3. No object outside your add-on's schema was altered, no deployed migration was touched, no secret was written.
4. Your report says what you changed, what you ran and the results, and plainly what you did not verify.
