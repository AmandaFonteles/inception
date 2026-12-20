#!/bin/sh
# Smoke test of the running stack, run on the Docker host (the VM).
# Works after a plain `make` as well as after the CI deploy.
# Usage: sh srcs/requirements/tools/smoke_test.sh
# Exit code: 0 = every check passed, 1 = at least one failed.

DOMAIN=afontele.42.fr
STATUS=0
CERT=$(mktemp)

# $1 = what is checked, rest = command that must succeed
check() {
	desc=$1; shift
	if "$@" >/dev/null 2>&1; then echo "ok:   $desc"; else echo "FAIL: $desc" >&2; STATUS=1; fi
}

# The site answers over HTTPS with a WordPress page, and the certificate
# matches the domain (curl checks it against the cert nginx serves).
# --resolve: test 127.0.0.1 directly, without relying on /etc/hosts.
# --retry: WordPress may still be waiting for MariaDB just after a deploy.
# shellcheck disable=SC2329 # called indirectly, as an argument of check
site_up() {
	curl --fail --silent --cacert "$CERT" --resolve "$DOMAIN:443:127.0.0.1" \
		--retry 20 --retry-delay 3 --retry-all-errors \
		"https://$DOMAIN/" | grep -q wp-content
}

# Succeeds only if nothing accepts connections on port $1.
# curl exit code 7 = "failed to connect": the port is closed.
# shellcheck disable=SC2329 # called indirectly, as an argument of check
port_closed() {
	curl --silent --output /dev/null --connect-timeout 3 "http://127.0.0.1:$1/"
	[ $? -eq 7 ]
}

# Public certificate only (the key stays in the container).
docker cp nginx:/etc/nginx/ssl/nginxincep.crt "$CERT"

check "https://$DOMAIN serves WordPress with a matching certificate" site_up

# NGINX on 443 must be the only way in.
check "port 80 is closed"   port_closed 80
check "port 3306 is closed" port_closed 3306
check "port 9000 is closed" port_closed 9000

# Each PID 1 must be the daemon itself (exec in the entrypoints), not a shell or a loop.
check "nginx: PID 1 is nginx"          test "$(docker exec nginx cat /proc/1/comm)" = nginx
check "mariadb: PID 1 is mysqld"       test "$(docker exec mariadb cat /proc/1/comm)" = mysqld
check "wordpress: PID 1 is php-fpm8.2" test "$(docker exec wordpress cat /proc/1/comm)" = php-fpm8.2

rm -f "$CERT"
exit "$STATUS"