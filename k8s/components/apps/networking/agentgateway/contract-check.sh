#!/usr/bin/env bash
# Contract check for a rendered overlay that uses this component: fails when a gateway config
# could open a door. CI (validate-kustomize.yml) runs it over every rendered target that carries
# this component's label; run it by hand with
#
#   kustomize build <overlay> > rendered.yaml && contract-check.sh rendered.yaml
#
# It fails closed: anything it does not know how to check is an error, not a pass. agentgateway
# serves traffic from several config sections (gateways, routes, mcp, llm, tcpRoutes, ui, ...);
# this contract accepts only `config` and `binds[].listeners[].routes[]` with MCP backends, and
# checks every route there. Extend the contract before using another section.
#
# A gateway is a Deployment that carries the component's label or runs an agentgateway image. For
# each one it reads the ConfigMap mounted as its config. It fails when there is none, when any other
# kind of object runs the image, and when:
# - a top-level key other than `config` and `binds` is set; a bind has keys other than `port`
#   and `listeners`; a listener is not HTTP/HTTPS, has `tcpRoutes` or listener-level `policies`;
#   a gateway with a listener has no route;
# - the process could load anything but the checked file: the args are not exactly
#   `[-f, /config/config.yaml]`, the `config` volume is more than a ConfigMap's name (no `items`),
#   it is not mounted whole at /config, another volume is mounted there or below, there is an init
#   container (a sidecar could run a second gateway), a container field outside the allowlist
#   (`command`, `envFrom`, `lifecycle`), or XDS_ADDRESS, LOCAL_XDS_PATH or CA_ADDRESS;
# - config.yaml has a `$` anywhere: agentgateway replaces $VAR with the container's environment before
#   it parses the file, so an env value could add a route or widen a rule after this check. Comments
#   count too, because a value with a newline ends the comment;
# - a key of the `config` section is outside the allowlist (xdsAddress, localXdsPath and storage
#   load config from elsewhere, customFunctions changes what a rule means);
# - the admin API listens beyond localhost (config.adminAddr or ADMIN_ADDR), or `config.session`
#   is set (a session key in a ConfigMap, or `disabled`), or SESSION_KEY does not come from a
#   Secret that must exist (MCP session IDs are unencrypted without it);
# - a route has a policy outside the allowlist below, a backend that is not `mcp`, an `stdio`
#   target, a backend policy other than `backendTLS`, or a target policy other than
#   `backendAuth`/`backendTLS`, or a `backendTLS` that turns verification off (`insecure`,
#   `insecureHost`);
# - an upstream key is anything but `backendAuth.key.value.file` on one target, from a file of a
#   Secret volume of the gateway: an inline key is a key in git, a CEL `expression` or
#   `passthrough` can forward the client's token, and a key on the route or backend goes to every
#   target. A key inside a target URL or a header modifier's `add`/`set` counts as inline;
# - an `openapi` target, or a target with a key, has a host that is not https or an in-cluster
#   http Service, or an OpenAPI schema does not come from a file;
# - a route has no mcpAuthentication, or it is not `strict`, has an empty `audiences`
#   (agentgateway then skips the audience check), an issuer or JWKS URL that is not https (http
#   is accepted only for an in-cluster `*.svc.cluster.local` IdP), `clientId`, `provider` or
#   `resourceMetadata.authorizationServers` (the authorization-server proxy mode), a token read
#   from anywhere but the Authorization header, or `jwtValidationOptions` that drop `exp`;
# - the protected resource metadata has no explicit https `resource` or lists `offline_access`;
# - client identity headers (x-forwarded-user/email/groups) are passed to the upstream;
# - there is no `csrf` policy, or it is null, which is none (the MCP spec's Origin check);
# - the HTTP `authorization` rules are not exactly `require: jwt.<claim> in [...] && <role>` or
#   `... && (<role> || <role>)` (they also cover `initialize` and `ping`, which the MCP rules do
#   not filter);
# - the MCP rules are not one or more client `require` of the exact form `jwt.<claim> in ["a", "b"]`
#   or `jwt.<claim> == "a"`, plus one or more `allow` of the exact form `<role> &&
#   mcp.tool.target == "..."`, optionally ` && mcp.tool.name in ["a", "b"]` (or `== "a"`). Nothing
#   else: a plain string is an allow, and an empty rule set allows everything.
# Rules are matched whole, never searched for a safe-looking part: CEL has too many ways around it.
# The claim names are the overlay's: `azp` or `client_id` for the client, any claim for roles.
# Needs python3 with PyYAML.
set -euo pipefail

