# ADR 0019: CrowdSec AppSec as the external gateway WAF

Supersedes the "Web application firewall (Coraza)" part of
[ADR 0006](0006-gateway-api-ingress-with-coraza-waf.md). The rest of ADR 0006 (Gateway API, Envoy
Gateway, the internal/external split and ListenerSets) stands.

## Context

ADR 0006 bound **Coraza** to the external gateway as an Envoy dynamic module (`composer`), running
the OWASP Core Rule Set in blocking mode. The same gateway later gained the **CrowdSec** wasm
bouncer, which forwards each request to the CrowdSec **AppSec** component for inspection and checks
the source IP against CrowdSec decisions.

Coraza was the first WAF. AppSec runs its own copy of the CRS, alongside CrowdSec's
virtual-patching and generic rules, a bot challenge and IP reputation. That feature set proved the
better fit, so CrowdSec became the WAF. With both enabled, every external request went through the
CRS twice, in two engines with two sets of exclusions to tune. Coraza's `EnvoyExtensionPolicy` was dropped from the gateway
when its extension policies were merged into one (December 2026), leaving the dynamic module loaded
but unused.

## Decision

The external gateway's WAF is **CrowdSec AppSec**, called from the CrowdSec wasm bouncer in the
gateway's single `EnvoyExtensionPolicy` (`external-gateway`). Coraza and the Envoy dynamic-module
plumbing it needed (the `composer` image volume, the `dynamicModules` allowlist, `GODEBUG=cgocheck=0`
and the WAF access-log fields) are removed from the `EnvoyProxy`.

- AppSec runs in band and blocks: CrowdSec `base-config`, virtual patching (`vpatch-*`), generic
  rules and the CRS, with field-level CRS exclusions kept in the CrowdSec HelmRelease.
- The bouncer is **fail-closed** for both the LAPI and AppSec, and forwards request bodies up to
  64 KiB.
- Repeated AppSec blocks feed a CrowdSec scenario that bans the source IP across every host.
- The Lua filter that blocks abusive crawler and AI user-agents stays on the external gateway.
- The internal gateway still runs without a WAF.

## Rationale

CrowdSec offers more than the CRS alone:

- **Blocks become bans.** AppSec hits are CrowdSec events, so a client that keeps tripping rules is
  banned at the bouncer instead of being scored afresh on every request.
- **Virtual patching for known CVEs** comes from CrowdSec's maintained `vpatch-*` collection.
- **Bot challenge.** Browser traffic can be challenged without a separate bot-management layer, with
  per-host and per-path exemptions for native clients.
- **One rule engine, one place to tune.** CRS exclusions, virtual patches and bot-challenge
  exemptions all live in the CrowdSec configuration, instead of being split between Coraza SecLang
  in the gateways app and CrowdSec.
- **Fewer moving parts in Envoy.** Wasm is Envoy Gateway's standard extension path; the Go dynamic
  module needed an image volume, a module allowlist and a cgo runtime override.

## Consequences

- External ingress depends on CrowdSec: with the bouncer fail-closed, an AppSec or LAPI outage
  blocks external traffic. AppSec runs at least two replicas with a surge-only rollout to keep that
  window closed.
- Each inspected request makes a network hop from Envoy to AppSec, where Coraza inspected in
  process.
- Request bodies over 64 KiB are inspected only up to that limit.
- WAF tuning moves to `kubernetes/apps/crowdsec-system/crowdsec`.

## Alternatives considered

- **Keep both Coraza and AppSec:** defence in depth, but the same CRS twice, double the false
  positives to tune, and the dynamic-module plumbing to maintain.
- **Coraza only:** no network hop and no CrowdSec dependency in the request path, but no IP
  reputation, virtual patching or ban escalation.
