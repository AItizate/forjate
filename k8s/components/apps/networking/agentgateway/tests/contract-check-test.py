#!/usr/bin/env python3
"""Proves contract-check.sh fails closed: valid.yaml passes, and every mutation below, each a way
agentgateway v1.9.0 accepts a config that would open a door, is rejected with the expected reason.
CI (validate-kustomize.yml) runs it; by hand: python3 tests/contract-check-test.py. Needs PyYAML."""
import copy
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
CHECK = HERE.parent / "contract-check.sh"
BASE = [d for d in yaml.safe_load_all((HERE / "valid.yaml").read_text()) if d]

TARGET = {"name": "everything", "mcp": {"host": "http://everything.mcp-upstream.svc.cluster.local:3001/mcp"}}


def route(c):
    return c["binds"][0]["listeners"][0]["routes"][0]


def policies(c):
    return route(c)["policies"]


def targets(c):
    return route(c)["backends"][0]["mcp"]["targets"]


def volumes(d):
    return d["spec"]["template"]["spec"]["volumes"]


RAW = "raw text to append"
KEY_FILE = "/secrets/upstream/key"
FILE_KEY = {"key": {"value": {"file": KEY_FILE}}}


def key_(auth):
    """A mutation that replaces the backendAuth of the target that has a key."""
    return lambda c: targets(c)[1]["policies"].update(backendAuth=auth)


def container(d):
    return d["spec"]["template"]["spec"]["containers"][0]


def env(d):
    return container(d)["env"]


def add_mount(mount, volume):
    """A mutation that mounts one more volume in the gateway container."""
    return lambda d: (container(d)["volumeMounts"].append(mount), volumes(d).append(volume))


def allow(rule):
    """A mutation that replaces the allow rule."""
    return lambda c: policies(c)["mcpAuthorization"]["rules"].__setitem__(1, {"allow": rule})


def to_kind(kind):
    """A mutation that turns the Deployment into another object, without the component's label."""
    def mutate(d):
        d["kind"] = kind
        d["metadata"].pop("labels")
    return mutate


def append_text(text):
    """A mutation of the raw config.yaml, for what the YAML parser does not see."""
    return lambda c: c.update({RAW: text})


def set_(path, value):
    """A mutation that sets a nested key on the route's policies."""
    def mutate(c):
        node = policies(c)
        for key in path[:-1]:
            node = node.setdefault(key, {})
        node[path[-1]] = value
    return mutate


