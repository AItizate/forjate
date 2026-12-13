#!/usr/bin/env bash
# Contract check for a rendered overlay that uses this component: fails when a gateway config
# could open a door. CI (validate-kustomize.yml) runs it over every rendered target that carries
# this component's label; run it by hand with
#
#   kustomize build <overlay> > rendered.yaml && contract-check.sh rendered.yaml
#
# For every agentgateway Deployment in the render, it reads the ConfigMap mounted as its config
# and fails when:
# - the admin API listens beyond localhost (config.adminAddr or the ADMIN_ADDR env);
# - a route with a backend has no mcpAuthentication, or it is not `strict`, has an empty
#   `audiences` (agentgateway then skips the audience check), an issuer or JWKS URL that is not
#   https (http is accepted only for an in-cluster `*.svc.cluster.local` IdP), or `clientId`,
#   `provider` or `resourceMetadata.authorizationServers` (the authorization-server proxy mode);
# - the protected resource metadata has no explicit https `resource` or lists `offline_access`;
# - client identity headers (x-forwarded-user/email/groups) are passed to the upstream;
# - there is no HTTP `authorization` require on the client AND a role (it also covers
#   `initialize` and `ping`, which the MCP rules do not filter);
# - the MCP rules have no client `require` of the exact form `jwt.<claim> in ["a", "b"]` or
#   `jwt.<claim> == "a"`, use a plain-string rule (= allow) or a deny rule, have no allow rule
#   (an empty rule set allows everything), or an allow rule lacks a role term AND a
#   `mcp.tool.target == "..."` term, or uses `||` or `!` (either can widen it).
# The claim names are the overlay's: `azp` or `client_id` for the client, any claim for roles.
# Needs python3 with PyYAML.
set -euo pipefail

