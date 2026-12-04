#!/usr/bin/env bash
# Builds k8s/db-seed/seed.sql.gz: a copy of the DDEV database that is safe to
# put in a public image. It removes user passwords and emails, sessions,
# caches, the site private key, and the AI API key stored in the "drupal_ai" key.
# Your DDEV database is NOT changed: the cleanup runs in a throwaway container.
#
# Usage (from the project root):  bash k8s/make-db-seed.sh
set -euo pipefail
cd "$(dirname "$0")/.."

SEED_DIR=k8s/db-seed
RAW="$SEED_DIR/raw.sql.gz"
NET=d8seed
DB=d8seed-db
DRUPAL_IMAGE=${DRUPAL_IMAGE:-d8democi-drupal:latest}

cleanup() { docker rm -f "$DB" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; rm -f "$RAW"; }
trap cleanup EXIT
cleanup

echo "1/5 Exporting the DDEV database"
ddev export-db --file="$RAW"

echo "2/5 Loading it into a throwaway MariaDB"
docker network create "$NET" >/dev/null
docker run -d --name "$DB" --network "$NET" \
  -e MARIADB_ROOT_PASSWORD=root -e MARIADB_DATABASE=db -e MARIADB_USER=db -e MARIADB_PASSWORD=db \
  -v "$PWD/$RAW:/docker-entrypoint-initdb.d/raw.sql.gz:ro" mariadb:10.11 >/dev/null
for i in $(seq 1 90); do
  docker exec "$DB" healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1 && break
  sleep 2
done
docker exec "$DB" healthcheck.sh --connect --innodb_initialized >/dev/null

echo "3/5 Removing passwords, emails, sessions and the AI API key"
docker run --rm --network "$NET" -e DB_HOST="$DB" "$DRUPAL_IMAGE" sh -c '
  drush sql:sanitize -y >/dev/null &&
  drush state:delete system.private_key &&
  drush state:set system.cron_key "$(head -c 32 /dev/urandom | md5sum | cut -c1-32)" &&
  drush php:eval "
    \$storage = \Drupal::entityTypeManager()->getStorage(\"key\");
    foreach (\$storage->loadMultiple() as \$key) {
      if (\$key->getKeyProvider()->getPluginId() === \"config\") { \$key->setKeyValue(\"\"); \$key->save(); }
    }"'

echo "4/5 Emptying cache tables and dumping"
docker exec "$DB" sh -c 'mariadb -uroot -proot db -N -e "SELECT table_name FROM information_schema.tables WHERE table_schema=\"db\" AND (table_name LIKE \"cache%\" OR table_name IN (\"sessions\",\"watchdog\"))" \
  | while read t; do mariadb -uroot -proot db -e "TRUNCATE \`$t\`"; done'
# Other modules keep their own copies of config (e.g. the config_export table).
# Drop every copy of key.key.* there too; the cleaned one stays in "config".
docker exec "$DB" sh -c 'mariadb -uroot -proot db -N -e "SELECT table_name FROM information_schema.columns WHERE table_schema=\"db\" AND table_name LIKE \"config%\" AND table_name <> \"config\" AND column_name=\"name\"" \
  | while read t; do mariadb -uroot -proot db -e "DELETE FROM \`$t\` WHERE name LIKE \"key.key.%\""; done'
docker exec "$DB" mariadb-dump -uroot -proot --single-transaction db | gzip > "$SEED_DIR/seed.sql.gz"

echo "5/5 Safety check"
if gunzip -c "$SEED_DIR/seed.sql.gz" | grep -Eq 'sk-ant-|key_value\\";s:[1-9]'; then
  echo "ERROR: an API key is still in the dump. Not safe to publish." >&2
  rm -f "$SEED_DIR/seed.sql.gz"; exit 1
fi
ls -lh "$SEED_DIR/seed.sql.gz"
echo "Done. Build the image with: docker build -t d8democi-db:latest $SEED_DIR"
