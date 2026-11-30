# Stage G (G2): which workflows may name which environment, and on which triggers.
# Reads every file in a workflows folder and an allowlist (.github/environment-uses.txt),
# and refuses:
#   - a workflow file that has no line in the allowlist (and a line for a missing file)
#   - an environment: that isn't a plain name or {name: <plain name>}, or whose name holds
#     an expression (${{ ... }}); in the mapping form, a deployment: other than true/false
#   - an environment the allowlist doesn't give that workflow
#   - a workflow trigger the allowlist doesn't give that environment. Every job can run on
#     every trigger of its file, so each trigger counts for each environment in the file.
#     push counts as "push:tags=release-*" only if it filters on exactly that tag and
#     nothing else, and as "push" otherwise.
#   - a job that calls a reusable workflow (uses:), whose environments this can't see
#   - in a file whose allowlist line has the word deployment=false (stage I, R16), a job
#     that names an environment without the mapping form and deployment: false, so it
#     can't leave a deployment record
#   - YAML that doesn't parse, or with duplicate keys
# Environment names are compared lowercased and trimmed, as GitHub matches them.
# Prints file names, environment names and verdicts only.
#
# Usage: python3 -I check-environments.py <workflows dir> <allowlist>  exit 0 ok, 1 refused
# Needs PyYAML (python3-yaml), as installed on GitHub's ubuntu-24.04 image; with no PyYAML
# it fails rather than skipping.
import os
import sys

try:
    import yaml
except ImportError:
    print("check-environments: FAIL: PyYAML not installed")
    sys.exit(1)


class NoDupLoader(yaml.SafeLoader):
    pass


def _mapping(loader, node, deep=False):
    keys = set()
    for k, _ in node.value:
        key = loader.construct_object(k, deep=deep)
        if key in keys:
            raise yaml.constructor.ConstructorError(None, None, "duplicate key", k.start_mark)
        keys.add(key)
    return loader.construct_mapping(node, deep=deep)


NoDupLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _mapping)


def load_allowlist(path):
    allowed = {}
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            fields = line.split()
            name, uses = fields[0], fields[1:]
            if name in allowed:
                raise ValueError(f"allowlist line {n}: {name} listed twice")
            envs = {}
            no_deploy = False
            for u in uses:
                if u == "-":
                    continue
                if u == "deployment=false":
                    no_deploy = True
                    continue
                env, sep, trig = u.partition(":")
                if not sep or not env or not trig:
                    raise ValueError(f"allowlist line {n}: bad entry")
                envs[env.lower()] = set(trig.split(","))
            allowed[name] = (envs, no_deploy)
    return allowed


def triggers(on):
    if isinstance(on, str):
        on = [on]
    if isinstance(on, list):
        return {"push" if t == "push" else str(t) for t in on}
    if not isinstance(on, dict):
        raise ValueError("on: is not a name, list or mapping")
    out = set()
    for event, conf in on.items():
        if event == "push":
            exact = isinstance(conf, dict) and list(conf) == ["tags"] and conf["tags"] == ["release-*"]
            out.add("push:tags=release-*" if exact else "push")
        else:
            out.add(str(event))
    return out


def env_name(job_name, env):
    if isinstance(env, dict):
        if set(env) - {"name", "url", "deployment"} or "name" not in env:
            raise ValueError(f"job {job_name}: environment mapping without a plain name")
        if "deployment" in env and not isinstance(env["deployment"], bool):
            raise ValueError(f"job {job_name}: environment deployment is not true or false")
        env = env["name"]
    if not isinstance(env, str):
        raise ValueError(f"job {job_name}: environment is not a name")
    if "${{" in env or "}}" in env:
        raise ValueError(f"job {job_name}: environment name is an expression")
    return env.strip().lower()


def check_file(path, envs_allowed, no_deploy):
    problems = []
    with open(path, encoding="utf-8") as f:
        doc = yaml.load(f, Loader=NoDupLoader)
    if not isinstance(doc, dict):
        return ["not a mapping"]
    # YAML 1.1 reads the key "on" as true
    on = doc.get("on", doc.get(True))
    if on is None:
        return ["no on:"]
    trig = triggers(on)
    jobs = doc.get("jobs")
    if not isinstance(jobs, dict):
        return ["no jobs:"]
    for job_name, job in jobs.items():
        if not isinstance(job, dict):
            problems.append(f"job {job_name}: not a mapping")
            continue
        if "uses" in job:
            problems.append(f"job {job_name}: calls a reusable workflow")
        if "environment" not in job:
            continue
        try:
            env = env_name(job_name, job["environment"])
        except ValueError as e:
            problems.append(str(e))
            continue
        if no_deploy and not (isinstance(job["environment"], dict) and job["environment"].get("deployment") is False):
            problems.append(f"job {job_name}: environment {env} without deployment: false")
        if env not in envs_allowed:
            problems.append(f"job {job_name}: environment {env} not allowed in this workflow")
            continue
        extra = trig - envs_allowed[env]
        if extra:
            problems.append(f"job {job_name}: environment {env} on trigger(s) {','.join(sorted(extra))} not allowed")
    return problems


def main():
    if len(sys.argv) != 3:
        print("usage: check-environments.py <workflows dir> <allowlist>")
        return 1
    wdir, allow_path = sys.argv[1], sys.argv[2]
    try:
        allowed = load_allowlist(allow_path)
    except (OSError, ValueError) as e:
        print(f"check-environments: FAIL: allowlist: {e}")
        return 1
    files = sorted(os.listdir(wdir))
    fail = 0
    for name in files:
        path = os.path.join(wdir, name)
        if name not in allowed:
            print(f"FAIL {name}: not in the allowlist")
            fail = 1
            continue
        try:
            problems = check_file(path, *allowed[name])
        except (OSError, yaml.YAMLError, ValueError) as e:
            problems = [f"unreadable: {type(e).__name__}"]
        if problems:
            fail = 1
            for p in problems:
                print(f"FAIL {name}: {p}")
        else:
            print(f"ok {name}")
    for name in sorted(set(allowed) - set(files)):
        print(f"FAIL {name}: in the allowlist but not in the folder")
        fail = 1
    print(f"check-environments: {len(files)} files, {'FAIL' if fail else 'ok'}")
    return fail


if __name__ == "__main__":
    sys.exit(main())
