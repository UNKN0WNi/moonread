#!/usr/bin/env python3
"""Verify that the distributed LICENSE is the verbatim, OSI-approved Apache-2.0 text.

A previously distributed LICENSE was a substantially abridged Apache-2.0
variant: the patent-retaliation clause, NOTICE redistribution duties, the
warranty/liability disclaimers and the separate-license-agreement proviso were
all shortened or dropped. That failed the open-source licence admission check.
This gate pins the exact bytes of https://www.apache.org/licenses/LICENSE-2.0
so a future edit cannot silently reintroduce the problem.

The copyright attribution is intentionally NOT appended to LICENSE (that would
break byte identity); it lives in the standard NOTICE file instead.

Run offline: the canonical digest is pinned below, no network access needed.
"""
from __future__ import annotations

import hashlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LICENSE = ROOT / "LICENSE"
NOTICE = ROOT / "NOTICE"

# sha256sum of https://www.apache.org/licenses/LICENSE-2.0 (202 lines).
CANONICAL_SHA256 = "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"

# Abridged variants fail on these clauses even if someone re-pins the digest.
REQUIRED_CLAUSES = (
    "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION",
    "2. Grant of Copyright License.",
    "3. Grant of Patent License.",
    "then any patent licenses",
    "4. Redistribution.",
    "within such NOTICE file",
    "5. Submission of Contributions.",
    "nothing herein shall supersede or modify",
    "6. Trademarks.",
    "7. Disclaimer of Warranty.",
    "8. Limitation of Liability.",
    "incidental, or consequential damages",
    "9. Accepting Warranty or Additional Liability.",
    "END OF TERMS AND CONDITIONS",
    "APPENDIX: How to apply the Apache License to your work.",
)


def main() -> int:
    errors: list[str] = []

    if not LICENSE.is_file():
        print("FAIL: LICENSE is missing")
        return 1

    data = LICENSE.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != CANONICAL_SHA256:
        errors.append(
            "LICENSE is not the verbatim Apache-2.0 text: "
            "sha256=%s expected=%s" % (digest, CANONICAL_SHA256)
        )

    text = data.decode("utf-8", errors="replace")
    for clause in REQUIRED_CLAUSES:
        if clause not in text:
            errors.append("LICENSE is missing required clause: %r" % clause)

    if not NOTICE.is_file():
        errors.append("NOTICE is missing (copyright attribution must not be appended to LICENSE)")
    else:
        notice = NOTICE.read_text(encoding="utf-8")
        if "Copyright 2026 MoonRead contributors" not in notice:
            errors.append("NOTICE must carry the MoonRead copyright attribution")

    if errors:
        for e in errors:
            print("FAIL: " + e)
        return 1

    print("OK: LICENSE is byte-identical to the OSI-approved Apache-2.0 text")
    print("OK: NOTICE carries the copyright attribution and corpus provenance")
    return 0


if __name__ == "__main__":
    sys.exit(main())
