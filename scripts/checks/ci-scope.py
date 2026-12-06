"""Select additional checks from the exact merge tree tested by pull_request CI."""
import os
from pathlib import Path
import sys

GROUPS = ("native", "plugin", "brand", "artifact")
ALL = frozenset(GROUPS)
# Keep the selector self-contained. A test checks this list against the plugin suite.
PLUGIN_TESTS = {
    "scripts/tests/test_plugins.py", "scripts/tests/test_agent_output.py", "scripts/tests/test_codex_actions.py",
    "scripts/tests/test_dsh_release.py", "scripts/tests/test_skill_release.py",
}


def affected(path):
    # The installation guide ships as the README in the release archive.
    if path == "docs/install.md":
        return ALL
    if path in {"README.md", "README.zh-CN.md"} or (path.startswith("docs/") and path.endswith(".md")):
        return set()
    if path in PLUGIN_TESTS or path == "package.json" or path.startswith((
            "plugins/", "skills/", "packages/iphone-use-skill/", ".agents/plugins/",
            ".claude-plugin/", "scripts/plugin/")):
        return {"plugin"}
    if path.startswith("assets/brand/"):
        # Plugin artwork and the favicon embedded in native preview share these assets.
        return {"brand", "plugin", "native"}
    if path.startswith("scripts/brand/"):
        return {"brand"}
    if path.startswith(("Runner/Assets.xcassets/", "Runner/AppIcon.icon/")):
        return {"brand", "native"}
    if path.startswith(("Sources/", "Runner/", "Tests/", "packages/runner-support/", "scripts/device/")):
        return {"native"}
    # Includes CI, shared checks, release tools, package dependencies and unknown paths.
    return ALL


def select(paths):
    if not paths:
        return ALL
    groups = set()
    for path in paths:
        groups.update(affected(path))
    return groups


def main():
    # Git supplies NUL-separated names, including both sides of every move.
    raw = sys.stdin.buffer.read()
    if raw and not raw.endswith(b"\0"):
        raise ValueError("Truncated path list")
    groups = select([os.fsdecode(path) for path in raw.split(b"\0") if path])
    print("Required checks:", "quick", *sorted(groups))
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
        for group in GROUPS:
            print(f"{group}={str(group in groups).lower()}", file=output)


if __name__ == "__main__":
    main()