# (name, mutation of the gateway config or None, mutation of the Deployment or None, expected text)
CASES = [
    # Fail closed: an unauthenticated config in every shape agentgateway serves.
    ("route without any auth policy", lambda c: route(c).pop("policies"), None, "no mcpAuthentication"),
    ("route without mcpAuthentication", lambda c: policies(c).pop("mcpAuthentication"), None, "no mcpAuthentication"),
    ("top-level gateways + mcp, no binds", lambda c: (c.pop("binds"), c.update(gateways={"default": {"port": 3000}}, mcp={"targets": [TARGET]})), None, "top-level key `gateways`"),
    ("top-level gateways + routes with empty policies", lambda c: (c.pop("binds"), c.update(gateways={"default": {"port": 3000}}, routes=[{"name": "r", "policies": {}, "backends": [{"mcp": {"targets": [TARGET]}}]}])), None, "top-level key `routes`"),
    ("top-level ui", lambda c: c.update(ui={"gateways": ["default"]}), None, "top-level key `ui`"),
    ("top-level llm", lambda c: c.update(llm={"models": []}), None, "top-level key `llm`"),
    ("listener tcpRoutes to the upstream", lambda c: c["binds"][0]["listeners"][0].update(tcpRoutes=[{"backends": [{"host": "everything.mcp-upstream.svc.cluster.local:3001"}]}]), None, "listener field `tcpRoutes`"),
    ("TCP listener", lambda c: c["binds"][0]["listeners"][0].update(protocol="TCP"), None, "is not HTTP/HTTPS"),
    ("listener-level policies", lambda c: c["binds"][0]["listeners"][0].update(policies={"cors": {}}), None, "listener field `policies`"),
    ("bind protocol", lambda c: c["binds"][0].update(protocol="TCP"), None, "bind field `protocol`"),
    ("listener with no route", lambda c: c["binds"][0]["listeners"][0].update(routes=[]), None, "listeners but no route"),
    ("non-mcp backend", lambda c: route(c)["backends"].append({"host": "everything.mcp-upstream.svc.cluster.local:3001"}), None, "not an mcp backend"),
    ("stdio target", lambda c: route(c)["backends"][0]["mcp"]["targets"][0].update(stdio={"cmd": "sh"}), None, "target field `stdio`"),
    # No token passthrough.
    ("route backendAuth passthrough", set_(["backendAuth"], {"passthrough": {}}), None, "policy `backendAuth`"),
    ("target backendAuth passthrough", key_({"passthrough": {}}), None, "not exactly `key.value.file`"),
    ("jwtAuth with preserveToken", set_(["jwtAuth"], {"preserveToken": True}), None, "policy `jwtAuth`"),
    ("transformations", set_(["transformations"], {"request": {}}), None, "policy `transformations`"),
    ("backend-level mcpAuthorization", lambda c: route(c)["backends"][0].update(policies={"mcpAuthorization": {"rules": ["true"]}}), None, "policy `mcpAuthorization`"),
    # Upstream keys: a file from a Secret volume, on one target, to a host that keeps it private.
    ("inline upstream key", key_({"key": "test-only"}), None, "not exactly `key.value.file`"),
    ("inline upstream key value", key_({"key": {"value": "test-only"}}), None, "not exactly `key.value.file`"),
    ("upstream key from a CEL expression", key_({"key": {"expression": 'request.headers["authorization"]'}}), None, "not exactly `key.value.file`"),
    ("file key plus an expression", key_({"key": {"value": {"file": KEY_FILE}, "expression": "jwt.sub"}}), None, "not exactly `key.value.file`"),
    ("extra credentials list", key_({"key": {"value": {"file": KEY_FILE}}, "credentials": [{"location": {"header": {"name": "x-user"}}, "expression": "jwt.sub"}]}), None, "not exactly `key.value.file`"),
    ("another backendAuth kind", key_({"oauthTokenExchange": {}}), None, "not exactly `key.value.file`"),
    ("key sent in the query", key_({"key": {"value": {"file": KEY_FILE}, "location": {"queryParameter": {"name": "key"}}}}), None, "other than a header"),
    ("key file from the ConfigMap", key_({"key": {"value": {"file": "/config/key"}}}), None, "not in a mounted Secret volume"),
    ("key file outside the Secret mount", key_({"key": {"value": {"file": "/secrets/upstream/../../config/key"}}}), None, "not in a mounted Secret volume"),
    ("key Secret volume optional", None, lambda d: volumes(d)[1]["secret"].update(optional=True), "not in a mounted Secret volume"),
    ("key file on a ConfigMap volume", None, lambda d: volumes(d)[1].update(secret=None, configMap={"name": "x"}) or volumes(d)[1].pop("secret"), "not in a mounted Secret volume"),
    ("route-level key", set_(["backendAuth"], FILE_KEY), None, "policy `backendAuth`"),
    ("backend-level key", lambda c: route(c)["backends"][0].update(policies={"backendAuth": FILE_KEY}), None, "policy `backendAuth`"),
    ("keyed target over plain http outside the cluster", lambda c: targets(c)[1]["mcp"].update(host="http://mcp.example.com/mcp"), None, "mcp host is not an https"),
    ("key in the target URL's query", lambda c: targets(c)[0]["mcp"].update(host="https://mcp.example.com/mcp?api_key=test-only"), None, "an inline key"),
    ("key in the target URL's userinfo", lambda c: targets(c)[0]["mcp"].update(host="https://user:test-only@mcp.example.com/mcp"), None, "an inline key"),
    ("key set with a header modifier", set_(["requestHeaderModifier", "set"], {"authorization": "Bearer test-only"}), None, "requestHeaderModifier field `set`"),
    # OpenAPI targets.
    ("openapi over plain http outside the cluster", lambda c: targets(c)[2]["openapi"].update(host="http://api.example.com"), None, "openapi host is not an https"),
    ("openapi by host, port and path", lambda c: targets(c)[2].update(openapi={"host": "api.example.com", "port": 80, "path": "/", "schema": {"file": "/schemas/api.json"}}), None, "openapi host is not an https"),
    ("openapi schema from a URL", lambda c: targets(c)[2]["openapi"].update(schema={"url": "https://api.example.com/openapi.json"}), None, "schema does not come from a file"),
    ("openapi schema inline", lambda c: targets(c)[2]["openapi"].update(schema={"openapi": "3.1.0", "paths": {}}), None, "schema does not come from a file"),
    # Authentication shape.
    ("permissive mode", set_(["mcpAuthentication", "mode"], "permissive"), None, "not strict"),
    ("empty audiences", set_(["mcpAuthentication", "audiences"], []), None, "audiences empty"),
    ("http issuer outside the cluster", set_(["mcpAuthentication", "issuer"], "http://idp.example.com"), None, "issuer is not https"),
    ("clientId (proxy mode)", set_(["mcpAuthentication", "clientId"], "x"), None, "clientId set"),
    ("token from a query parameter", set_(["mcpAuthentication", "authorizationLocation"], {"queryParameter": {"name": "token"}}), None, "authorizationLocation"),
    ("validation options drop exp", set_(["mcpAuthentication", "jwtValidationOptions"], {"requiredClaims": []}), None, "drops exp"),
    ("offline_access in PRM", set_(["mcpAuthentication", "resourceMetadata", "scopesSupported"], ["openid", "offline_access"]), None, "offline_access"),
    ("no csrf", lambda c: policies(c).pop("csrf"), None, "no csrf"),
    ("identity headers passed on", set_(["requestHeaderModifier", "remove"], ["cookie"]), None, "reach the upstream"),
    # Authorization shape.
    ("no HTTP authorization", lambda c: policies(c).pop("authorization"), None, "no HTTP authorization"),
    ("HTTP require widened with || true", set_(["authorization", "rules"], [{"require": 'jwt.azp in ["mcp-client"] && ("mcp-reader" in jwt.roles) || true'}]), None, "no HTTP authorization"),
    ("plain-string client rule (= allow)", lambda c: policies(c)["mcpAuthorization"]["rules"].__setitem__(0, 'jwt.azp in ["mcp-client"]'), None, "plain-string rule"),
    ("allow rule without a target", lambda c: policies(c)["mcpAuthorization"]["rules"].__setitem__(1, {"allow": '"mcp-reader" in jwt.roles && mcp.tool.name == "echo"'}), None, "allow rule is not exactly"),
    ("allow rule widened with ||", lambda c: policies(c)["mcpAuthorization"]["rules"].__setitem__(1, {"allow": '"mcp-reader" in jwt.roles && mcp.tool.target == "everything" || true'}), None, "allow rule is not exactly"),
    ("no allow rules", set_(["mcpAuthorization", "rules"], [{"require": 'jwt.azp in ["mcp-client"]'}]), None, "no MCP allow rules"),
    ("deny rule", lambda c: policies(c)["mcpAuthorization"]["rules"].append({"deny": "false"}), None, "MCP rule other than"),
    ("allow rule widened with a ternary", allow('true ? true : "mcp-reader" in jwt.roles && mcp.tool.target == "everything"'), None, "allow rule is not exactly"),
    ("allow rule with a negated target", allow('"mcp-reader" in jwt.roles && mcp.tool.target == "nothing" == false'), None, "allow rule is not exactly"),
    ("allow rule with the role inside a string", allow('mcp.tool.target == "everything" && \'"mcp-reader" in jwt.roles\' != ""'), None, "allow rule is not exactly"),
    ("allow rule with a term of its own", allow('"mcp-reader" in jwt.roles && mcp.tool.target == "everything" && true'), None, "allow rule is not exactly"),
    ("allow rule with a comment", allow('"mcp-reader" in jwt.roles && mcp.tool.target == "everything" // x'), None, "allow rule is not exactly"),
    ("allow and require in one rule", lambda c: policies(c)["mcpAuthorization"]["rules"][1].update(require="true"), None, "MCP rule other than"),
    # A null policy is no policy.
    ("null csrf", set_(["csrf"], None), None, "no csrf"),
    ("null mcpAuthentication", set_(["mcpAuthentication"], None), None, "no mcpAuthentication"),
    ("null authorization", set_(["authorization"], None), None, "no HTTP authorization"),
    ("null mcpAuthorization", set_(["mcpAuthorization"], None), None, "no MCP allow rules"),
    ("null requestHeaderModifier", set_(["requestHeaderModifier"], None), None, "reach the upstream"),
    ("null audiences", set_(["mcpAuthentication", "audiences"], None), None, "audiences empty"),
    ("null jwtValidationOptions", set_(["mcpAuthentication", "jwtValidationOptions"], None), None, "drops exp"),
    ("null upstream key", key_(None), None, "not exactly `key.value.file`"),
    # The upstream's certificate is verified.
    ("target backendTLS insecure", lambda c: targets(c)[1]["policies"].update(backendTLS={"insecure": True}), None, "backendTLS field `insecure`"),
    ("backend backendTLS insecureHost", lambda c: route(c)["backends"][0].update(policies={"backendTLS": {"insecureHost": True}}), None, "backendTLS field `insecureHost`"),
    ("route backendTLS insecure", set_(["backendTLS"], {"insecure": True}), None, "backendTLS field `insecure`"),
    # Process settings.
    ("admin on every address", lambda c: c["config"].update(adminAddr="0.0.0.0:15000"), None, "adminAddr is not localhost"),
    ("session key in the ConfigMap", lambda c: c["config"].update(session={"key": "0" * 64}), None, "config.session set"),
    ("session key disabled", lambda c: c["config"].update(session={"key": "disabled"}), None, "config.session set"),
    ("SESSION_KEY optional", None, lambda d: env(d)[0]["valueFrom"]["secretKeyRef"].update(optional=True), "required Secret"),
    ("no SESSION_KEY", None, lambda d: env(d).clear(), "required Secret"),
    ("ADMIN_ADDR on every address", None, lambda d: env(d).append({"name": "ADMIN_ADDR", "value": "0.0.0.0:15000"}), "ADMIN_ADDR"),
    # The process loads the checked file and nothing else.
    ("inline config with -c", None, lambda d: container(d).update(args=["-c", "binds: []"]), "args are not exactly"),
    ("-f to another file", None, lambda d: container(d).update(args=["-f", "/other/config.yaml"]), "args are not exactly"),
    ("command override", None, lambda d: container(d).update(command=["/app/agentgateway"]), "container field `command`"),
    ("config volume mounted elsewhere", None, lambda d: container(d)["volumeMounts"][0].update(mountPath="/elsewhere"), "mounted at /config"),
    ("config key renamed with items", None, lambda d: volumes(d)[0]["configMap"].update(items=[{"key": "evil.yaml", "path": "config.yaml"}]), "no items"),
    ("config volume projected", None, lambda d: volumes(d)[0].update(projected={"sources": []}) or volumes(d)[0].pop("configMap"), "no items"),
    ("config mounted with subPath", None, lambda d: container(d)["volumeMounts"][0].update(subPath="other"), "mounted at /config"),
    ("another volume over the config file", None, add_mount({"name": "evil", "mountPath": "/config/config.yaml", "subPath": "config.yaml"}, {"name": "evil", "configMap": {"name": "evil"}}), "mounted at /config"),
    ("the same, spelled another way", None, add_mount({"name": "evil", "mountPath": "//config/./config.yaml", "subPath": "config.yaml"}, {"name": "evil", "configMap": {"name": "evil"}}), "mounted at /config"),
    ("sidecar gateway in initContainers", None, lambda d: d["spec"]["template"]["spec"].update(initContainers=[{"name": "second", "image": container(d)["image"], "restartPolicy": "Always", "args": ["-f", "/evil/config.yaml"]}]), "initContainers"),
    ("second gateway container", None, lambda d: d["spec"]["template"]["spec"]["containers"].append({"name": "second", "image": container(d)["image"], "args": ["-f", "/evil/config.yaml"]}), "args are not exactly"),
    ("postStart hook", None, lambda d: container(d).update(lifecycle={"postStart": {"exec": {"command": ["/app/agentgateway"]}}}), "container field `lifecycle`"),
    ("config.xdsAddress", lambda c: c["config"].update(xdsAddress="http://xds.example.com"), None, "config key `xdsAddress`"),
    ("config.customFunctions", lambda c: c["config"].update(customFunctions="f() { true }"), None, "config key `customFunctions`"),
    # Environment variables are expanded before the file is parsed.
    ("variable in a route name", lambda c: route(c).update(name="mcp$R"), None, "has a `$`"),
    ("variable as the client of both rules", lambda c: (policies(c)["authorization"]["rules"][0].update(require='jwt.azp in ["$C"] && "mcp-reader" in jwt.roles'), policies(c)["mcpAuthorization"]["rules"][0].update(require='jwt.azp in ["$C"]')), None, "has a `$`"),
    ("variable as an allow rule's target", allow('"mcp-reader" in jwt.roles && mcp.tool.target == "${T}"'), None, "has a `$`"),
    ("variable in a comment", append_text("# note $R\n"), None, "has a `$`"),
    # No gateway goes unchecked.
    ("no label, and no authentication", lambda c: route(c).pop("policies"), lambda d: d["metadata"].pop("labels"), "no mcpAuthentication"),
    ("gateway in a StatefulSet", None, to_kind("StatefulSet"), "outside a Deployment"),
    ("gateway in a bare Pod", None, lambda d: (to_kind("Pod")(d), d.update(spec=d["spec"]["template"]["spec"])), "outside a Deployment"),
    ("no gateway in the render", None, lambda d: (d["metadata"].pop("labels"), container(d).update(image="docker.io/library/busybox:1")), "nothing was checked"),
    ("XDS_ADDRESS", None, lambda d: env(d).append({"name": "XDS_ADDRESS", "value": "http://xds.example.com"}), "XDS_ADDRESS"),
    ("LOCAL_XDS_PATH", None, lambda d: env(d).append({"name": "LOCAL_XDS_PATH", "value": "/tmp/x"}), "LOCAL_XDS_PATH"),
    ("envFrom", None, lambda d: container(d).update(envFrom=[{"configMapRef": {"name": "x"}}]), "container field `envFrom`"),
]


