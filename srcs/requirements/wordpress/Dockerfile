# Dockerfile Wordpress
# Build context: srcs/requirements/wordpress

FROM debian:bookworm

# wget            : downloads WordPress and WP-CLI
# ca-certificates : needed by wget
# php-fpm         : the FastCGI process manager NGINX forwards .php requests to
# php-cli         : provides /usr/bin/php — WP-CLI is a PHP script and cannot run without it
# php-mysql       : the driver PHP uses to talk to MariaDB
# mariadb-client  : provides mariadb-admin, used by the entrypoint to test if the DB is up
RUN apt-get update && apt-get install -y --no-install-recommends \
	ca-certificates \
	wget \
	php8.2-fpm \
	php8.2-cli \
	php8.2-mysql \
	mariadb-client \
	&& rm -rf /var/lib/apt/lists/*

# Download, unpack to staging, delete the archive.
# WordPress, pinned to one release and checked against its SHA-1 before use.
# -O is the file wget saves to, -C is where tar unpacks it.
ARG WP_VERSION=7.0.9
ARG WP_SHA1=c4a877ac1fe1c831d98516854ad17909388581b4
RUN mkdir -p /var/www \
    && wget -q -O /tmp/wp.tar.gz "https://wordpress.org/wordpress-${WP_VERSION}.tar.gz" \
    && echo "${WP_SHA1}  /tmp/wp.tar.gz" > /tmp/wp.tar.gz.sha1 \
    && sha1sum -c /tmp/wp.tar.gz.sha1 \
    && tar -xzf /tmp/wp.tar.gz -C /var/www \
    && rm /tmp/wp.tar.gz /tmp/wp.tar.gz.sha1

# WP-CLI, pinned to one release and checked against its SHA-512 before use.
ARG WP_CLI_VERSION=3.0.1
ARG WP_CLI_SHA512=1483f4d6e463633adf961044b8dee3d231e74a5b44351cc37705ae42d48314262bd8f026218347211fab8b515d270f678d9665b97359de90c050403c70b6b66d
RUN wget -q -O /tmp/wp-cli.phar \
		"https://github.com/wp-cli/wp-cli/releases/download/v${WP_CLI_VERSION}/wp-cli-${WP_CLI_VERSION}.phar" \
	&& echo "${WP_CLI_SHA512}  /tmp/wp-cli.phar" > /tmp/wp-cli.phar.sha512 \
	&& sha512sum -c /tmp/wp-cli.phar.sha512 \
	&& chmod +x /tmp/wp-cli.phar \
	&& mv /tmp/wp-cli.phar /usr/local/bin/wp \
	&& rm /tmp/wp-cli.phar.sha512

COPY conf/www.conf /etc/php/8.2/fpm/pool.d/www.conf

COPY tools/initialization.sh /usr/local/bin/initialization.sh
RUN chmod +x /usr/local/bin/initialization.sh

EXPOSE 9000

ENTRYPOINT ["/usr/local/bin/initialization.sh"]