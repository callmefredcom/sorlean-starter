import { defineRailway, github, postgres, project, redis, service } from "railway/iac";

// This installation on Railway in one apply: this repository built from its Dockerfile (SORlean at the release
// SORLEAN_VERSION names, plus addons/), PostgreSQL and Redis.
//   npm install --no-save railway && railway init --name sorlean && railway config plan && railway config apply --yes
// On its first start the service loads the schema, then creates the first company and an administrator whose API key
// is the SORLEAN_ADMIN_KEY variable (Variables tab). Every later push to the branch below builds and starts a new
// version once the tests have passed (.github/workflows/test.yml), which applies its pending migrations; the health
// check keeps the running version serving until the new one answers, so a migration that fails takes nothing down.
const REPO = "OWNER/REPOSITORY";            // this repository on GitHub
const REGION = "europe-west4-drams3a";

export default defineRailway(() => {
  const db = postgres("Postgres", { region: REGION });
  const cache = redis("Redis", { region: REGION });

  const web = service("sorlean", {
    source: github(REPO, { branch: "main", checkSuites: true }),   // a push deploys only once its GitHub Actions checks pass
    build: { builder: "DOCKERFILE", dockerfilePath: "Dockerfile" },   // its CMD starts the service: no start command here
    healthcheck: "/health",
    healthcheckTimeout: 300,                           // the first start loads the schema
    replicas: { [REGION]: 1 },
    env: {
      DATABASE_URL: db.env.DATABASE_URL,               // owner connection: used by the bootstrap at start
      REDIS_URL: cache.env.REDIS_URL,                  // rate limits, sessions and caches shared by every worker
      SORLEAN_GATEWAY_PASSWORD: { generator: "${{secret(40)}}", isSealed: true },
      SORLEAN_SECRET_KEY: { generator: "${{secret(64)}}", isSealed: true },
      SORLEAN_ADMIN_KEY: { generator: '${{secret(48, "abcdef0123456789")}}' },   // readable in the dashboard: the first sign-in
      SORLEAN_COMPANY_NAME: "My Company",              // read on the first start only
      SORLEAN_COUNTRY: "GB",                           // BE, FR, GB, LU or NL: the localisation pack loaded
      // SORLEAN_DOMAINS: "sales,crm",                 // the domains to keep switched on, read on first start (default: all)
    },
  });

  return project("sorlean", {
    // provider keys and tuning are set in the dashboard and left alone by this file
    variables: {
      ignore: ["RAILWAY_*", "GROQ_*", "HF_*", "ENABLEBANKING_*", "SORLEAN_RATE_*", "SORLEAN_SESSION_*", "SORLEAN_POOL_SIZE",
               "SORLEAN_THREADS", "WEB_CONCURRENCY", "RESEND_API_KEY", "BREVO_API_KEY", "SORLEAN_SMTP_*", "SORLEAN_EMAIL_PROVIDER",
               "SORLEAN_MAIL_FROM", "SORLEAN_BASE_URL", "SORLEAN_AUTO_MIGRATE", "SORLEAN_JOBS_EVERY", "SORLEAN_WORKER_EVERY", "R2_*"],
    },
    resources: [db, cache, web],
  });
});