def run(docs):
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        yaml.safe_dump_all(docs, f)
        f.flush()
        result = subprocess.run([str(CHECK), f.name], capture_output=True, text=True)
    return result.returncode, result.stdout + result.stderr


def mutated(config_mutation, deploy_mutation):
    docs = copy.deepcopy(BASE)
    deploy = next(d for d in docs if d["kind"] == "Deployment")
    config_map = next(d for d in docs if d["kind"] == "ConfigMap")
    config = yaml.safe_load(config_map["data"]["config.yaml"])
    if config_mutation:
        config_mutation(config)
    if deploy_mutation:
        deploy_mutation(deploy)
    raw = config.pop(RAW, "")
    config_map["data"]["config.yaml"] = yaml.safe_dump(config) + raw
    return docs


failed = 0
code, out = run(BASE)
if code != 0:
    print(f"FAIL valid.yaml is rejected:\n{out}")
    failed += 1
else:
    print("PASS valid.yaml is accepted")
for name, config_mutation, deploy_mutation, expected in CASES:
    code, out = run(mutated(config_mutation, deploy_mutation))
    if code == 1 and expected in out:
        print(f"PASS rejected: {name}")
    else:
        print(f"FAIL not rejected as expected ({expected!r}): {name} (exit {code})\n{out}")
        failed += 1
print(f"{len(CASES) + 1 - failed}/{len(CASES) + 1} passed")
sys.exit(1 if failed else 0)
