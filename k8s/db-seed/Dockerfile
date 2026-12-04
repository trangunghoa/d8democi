# MariaDB image that loads a sanitized copy of the site database on first start.
# Build the seed file first with: k8s/make-db-seed.sh
FROM mariadb:10.11
COPY seed.sql.gz /docker-entrypoint-initdb.d/