[ $# -eq 1 ] && [ -f "$1" ] || { echo "usage: $0 <rendered.yaml>" >&2; exit 2; }

python3 - "$1" <<'EOF'
import re
import sys

import yaml

docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
errors = []

STR = r'"[^"\\]+"'
CLIENT = rf'jwt\.[A-Za-z_][A-Za-z0-9_]* (in \[({STR}, )*{STR}\]|== {STR})'
CLIENT_ONLY = re.compile(rf"^{CLIENT}$")
ROLE = re.compile(rf'{STR} in jwt(\.[A-Za-z_][A-Za-z0-9_]*|\[{STR}\])+')
CLIENT_AND_ROLE = re.compile(rf"^{CLIENT} && .*{ROLE.pattern}")
TARGET = re.compile(rf"mcp\.tool\.target == {STR}")
LOCAL_ADMIN = re.compile(r"^(localhost|127\.0\.0\.1|\[::1\]):\d+$")
IN_CLUSTER = re.compile(r"^http://[a-z0-9.-]+\.svc\.cluster\.local(:\d+)?(/|$)")
IDENTITY_HEADERS = {"x-forwarded-user", "x-forwarded-email", "x-forwarded-groups"}


def url_ok(url):
    url = str(url or "")
    return url.startswith("https://") or bool(IN_CLUSTER.match(url))


def check_route(where, route):
    policies = route.get("policies") or {}
    authn = policies.get("mcpAuthentication")
    if not authn:
        errors.append(f"{where}: no mcpAuthentication")
        return
    if authn.get("mode") != "strict":
        errors.append(f"{where}: mcpAuthentication.mode is not strict")
    if not url_ok(authn.get("issuer")):
        errors.append(f"{where}: issuer is not https (or an in-cluster http Service)")
    jwks = authn.get("jwks")
    if isinstance(jwks, dict) and "url" in jwks and not url_ok(jwks["url"]):
        errors.append(f"{where}: jwks.url is not https (or an in-cluster http Service)")
    if not jwks:
        errors.append(f"{where}: no jwks")
    if not [a for a in authn.get("audiences") or [] if str(a).strip()]:
        errors.append(f"{where}: audiences empty (the audience check is off)")
    for key in ("clientId", "provider"):
        if key in authn:
            errors.append(f"{where}: {key} set (authorization-server proxy mode)")
    metadata = authn.get("resourceMetadata") or {}
    if not str(metadata.get("resource", "")).startswith("https://"):
        errors.append(f"{where}: resourceMetadata.resource is not an explicit https URL")
    if "authorizationServers" in metadata:
        errors.append(f"{where}: resourceMetadata.authorizationServers set")
    if "offline_access" in (metadata.get("scopesSupported") or []):
        errors.append(f"{where}: offline_access in scopesSupported")
    removed = {h.lower() for h in (policies.get("requestHeaderModifier") or {}).get("remove") or []}
    if not IDENTITY_HEADERS <= removed:
        errors.append(f"{where}: client identity headers {sorted(IDENTITY_HEADERS - removed)} reach the upstream")

    http_rules = (policies.get("authorization") or {}).get("rules") or []
    if not any(isinstance(r, dict) and CLIENT_AND_ROLE.match(str(r.get("require", ""))) for r in http_rules):
        errors.append(f"{where}: no HTTP authorization `require` on the client and a role")
    for rule in http_rules:
        if not isinstance(rule, dict) or set(rule) != {"require"}:
            errors.append(f"{where}: HTTP authorization rule other than `require`: {rule}")

    rules = (policies.get("mcpAuthorization") or {}).get("rules") or []
    if not any(isinstance(r, dict) and CLIENT_ONLY.match(str(r.get("require", ""))) for r in rules):
        errors.append(f'{where}: no MCP `require: jwt.<claim> in [...]` (or == "...") rule')
    allows = 0
    for rule in rules:
        if not isinstance(rule, dict):
            errors.append(f"{where}: plain-string rule (= allow): {rule}")
            continue
        if "deny" in rule:
            errors.append(f"{where}: deny rule (write allow rules instead): {rule['deny']}")
        if "allow" in rule:
            allows += 1
            allow = str(rule["allow"])
            if not (ROLE.search(allow) and TARGET.search(allow)):
                errors.append(f"{where}: allow rule without a role and a target: {allow}")
            if "||" in allow or re.search(r"!(?!=)", allow):
                errors.append(f"{where}: allow rule with || or ! (could widen it): {allow}")
    if not allows:
        errors.append(f"{where}: no MCP allow rules (an empty rule set allows everything)")


def ait_component(doc):
    return ((doc.get("metadata") or {}).get("labels") or {}).get("app.kubernetes.io/ait-component")


configmaps = {
    ((d["metadata"].get("namespace") or ""), d["metadata"]["name"]): d
    for d in docs
    if d.get("kind") == "ConfigMap"
}
gateways = 0
for deploy in docs:
    if deploy.get("kind") != "Deployment" or ait_component(deploy) != "agentgateway":
        continue
    gateways += 1
    ns = deploy["metadata"].get("namespace") or ""
    name = f"{ns}/{deploy['metadata']['name']}".lstrip("/")
    spec = deploy["spec"]["template"]["spec"]
    for container in spec.get("containers") or []:
        for env in container.get("env") or []:
            if env.get("name") == "ADMIN_ADDR" and not LOCAL_ADMIN.match(str(env.get("value", ""))):
                errors.append(f"{name}: ADMIN_ADDR is not localhost")
    sources = [v["configMap"]["name"] for v in spec.get("volumes") or [] if v.get("name") == "config" and "configMap" in v]
    config_map = configmaps.get((ns, sources[0])) if sources else None
    if not config_map or "config.yaml" not in (config_map.get("data") or {}):
        errors.append(f"{name}: config ConfigMap with config.yaml not found in the render")
        continue
    config = yaml.safe_load(config_map["data"]["config.yaml"]) or {}
    admin = (config.get("config") or {}).get("adminAddr", "localhost:15000")
    if admin != "off" and not LOCAL_ADMIN.match(str(admin)):
        errors.append(f"{name}: config.adminAddr is not localhost")
    for bind in config.get("binds") or []:
        for listener in bind.get("listeners") or []:
            for route in listener.get("routes") or []:
                if route.get("backends"):
                    check_route(f"{name}/{route.get('name', '?')}", route)

for error in errors:
    print(f"FAIL {error}")
if errors:
    sys.exit(1)
print(f"OK agentgateway contract: {gateways} gateway(s)")
EOF
