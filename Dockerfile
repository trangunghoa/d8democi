# syntax=docker/dockerfile:1
#
# Production image for the Drupal 11 site, built for Kubernetes.
#
# - Stateless: code + vendor are baked in; user uploads live in
#   /var/www/html/web/sites/default/files, which should be a mounted volume (PVC).
# - Configuration comes from environment variables (see settings.php):
#   DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD, DB_DRIVER, DRUPAL_HASH_SALT,
#   DRUPAL_TRUSTED_HOST_PATTERNS, DRUPAL_REVERSE_PROXY, ...
# - Runs as www-data (uid 33) on port 8080; Apache access/error logs go to stdout/stderr.
#
# Build: docker build -t d8democi-drupal:latest .

ARG PHP_VERSION=8.3

############################
# Base: PHP + Apache + extensions Drupal 11 needs
############################
FROM php:${PHP_VERSION}-apache-bookworm AS base

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        libfreetype6-dev libjpeg62-turbo-dev libpng-dev libwebp-dev \
        libzip-dev libicu-dev libpq-dev \
        default-mysql-client unzip; \
    docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp; \
    docker-php-ext-install -j"$(nproc)" gd opcache pdo_mysql pdo_pgsql zip intl bcmath; \
    pecl install apcu; \
    docker-php-ext-enable apcu; \
    apt-get purge -y --auto-remove libfreetype6-dev libjpeg62-turbo-dev libpng-dev libwebp-dev libzip-dev libicu-dev libpq-dev; \
    apt-get install -y --no-install-recommends libfreetype6 libjpeg62-turbo libpng16-16 libwebp7 libzip4 libicu72 libpq5; \
    rm -rf /var/lib/apt/lists/* /tmp/pear

############################
# Build: composer install (no dev)
############################
FROM base AS build

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
ENV COMPOSER_ALLOW_SUPERUSER=1
WORKDIR /var/www/html

# Install dependencies first so this layer is cached until composer files change.
COPY composer.json composer.lock ./
COPY scripts/ scripts/
RUN composer install --no-dev --no-interaction --no-progress --prefer-dist \
        --no-scripts --no-autoloader

# Project code (custom themes/modules, settings.php, config, drush).
COPY . .
RUN composer install --no-dev --no-interaction --no-progress --prefer-dist --optimize-autoloader \
    # Composer scaffold skips .htaccess (Pantheon uses nginx); Apache needs it.
    && cp web/core/assets/scaffold/files/htaccess web/.htaccess \
    && rm -rf web/sites/default/files && mkdir -p web/sites/default/files

############################
# Runtime
############################
FROM base AS runtime

ENV APACHE_DOCUMENT_ROOT=/var/www/html/web \
    PATH=/var/www/html/vendor/bin:$PATH

RUN set -eux; \
    mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"; \
    { \
      echo 'memory_limit=256M'; \
      echo 'upload_max_filesize=32M'; \
      echo 'post_max_size=32M'; \
      echo 'max_execution_time=60'; \
      echo 'expose_php=Off'; \
      echo 'log_errors=On'; \
      echo 'error_log=/dev/stderr'; \
      echo 'display_errors=Off'; \
      echo '; Drupal'"'"'s .htaccess sets zend.assertions=0; match it to avoid a warning per request.'; \
      echo 'zend.assertions=0'; \
      echo 'opcache.memory_consumption=192'; \
      echo 'opcache.interned_strings_buffer=16'; \
      echo 'opcache.max_accelerated_files=20000'; \
      echo 'opcache.validate_timestamps=0'; \
      echo 'apc.shm_size=64M'; \
    } > "$PHP_INI_DIR/conf.d/zz-drupal.ini"; \
    a2enmod rewrite headers expires remoteip; \
    sed -ri 's!/var/www/html!${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/sites-available/*.conf; \
    sed -ri 's!Listen 80$!Listen 8080!' /etc/apache2/ports.conf; \
    sed -ri 's!<VirtualHost \*:80>!<VirtualHost *:8080>!' /etc/apache2/sites-available/000-default.conf; \
    { \
      echo 'ServerName localhost'; \
      echo 'ServerTokens Prod'; \
      echo 'ServerSignature Off'; \
      echo '<Directory ${APACHE_DOCUMENT_ROOT}>'; \
      echo '  AllowOverride All'; \
      echo '  Require all granted'; \
      echo '</Directory>'; \
    } > /etc/apache2/conf-enabled/zz-drupal.conf

WORKDIR /var/www/html
COPY --from=build --chown=root:root /var/www/html /var/www/html
# Code is read-only for the web user; only the files dir (the volume) is writable.
RUN chown www-data:www-data web/sites/default/files

USER www-data
EXPOSE 8080
VOLUME ["/var/www/html/web/sites/default/files"]

# Kubernetes ignores Docker HEALTHCHECK; use readiness/liveness probes
# (e.g. httpGet /user/login on port 8080) in the Deployment instead.
CMD ["apache2-foreground"]
