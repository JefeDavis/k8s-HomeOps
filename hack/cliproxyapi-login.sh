#!/usr/bin/env bash
# Re-run an OAuth login for CLIProxyAPI inside the running pod.
#
# Use when the logs show the provider's refresh token is dead, e.g.:
#   kubectl -n ai logs deploy/cliproxyapi | grep invalid_grant
#
# The login runs in the pod and writes the new token to the auth PVC
# (/data/.cli-proxy-api); the server's file watcher picks it up without a restart.
# The OAuth callback goes to localhost:<port> in your browser, so this script
# port-forwards that port to the pod while the login waits.
#
# Usage: hack/cliproxyapi-login.sh [provider]
#   provider: claude (default), codex, or any <name> for which the binary has
#             --<name>-login. Set CALLBACK_PORT for providers not listed below.
#
# If the browser redirect ends on a page that won't load, copy the full
# http://localhost:<port>/callback?code=... URL and run: curl '<url>'
set -euo pipefail

NAMESPACE="${NAMESPACE:-ai}"
TARGET="deploy/cliproxyapi"
PROVIDER="${1:-claude}"

case "$PROVIDER" in
  claude) default_port=54545 ;;
  codex) default_port=1455 ;;
  *) default_port="" ;;
esac
PORT="${CALLBACK_PORT:-$default_port}"
if [[ -z "$PORT" ]]; then
  echo "No known callback port for '$PROVIDER'; set CALLBACK_PORT." >&2
  exit 1
fi

command -v kubectl >/dev/null || { echo "kubectl is required" >&2; exit 1; }

kubectl -n "$NAMESPACE" rollout status "$TARGET" --timeout=60s >/dev/null

echo "Port-forwarding localhost:$PORT -> $TARGET:$PORT for the OAuth callback"
kubectl -n "$NAMESPACE" port-forward "$TARGET" "$PORT:$PORT" >/dev/null &
pf_pid=$!
trap 'kill "$pf_pid" 2>/dev/null || true' EXIT

echo "Starting $PROVIDER login; open the printed URL in your browser."
kubectl -n "$NAMESPACE" exec -it "$TARGET" -- \
  /CLIProxyAPI/CLIProxyAPI \
  --config /etc/cliproxyapi/config.yaml \
  "--${PROVIDER}-login" \
  --no-browser \
  --oauth-callback-port "$PORT"

echo
echo "Auth files:"
kubectl -n "$NAMESPACE" exec "$TARGET" -- ls -la /data/.cli-proxy-api
echo
echo "Recent auth log lines:"
kubectl -n "$NAMESPACE" logs "$TARGET" --since=2m | grep -iE 'auth|refresh|client load' | tail -5 || true
