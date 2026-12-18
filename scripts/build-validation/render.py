"""Check the packaged Kustomize tree and prepare the vanilla Kind deployment."""

import json
import re
import subprocess
import sys
from pathlib import Path

import yaml

OPERATOR = "RELATED_IMAGE_ODH_MODEL_REGISTRY_OPERATOR_IMAGE"
REST = "RELATED_IMAGE_ODH_MODEL_REGISTRY_IMAGE"
MR = "modelregistries.modelregistry.opendatahub.io"
CATALOG = "catalogs.aihub.opendatahub.io"
AIHUB = "aihubs.components.platform.opendatahub.io"
CORE = "model-registry-operator"
# Expected managers and CRDs in each independently consumable bundle.
BUNDLES = {
    "default": ({CORE}, {MR}),
    "overlays/openshift": ({CORE}, {MR}),
    "overlays/catalog": ({"catalog"}, {CATALOG}),
    "overlays/odh": ({CORE, "catalog"}, {MR, CATALOG}),
    "overlays/aihub": ({"aihub"}, {AIHUB, CATALOG}),
}
# params.env keys each overlay sources its images from. The operand key
# diverges: the ODH core overlay reads IMAGES_REST_SERVICE while AIHub reads
# the RELATED_IMAGE name, so both have to be seeded to exercise the wiring.
OPERATOR_KEYS = ("IMAGES_MODELREGISTRY_OPERATOR", OPERATOR)
OPERAND_KEYS = ("IMAGES_REST_SERVICE", REST)


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def check_rbac(objects):
    grants = set()
    for (kind, ns, name), obj in objects.items():
        if kind not in ("RoleBinding", "ClusterRoleBinding"):
            continue
        ref = obj["roleRef"]
        role = (ref["kind"], ns if ref["kind"] == "Role" else "", ref["name"])
        require(role in objects, f"{name} references missing role {role}")
        for subject in obj.get("subjects", []):
            if subject["kind"] == "ServiceAccount":
                sa = (subject.get("namespace", ns), subject["name"])
                require(("ServiceAccount", *sa) in objects, f"{name} references missing account {sa}")
                grants.add((ns, role, sa))
    return grants


def validate(bundle, docs, work, image, operand):
    objects = {(d["kind"], d["metadata"].get("namespace", ""), d["metadata"]["name"]): d
               for d in docs}
    require(len(objects) == len(docs), f"{bundle} has duplicate resources")
    managers, crds = BUNDLES[bundle]
    require({name for kind, _, name in objects if kind == "CustomResourceDefinition"} == crds,
            f"{bundle} CRD inventory mismatch")
    grants = check_rbac(objects)
    found = set()
    for (kind, ns, name), obj in objects.items():
        if kind != "Deployment":
            continue
        prefix = name.removesuffix("-controller-manager")
        found.add(prefix)
        pod = obj["spec"]["template"]["spec"]
        sa = (ns, pod["serviceAccountName"])
        for scope, role in [("", "manager"), (ns, "leader-election")]:
            key = ("Role" if scope else "ClusterRole", scope, f"{prefix}-{role}-role")
            require((scope, key, sa) in grants, f"{name} missing {role} grant to {sa}")
        for container in pod["containers"] + pod.get("initContainers", []):
            names = [e["name"] for e in container.get("env", [])]
            require(len(set(names)) == len(names), f"{name} duplicate environment variable")
        manager, = [c for c in pod["containers"] if c["name"] == "manager"]
        args = manager["args"]
        command = [] if prefix == CORE else [prefix]
        require(manager["command"] == ["/manager"] and args[:len(command)] == command,
                f"{name} unexpected manager command")
        help_text = (work / f"{prefix}.help").read_text()
        flags = set(re.findall(r"--[\w-]+", help_text))
        for arg in args[len(command):]:
            if arg.startswith("-"):
                require(arg.split("=")[0] in flags, f"{name} unsupported flag {arg}")
        env = {e["name"]: e for e in manager["env"]}
        if prefix != "catalog":
            require(REST in env, f"{name} missing {REST}")
        if bundle in ("default", "overlays/openshift"):
            require(manager["image"] == env[OPERATOR]["value"], f"{name} inconsistent image")
        else:
            require(manager["image"] == env[OPERATOR]["value"] == image,
                    f"{name} operator image substitution failed")
            # Catalog managers declare no operand. The rest take it from
            # params.env through a replacement, so a broken wiring would ship
            # a manager that deploys the wrong registry image.
            if prefix != "catalog":
                require(env[REST].get("value") == operand,
                        f"{name} operand image substitution failed")
        if bundle == "default":
            manager["image"] = env[OPERATOR]["value"] = image
            manager["imagePullPolicy"] = "Never"
            env[REST]["value"] = operand
    require(found == managers, f"{bundle} manager inventory mismatch")
    print(f"{bundle} validated {len(objects)} objects")
    # Kind validates native schemas. These two CRs require platform APIs.
    native = [d for d in docs if (d["apiVersion"], d["kind"]) not in {
        ("monitoring.coreos.com/v1", "ServiceMonitor"), ("template.openshift.io/v1", "Template")
    }]
    (work / (Path(bundle).name + ".json")).write_text(json.dumps(
        {"apiVersion": "v1", "kind": "List", "items": native}))


def main():
    directory, image, operand = sys.argv[1:]
    work = Path(directory)
    tree = work / "modelregistry"
    # AIHub itself is consumed from source, outside the embedded child tree.
    # The composed ODH bundle also includes the sibling catalog overlay.
    require(not any(p.is_symlink() for p in work.rglob("*")), "unexpected manifest symlink")
    seeded = {key: image for key in OPERATOR_KEYS}
    seeded.update({key: operand for key in OPERAND_KEYS})
    for params in work.rglob("params.env"):
        text = params.read_text()
        for key, value in seeded.items():
            line = f"{key}={value}"
            text = re.sub(rf"^{re.escape(key)}=.*$", lambda _, line=line: line, text, flags=re.M)
        params.write_text(text)
    for bundle in BUNDLES:
        path = (work if bundle == "overlays/aihub" else tree) / bundle
        rendered = subprocess.check_output(["kustomize", "build", str(path)])
        validate(bundle, list(yaml.safe_load_all(rendered)), work, image, operand)


if __name__ == "__main__":
    main()
