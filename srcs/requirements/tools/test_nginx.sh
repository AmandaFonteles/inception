#!/bin/sh
# Runtime checks on the nginx image: the subject's "port 443 only,
# TLSv1.2 or TLSv1.3 only" rule, tested on a running container.
# Usage:  sh srcs/requirements/tools/test_nginx.sh <image>
#   CI:    sh srcs/requirements/tools/test_nginx.sh "$CI_REGISTRY_IMAGE/nginx:$CI_COMMIT_SHORT_SHA"
#   local: sh srcs/requirements/tools/test_nginx.sh nginx:1.0
# Exit code: 0 = every check passed, 1 = at least one failed.

IMAGE=$1
NAME=test-nginx
STATUS=0

# $1 = what is checked, rest = command that must succeed
check() {
	desc=$1; shift
	if "$@" >/dev/null 2>&1; then echo "ok:   $desc"; else echo "FAIL: $desc" >&2; STATUS=1; fi
}

# $1 = what is checked, rest = command that must fail
check_refused() {
	desc=$1; shift
	if "$@" >/dev/null 2>&1; then echo "FAIL: $desc" >&2; STATUS=1; else echo "ok:   $desc"; fi
}

# succeeds if a handshake with protocol $1 works; SECLEVEL=0 so the
# client itself never refuses an old protocol: only the server decides
# shellcheck disable=SC2329 # called indirectly, as an argument of check/check_refused
tls() {
	docker exec "$NAME" openssl s_client -connect 127.0.0.1:443 "$1" -cipher 'DEFAULT@SECLEVEL=0'
}

# nginx resolves "wordpress" (fastcgi_pass) at startup: point it at
# localhost so the container starts without the rest of the stack.
# Default bridge network, no published port: nothing clashes with a running stack.
docker run -d --name "$NAME" --add-host wordpress:127.0.0.1 "$IMAGE" >/dev/null || exit 1
sleep 2 # let nginx bind 443

if [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" != true ]; then
	echo "FAIL: container is not running" >&2
	docker logs "$NAME"
	docker rm -f "$NAME" >/dev/null
	exit 1
fi

# PID 1 must be the nginx master itself, not a shell or a loop.
check "PID 1 is nginx" test "$(docker exec "$NAME" cat /proc/1/comm)" = nginx

# Listening TCP sockets: state 0A = LISTEN, local port in hex (01BB = 443).
PORTS=$(docker exec "$NAME" cat /proc/net/tcp /proc/net/tcp6 2>/dev/null \
	| awk '$4 == "0A" { split($2, a, ":"); print a[2] }' | sort -u)
check "listens on 443 and nothing else" test "$PORTS" = 01BB

check         "accepts TLS 1.3" tls -tls1_3
check         "accepts TLS 1.2" tls -tls1_2
check_refused "refuses TLS 1.1" tls -tls1_1
check_refused "refuses TLS 1.0" tls -tls1

docker rm -f "$NAME" >/dev/null
exit "$STATUS"