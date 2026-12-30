# Your SORlean: the release SORLEAN_VERSION names, plus your own rules from addons/. The image starts the way every
# SORlean does (server/bootstrap.py serve): it loads the schema on an empty database, applies pending migrations on an
# existing one (SORlean's, then each add-on's), and starts the gateway on $PORT. Give it DATABASE_URL (the owner
# connection), SORLEAN_GATEWAY_PASSWORD, SORLEAN_SECRET_KEY and, for the first start, SORLEAN_ADMIN_KEY.
FROM python:3.12-slim

RUN apt-get update -q && apt-get install -y -q --no-install-recommends postgresql-client && rm -rf /var/lib/apt/lists/*

# SORlean at the pinned release, with its Python packages and its PDF engine (verified against its checksum)
COPY SORLEAN_VERSION tools/fetch_sorlean.py /tmp/starter/
RUN python /tmp/starter/fetch_sorlean.py /sorlean "$(cat /tmp/starter/SORLEAN_VERSION)" && rm -rf /tmp/starter
WORKDIR /sorlean
RUN pip install --no-cache-dir -r requirements.txt && python server/bootstrap.py fetch-typst

# your add-ons, and the Python packages each one asks for
COPY addons/ addons/
RUN set -e; for r in addons/*/requirements.txt; do if [ -f "$r" ]; then pip install --no-cache-dir -r "$r"; fi; done

ENV PORT=8080
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=300s CMD python -c "import os,urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:' + os.environ.get('PORT', '8080') + '/health', timeout=4).status == 200 else 1)"
CMD ["python", "server/bootstrap.py", "serve"]
