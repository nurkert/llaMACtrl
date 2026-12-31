#!/bin/sh
# Fails when something that must stay private is in the tree: keys, private mail addresses,
# or a public address that is not from the ranges reserved for documentation.
# Run before every push; the test workflow runs it too.
set -eu
cd "$(dirname "$0")/.."
status=0
check() { # description, extended regex
    if hits=$(git grep -I -n -E -e "$2" -- . ':!Tools/check-secrets.sh' 2>/dev/null); then
        echo "✘ $1"; echo "$hits" | cut -c1-160; status=1
    fi
}
check "private key material" 'BEGIN [A-Z ]*PRIVATE KEY|PrivateKey *= *[A-Za-z0-9+/]{40,}'
check "API token" '(sk|hf|gho|ghp)[-_][A-Za-z0-9]{20,}|Bearer [A-Za-z0-9_-]{32,}'
check "private mail address" '[A-Za-z0-9._-]+@(icloud|me|gmail|gmx|web|outlook|proton)\.[a-z]+'
# Public IPv4: anything that is not loopback, private, CGNAT, link-local or a documentation range.
public=$(git grep -I -h -o -E '([0-9]{1,3}\.){3}[0-9]{1,3}' -- . ':!Tools/check-secrets.sh' | sort -u |
    grep -v -E '^(0\.|10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.|255\.|224\.|1\.1\.1\.1$|1\.0\.0\.1$|8\.8\.8\.8$)' || true)
if [ -n "$public" ]; then echo "✘ public address:"; echo "$public"; status=1; fi
[ "$status" = 0 ] && echo "✔ nothing private found"
exit "$status"
