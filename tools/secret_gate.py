#!/usr/bin/env python3
"""Standalone Git credential gate. Findings contain locations, never secret values.

Supports --staged and the standard pre-push stdin protocol. No network access.
"""
import argparse
import re
import subprocess
import sys

RULES = (
    ("private-key", re.compile(r"-----BEGIN (?:OPENSSH |RSA |EC |DSA |ENCRYPTED )?PRIVATE KEY-----")),
    ("github-token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b")),
    ("provider-key", re.compile(r"\bsk-(?!example(?:-|\b)|dummy(?:-|\b)|test(?:-|\b))[A-Za-z0-9_-]{20,}\b")),
    ("aws-access-key", re.compile(r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b")),
    ("url-password", re.compile(r"\bhttps?://[^\s/@:]+:[^\s/@]+@")),
    ("literal-credential", re.compile(r'''(?i)\b(?:password|passwd|secret_key|api_key|access_token)\b\s*[:=]\s*["']([^"']{8,})["']''')),
)


def git(*args):
    result = subprocess.run(["git", *args], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError("Git scan input unavailable")
    return result.stdout


def scan_patch(patch):
    findings = []
    path, line, in_hunk = "unknown", 0, False
    for row in patch.splitlines():
        if row.startswith("diff --git "):
            in_hunk = False
        elif row.startswith("+++ b/"):
            path = row[6:]
        elif row.startswith("@@ "):
            match = re.search(r"\+(\d+)", row)
            if match:
                line, in_hunk = int(match.group(1)), True
        elif in_hunk and row.startswith("+"):
            for name, pattern in RULES:
                match = pattern.search(row[1:])
                if match:
                    if name == "literal-credential" and match.group(1).lower() in {
                        "changeme", "redacted", "placeholder", "example", "dummy-password"
                    }:
                        continue
                    findings.append((path, line, name))
            line += 1
        elif in_hunk and row.startswith(" "):
            line += 1
    return sorted(set(findings))


def push_patches(lines):
    empty = git("hash-object", "-t", "tree", "/dev/null").strip()
    zero = "0" * 40
    for row in lines:
        fields = row.split()
        if len(fields) != 4:
            raise RuntimeError("Invalid pre-push input")
        _, local, _, remote = fields
        if local == zero:
            continue
        # Scan every new commit, not just the endpoint diff. For a new remote
        # branch scan all reachable history so removed secrets are also caught.
        commits = git("rev-list", local, *([] if remote == zero else ["^" + remote])).splitlines()
        for commit in commits:
            yield git("diff-tree", "--root", "-m", "-p", "--no-ext-diff", "--unified=0", commit)
        yield git("diff", "--no-ext-diff", "--unified=0", empty if remote == zero else remote, local)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--staged", action="store_true")
    modes.add_argument("--pre-push", action="store_true")
    args = parser.parse_args()
    try:
        patches = [git("diff", "--cached", "--no-ext-diff", "--unified=0")] if args.staged else push_patches(sys.stdin)
        findings = sorted(set(item for patch in patches for item in scan_patch(patch)))
    except (OSError, RuntimeError) as exc:
        print("Credential scan failed:", str(exc), file=sys.stderr)
        return 2
    for path, line, rule in findings:
        print(f"Credential rejected: {path}:{line}: {rule}", file=sys.stderr)
    if findings:
        return 1
    print("PASS: credential gate")
    return 0


if __name__ == "__main__":
    sys.exit(main())
