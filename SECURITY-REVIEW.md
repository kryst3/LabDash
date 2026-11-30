# Security review

Review of the current LabDash application and deployment surfaces, completed
2026-11-30.

## Summary

No high-confidence security vulnerability was identified in the reviewed
code. One medium-severity deployment bug was found:

| Severity | File | Lines | Finding | Confidence |
|---|---|---:|---|---:|
| Medium | `deploy.sh` | 195-196 | `APP_GROUP` is referenced under `set -u` without being assigned. A normal systemd deployment exits with an unbound-variable error during quiet-mode setup. An inherited `APP_GROUP` may mask the issue. | 10/10 |

This prevents a normal systemd deployment from completing its setup. It is a
reliability issue rather than a demonstrated security vulnerability. The review
did not make code changes; this report records the finding for follow-up.