[ $# -eq 1 ] && [ -f "$1" ] || { echo "usage: $0 <rendered.yaml>" >&2; exit 2; }

python3 - "$1" <<'EOF'
import posixpath
import re
import sys

import yaml

docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
errors = []

STR = r'"[^"\\]+"'
CLIENT = rf'jwt\.[A-Za-z_][A-Za-z0-9_]* (in \[({STR}, )*{STR}\]|== {STR})'
CLIENT_ONLY = re.compile(CLIENT)
ROLE_TERM = rf'{STR} in jwt(\.[A-Za-z_][A-Za-z0-9_]*|\[{STR}\])+'
CLIENT_AND_ROLE = re.compile(rf"{CLIENT} && ({ROLE_TERM}|\({ROLE_TERM}( \|\| {ROLE_TERM})*\))")
ALLOW = re.compile(
    rf"{ROLE_TERM} && mcp\.tool\.target == {STR}"
    rf"( && mcp\.tool\.name (in \[({STR}, )*{STR}\]|== {STR}))?"
)
LOCAL_ADMIN = re.compile(r"^(localhost|127\.0\.0\.1|\[::1\]):\d+$")
IN_CLUSTER = re.compile(r"^http://[a-z0-9.-]+\.svc\.cluster\.local(:\d+)?(/|$)")
IDENTITY_HEADERS = {"x-forwarded-user", "x-forwarded-email", "x-forwarded-groups"}

TOP_KEYS = {"config", "binds"}
CONFIG_KEYS = {
    "adminAddr", "statsAddr", "readinessAddr", "enableIpv6", "dns", "logging", "tracing", "metrics",
    "mcp", "workerThreads", "connectionTerminationDeadline", "connectionMinTerminationDeadline",
    "session",  # rejected below, with its own message
}
BIND_KEYS = {"port", "listeners"}
LISTENER_KEYS = {"name", "namespace", "hostname", "protocol", "tls", "routes"}
ROUTE_KEYS = {"name", "ruleName", "namespace", "hostnames", "matches", "policies", "backends"}
ROUTE_POLICIES = {
    "mcpAuthentication", "mcpAuthorization", "authorization", "csrf", "cors",
    "requestHeaderModifier", "responseHeaderModifier", "timeout", "localRateLimit",
    "backendTLS",
}
BACKEND_KEYS = {"mcp", "policies"}
MCP_BACKEND_KEYS = {"targets", "prefixMode", "statefulMode", "failureMode", "sseKeepAlive"}
TARGET_KEYS = {"name", "mcp", "sse", "openapi", "policies"}
BACKEND_POLICIES = {"backendTLS"}
TARGET_POLICIES = {"backendAuth", "backendTLS"}
BACKEND_TLS_KEYS = {"cert", "key", "root", "hostname", "alpn", "subjectAltNames"}
OPENAPI_KEYS = {"host", "schema"}
CONTAINER_KEYS = {
    "name", "image", "imagePullPolicy", "args", "env", "ports", "resources", "volumeMounts",
    "startupProbe", "readinessProbe", "livenessProbe", "securityContext",
    "terminationMessagePath", "terminationMessagePolicy",
}
CONFIG_ARGS = ["-f", "/config/config.yaml"]
OTHER_WORKLOADS = {"Pod", "ReplicaSet", "StatefulSet", "DaemonSet", "Job", "CronJob"}
OTHER_CONFIG_ENV = {"XDS_ADDRESS", "LOCAL_XDS_PATH", "CA_ADDRESS"}


def url_ok(url):
    url = str(url or "")
    return url.startswith("https://") or bool(IN_CLUSTER.match(url))


def unknown(where, what, value, allowed):
    extra = sorted(set(value or {}) - allowed) if isinstance(value, dict) else []
    if not isinstance(value, dict) and value is not None:
        errors.append(f"{where}: {what} is not a mapping")
    for key in extra:
        errors.append(f"{where}: {what} `{key}` is not checked by this contract")


def check_upstream_key(where, auth, secret_dirs):
    """Only `key.value.file`, read from a Secret volume, sent in a header."""
    only_file = f"{where}: backendAuth is not exactly `key.value.file` (no inline key, expression or passthrough)"
    key = auth.get("key") if isinstance(auth, dict) and set(auth) == {"key"} else None
    if not isinstance(key, dict) or not set(key) <= {"value", "location"}:
        errors.append(only_file)
        return
    value = key.get("value")
    if not isinstance(value, dict) or set(value) != {"file"}:
        errors.append(only_file)
        return
    path = str(value["file"])
    if ".." in path.split("/") or not any(path.startswith(f"{d}/") for d in secret_dirs):
        errors.append(f"{where}: key file {path} is not in a mounted Secret volume")
    location = key.get("location")
    if "location" in key and (not isinstance(location, dict) or set(location) != {"header"}):
        errors.append(f"{where}: the upstream key is sent somewhere other than a header")


def check_backend_tls(where, policies):
    if isinstance(policies, dict):
        unknown(where, "backendTLS field", policies.get("backendTLS"), BACKEND_TLS_KEYS)


def check_target(where, target, secret_dirs):
    unknown(where, "target field", target, TARGET_KEYS)
    policies = target.get("policies")
    unknown(where, "policy", policies, TARGET_POLICIES)
    check_backend_tls(where, policies)
    keyed = isinstance(policies, dict) and "backendAuth" in policies
    if keyed:
        check_upstream_key(where, policies["backendAuth"], secret_dirs)
    for kind in ("mcp", "sse", "openapi"):
        if kind not in target:
            continue
        spec = target[kind] if isinstance(target[kind], dict) else {}
        # Host and path take no credentials: a userinfo or a query is a key in git.
        if any(c in str(spec.get(k, "")) for k in ("host", "path") for c in "@?"):
            errors.append(f"{where}: {kind} URL has userinfo or a query (an inline key)")
        if (keyed or kind == "openapi") and not url_ok(spec.get("host")):
            errors.append(f"{where}: {kind} host is not an https or in-cluster http URL")
        if kind == "openapi":
            unknown(where, "openapi field", spec, OPENAPI_KEYS)
            schema = spec.get("schema")
            if not isinstance(schema, dict) or set(schema) != {"file"}:
                errors.append(f"{where}: the OpenAPI schema does not come from a file")


def check_authn(where, authn):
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
    location = authn.get("authorizationLocation")
    if location is not None:
        header = (location or {}).get("header") if isinstance(location, dict) else None
        if set(location or {}) != {"header"} or str((header or {}).get("name", "")).lower() != "authorization":
            errors.append(f"{where}: authorizationLocation reads the token from somewhere other than the Authorization header")
    if "jwtValidationOptions" in authn:
        required = (authn.get("jwtValidationOptions") or {}).get("requiredClaims")
        if not isinstance(required, list) or "exp" not in required:
            errors.append(f"{where}: jwtValidationOptions.requiredClaims drops exp")
    metadata = authn.get("resourceMetadata") or {}
    if not str(metadata.get("resource", "")).startswith("https://"):
        errors.append(f"{where}: resourceMetadata.resource is not an explicit https URL")
    if "authorizationServers" in metadata:
        errors.append(f"{where}: resourceMetadata.authorizationServers set")
    if "offline_access" in (metadata.get("scopesSupported") or []):
        errors.append(f"{where}: offline_access in scopesSupported")


def check_route(where, route, secret_dirs):
    if not isinstance(route, dict):
        errors.append(f"{where}: route is not a mapping")
        return
    unknown(where, "route field", route, ROUTE_KEYS)
    policies = route.get("policies") or {}
    unknown(where, "policy", policies, ROUTE_POLICIES)
    if not isinstance(policies, dict):
        return
    check_backend_tls(where, policies)
    for modifier in ("requestHeaderModifier", "responseHeaderModifier"):
        unknown(where, f"{modifier} field", policies.get(modifier), {"remove"})

    backends = route.get("backends") or []
    for i, backend in enumerate(backends):
        at = f"{where}/backends[{i}]"
        if not isinstance(backend, dict) or "mcp" not in backend:
            errors.append(f"{at}: not an mcp backend")
            continue
        unknown(at, "backend field", backend, BACKEND_KEYS)
        unknown(at, "policy", backend.get("policies"), BACKEND_POLICIES)
        check_backend_tls(at, backend.get("policies"))
        mcp = backend.get("mcp") or {}
        unknown(at, "mcp field", mcp, MCP_BACKEND_KEYS)
        for j, target in enumerate((mcp.get("targets") if isinstance(mcp, dict) else None) or []):
            tat = f"{at}/targets[{j}]"
            if not isinstance(target, dict):
                errors.append(f"{tat}: target is not a mapping")
                continue
            check_target(tat, target, secret_dirs)

    authn = policies.get("mcpAuthentication")
    if not isinstance(authn, dict) or not authn:
        errors.append(f"{where}: no mcpAuthentication")
        return
    check_authn(where, authn)
    if not isinstance(policies.get("csrf"), dict):
        errors.append(f"{where}: no csrf policy (the MCP spec's Origin check)")
    removed = {str(h).lower() for h in (policies.get("requestHeaderModifier") or {}).get("remove") or []}
    if not IDENTITY_HEADERS <= removed:
        errors.append(f"{where}: client identity headers {sorted(IDENTITY_HEADERS - removed)} reach the upstream")

    http_rules = (policies.get("authorization") or {}).get("rules") or []
    if not any(isinstance(r, dict) and CLIENT_AND_ROLE.fullmatch(str(r.get("require", ""))) for r in http_rules):
        errors.append(f"{where}: no HTTP authorization `require` on exactly the client and a role")
    for rule in http_rules:
        if not isinstance(rule, dict) or set(rule) != {"require"} or not CLIENT_AND_ROLE.fullmatch(str(rule["require"])):
            errors.append(f"{where}: HTTP authorization rule other than `require: <client> && <role>`: {rule}")

    rules = (policies.get("mcpAuthorization") or {}).get("rules") or []
    if not any(isinstance(r, dict) and CLIENT_ONLY.fullmatch(str(r.get("require", ""))) for r in rules):
        errors.append(f'{where}: no MCP `require: jwt.<claim> in [...]` (or == "...") rule')
    allows = 0
    for rule in rules:
        if not isinstance(rule, dict):
            errors.append(f"{where}: plain-string rule (= allow): {rule}")
            continue
        if set(rule) == {"allow"}:
            allows += 1
            if not ALLOW.fullmatch(str(rule["allow"])):
                errors.append(f"{where}: allow rule is not exactly `<role> && <target>[ && <tools>]`: {rule['allow']}")
        elif set(rule) != {"require"} or not CLIENT_ONLY.fullmatch(str(rule["require"])):
            errors.append(f"{where}: MCP rule other than a client `require` or an `allow`: {rule}")
    if not allows:
        errors.append(f"{where}: no MCP allow rules (an empty rule set allows everything)")


def config_source(name, spec):
    """The ConfigMap the process loads. It must load that one's config.yaml and nothing else."""
    if spec.get("initContainers"):
        errors.append(f"{name}: initContainers (a sidecar could run a gateway this contract does not check)")
    for container in spec.get("containers") or []:
        where = f"{name}/{container.get('name')}"
        unknown(where, "container field", container, CONTAINER_KEYS)
        if container.get("args") != CONFIG_ARGS:
            errors.append(f"{where}: args are not exactly {CONFIG_ARGS}")
        at_config = []
        for mount in container.get("volumeMounts") or []:
            path = posixpath.normpath("/" + str(mount.get("mountPath", "")).lstrip("/"))
            if mount.get("name") == "config" or path == "/config" or path.startswith("/config/"):
                at_config.append({k: v for k, v in mount.items() if k != "readOnly"})
        if at_config != [{"name": "config", "mountPath": "/config"}]:
            errors.append(f"{where}: volume `config`, whole, is not the only thing mounted at /config")
        for env in container.get("env") or []:
            if env.get("name") in OTHER_CONFIG_ENV:
                errors.append(f"{where}: {env['name']} loads config from outside the checked file")


    volumes = [v for v in spec.get("volumes") or [] if v.get("name") == "config"]
    source = volumes[0].get("configMap") if len(volumes) == 1 and set(volumes[0]) == {"name", "configMap"} else None
    if not isinstance(source, dict) or not source.get("name") or not set(source) <= {"name", "defaultMode"}:
        errors.append(f"{name}: volume `config` is not exactly one ConfigMap by name (no items)")
        return None
    return source["name"]


def check_session_key(name, containers):
    for container in containers:
        env = {e.get("name"): e for e in container.get("env") or [] if isinstance(e, dict)}
        ref = ((env.get("SESSION_KEY") or {}).get("valueFrom") or {}).get("secretKeyRef")
        if not ref or ref.get("optional") is True:
            errors.append(f"{name}/{container.get('name')}: SESSION_KEY does not come from a required Secret")


def check_config(name, config, secret_dirs):
    if not isinstance(config, dict):
        errors.append(f"{name}: config.yaml is not a mapping")
        return
    unknown(name, "top-level key", config, TOP_KEYS)
    settings = config.get("config") or {}
    unknown(name, "config key", settings, CONFIG_KEYS)
    admin = settings.get("adminAddr", "localhost:15000")
    if admin != "off" and not LOCAL_ADMIN.match(str(admin)):
        errors.append(f"{name}: config.adminAddr is not localhost")
    if "session" in settings:
        errors.append(f"{name}: config.session set (a key in a ConfigMap, or disabled); use SESSION_KEY from a Secret")
    listeners = routes = 0
    for b, bind in enumerate(config.get("binds") or []):
        where = f"{name}/binds[{b}]"
        if not isinstance(bind, dict):
            errors.append(f"{where}: bind is not a mapping")
            continue
        unknown(where, "bind field", bind, BIND_KEYS)
        for l, listener in enumerate(bind.get("listeners") or []):
            lat = f"{where}/listeners[{l}]"
            if not isinstance(listener, dict):
                errors.append(f"{lat}: listener is not a mapping")
                continue
            listeners += 1
            unknown(lat, "listener field", listener, LISTENER_KEYS)
            if listener.get("protocol", "HTTP") not in ("HTTP", "HTTPS"):
                errors.append(f"{lat}: protocol {listener.get('protocol')} is not HTTP/HTTPS")
            for route in listener.get("routes") or []:
                routes += 1
                check_route(f"{name}/{route.get('name', '?') if isinstance(route, dict) else '?'}", route, secret_dirs)
    if listeners and not routes:
        errors.append(f"{name}: listeners but no route to check")


def secret_mounts(spec, containers):
    """Mount paths of the gateway's Secret volumes: the only place an upstream key may come from."""
    volumes = {v.get("name") for v in spec.get("volumes") or [] if "secret" in v and not (v["secret"] or {}).get("optional")}
    return [
        str(m.get("mountPath")).rstrip("/")
        for container in containers
        for m in container.get("volumeMounts") or []
        if m.get("name") in volumes and not m.get("subPath")
    ]


def labelled(doc):
    labels = (doc.get("metadata") or {}).get("labels") or {}
    return labels.get("app.kubernetes.io/ait-component") == "agentgateway"


def runs_gateway(node):
    """Whether any `image` in the object, at any depth, is an agentgateway one."""
    if isinstance(node, list):
        return any(runs_gateway(item) for item in node)
    if not isinstance(node, dict):
        return False
    image = node.get("image")
    if isinstance(image, str) and "agentgateway" in image.split("@")[0].split("/")[-1]:
        return True
    return any(runs_gateway(value) for value in node.values())


configmaps = {
    ((d["metadata"].get("namespace") or ""), d["metadata"]["name"]): d
    for d in docs
    if d.get("kind") == "ConfigMap"
}
gateways = 0
for deploy in docs:
    kind = deploy.get("kind")
    if kind != "Deployment":
        if runs_gateway(deploy) or (labelled(deploy) and kind in OTHER_WORKLOADS):
            errors.append(f"{kind}/{(deploy.get('metadata') or {}).get('name')}: runs agentgateway outside a Deployment, not checked")
        continue
    if not (labelled(deploy) or runs_gateway(deploy)):
        continue
    gateways += 1
    ns = deploy["metadata"].get("namespace") or ""
    name = f"{ns}/{deploy['metadata']['name']}".lstrip("/")
    spec = deploy["spec"]["template"]["spec"]
    containers = spec.get("containers") or []
    for container in containers:
        for env in container.get("env") or []:
            if env.get("name") == "ADMIN_ADDR" and not LOCAL_ADMIN.match(str(env.get("value", ""))):
                errors.append(f"{name}: ADMIN_ADDR is not localhost")
    source = config_source(name, spec)
    check_session_key(name, containers)
    if source is None:
        continue
    config_map = configmaps.get((ns, source))
    if not config_map or "config.yaml" not in (config_map.get("data") or {}):
        errors.append(f"{name}: config ConfigMap with config.yaml not found in the render")
        continue
    text = config_map["data"]["config.yaml"]
    if "$" in text:
        errors.append(f"{name}: config.yaml has a `$` (agentgateway expands environment variables, in comments too)")
    check_config(name, yaml.safe_load(text) or {}, secret_mounts(spec, containers))

if not gateways:
    errors.append("no agentgateway Deployment in the render: nothing was checked")
for error in errors:
    print(f"FAIL {error}")
if errors:
    sys.exit(1)
print(f"OK agentgateway contract: {gateways} gateway(s)")
EOF
