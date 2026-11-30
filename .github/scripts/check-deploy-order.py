# Stage I (R20): the deploy job of deploy-production.yml must start with the check that the
# tagged commit is on main, so no later step (checkout, install, deploy) runs first.
# Refuses unless the job "deploy" exists, its first step is a run: step (no uses:), and that
# step calls the compare API as main...$SHA. Prints fixed words only.
#
# Usage: python3 -I check-deploy-order.py <deploy-production.yml>  exit 0 ok, 1 refused
# Needs PyYAML, as check-environments.py does.
import sys

try:
    import yaml
except ImportError:
    print("check-deploy-order: FAIL: PyYAML not installed")
    sys.exit(1)

COMPARE = "/compare/main...$SHA"


def problem(doc):
    if not isinstance(doc, dict):
        return "not a mapping"
    jobs = doc.get("jobs")
    if not isinstance(jobs, dict) or not isinstance(jobs.get("deploy"), dict):
        return "no deploy job"
    steps = jobs["deploy"].get("steps")
    if not isinstance(steps, list) or not steps or not isinstance(steps[0], dict):
        return "deploy job has no steps"
    first = steps[0]
    if "uses" in first or not isinstance(first.get("run"), str):
        return "first step is not a run: step"
    if COMPARE not in first["run"]:
        return "first step is not the reachability check (compare main...$SHA)"
    return None


def main():
    if len(sys.argv) != 2:
        print("usage: check-deploy-order.py <deploy-production.yml>")
        return 1
    try:
        with open(sys.argv[1], encoding="utf-8") as f:
            doc = yaml.safe_load(f)
    except (OSError, yaml.YAMLError) as e:
        print(f"check-deploy-order: FAIL: unreadable: {type(e).__name__}")
        return 1
    p = problem(doc)
    if p:
        print(f"check-deploy-order: FAIL: {p}")
        return 1
    print("check-deploy-order: ok, the deploy job starts with the reachability check")
    return 0


if __name__ == "__main__":
    sys.exit(main())
