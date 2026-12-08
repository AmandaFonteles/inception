#!/bin/sh
# Checks Inception's own files against the subject's rules.
# Run from the repo root: sh srcs/requirements/tools/check_subject.sh
# Exit code: 0 = every rule respected, 1 = at least one rule broken.

# Inception's files only (not .gitlab-ci.yml), minus this script,
# which contains the forbidden words as patterns.
FILES=$(find srcs Makefile -type f ! -name check_subject.sh)
STATUS=0

# $1 = what the rule forbids, $2 = regex that finds a violation
check() {
	# shellcheck disable=SC2086 # FILES must split into one argument per file
	grep -nHE "$2" $FILES
	case $? in
		0) echo "FORBIDDEN: $1" >&2; STATUS=1 ;;
		1) ;;   # no match: rule respected
		*) echo "ERROR: grep could not run the check for: $1" >&2; STATUS=1 ;;
	esac
}

check "the latest tag"          'latest'
check "an image with no tag"    '^[[:space:]]*image:[[:space:]]*[^:[:space:]]+[[:space:]]*$'
check "host network"            'network(_mode)?:[[:space:]]*"?host|--network[= ]host'
check "links"                   '^[[:space:]]*links:'
check "infinite loop: tail -f"  'tail -f'
check "infinite loop: sleep"    'sleep infinity'
check "infinite loop: while"    'while true'

# Base images: only debian or alpine, always with a tag.
# shellcheck disable=SC2086 # FILES must split into one argument per file
if grep -nHE '^FROM' $FILES | grep -vE 'FROM[[:space:]]+(debian|alpine):[^[:space:]]+[[:space:]]*$'; then
	echo "FORBIDDEN: a base image other than debian:<tag> or alpine:<tag>" >&2
	STATUS=1
fi

exit "$STATUS"
