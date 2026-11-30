# Security review and issue history

This document records security-related findings and deployment defects
identified during LabDash hardening through 2026-11-30. It is an issue
inventory, not a guarantee that every possible vulnerability has been found.

## Findings

| # | Severity | Status | Area | Finding and impact |
|---|---|---|---|---|
| 1 | 🟠 HIGH if repository is public; 🟡 MEDIUM otherwise | **Open** | `instance/db.sqlite`, `instance/security.log` | Both runtime files are tracked by Git. The database contains account password hashes, which can be attacked offline if copied; the security log may contain usernames, IP addresses, and user-agent strings. `.gitignore` lists `instance`, but ignore rules do not stop files that are already tracked from being committed or pushed. Anyone with repository access can retrieve the files and their Git history. |
| 2 | 🟡 MEDIUM | **Fixed in current code** | `deploy.sh` systemd bind; `app.py` development bind | Earlier systemd configuration could bind the application to a network interface without TLS when no domain/reverse proxy was configured, exposing login traffic to network interception. The development server also previously listened on all interfaces. Current systemd deployment and development-server defaults bind to `127.0.0.1`; configured Caddy deployment is intended to provide HTTPS. Existing servers must receive the updated deployment configuration for this fix to apply. |
| 3 | 🟡 MEDIUM, configuration-dependent | **Open if Compose is used without host firewall restrictions** | `compose.yaml` Caddy ports | Compose publishes ports 80 and 443 (including UDP 443) on the host's network interfaces. Caddy provides HTTPS, but this makes the web application network-reachable wherever routing/firewall policy permits. This does not meet a “SSH ingress only” host policy. Keep systemd localhost mode for SSH port forwarding, or explicitly restrict web ports at the host/network firewall before using Compose. |
| 4 | ⚪ LOW | **Fixed** | `deploy.sh` systemd setup | The script used `APP_GROUP` under `set -u` without assigning it, so normal systemd deployment could terminate during quiet-mode setup. Fixed by resolving the service account's primary group and using it consistently (`25dcd93`). This was a deployment reliability bug, not an exploitable vulnerability. |

## Previously applied safeguards

- CSRF protection is enabled, and logout requires POST.
- Session cookies use `HttpOnly` and `SameSite=Lax`; `Secure` is enabled for
  HTTPS deployments.
- Security response headers include a restrictive Content Security Policy,
  frame protections, and MIME sniffing protections.
- Login attempts are rate-limited; Compose uses Redis-backed shared rate-limit
  storage.
- Quiet-mode controls require authentication and a configured LabDash username;
  power changes go through a restricted root-owned helper and thermal guard.
- The Compose app and Redis drop capabilities and use read-only root
  filesystems. Caddy is the only container publishing web ports.
- The development server now binds to localhost and refuses to start without
  a non-empty `SECRET_KEY`.

These safeguards reduce risk but do not protect sensitive runtime data that
has already been committed to Git, nor do they override host firewall policy.

## Recommended follow-up

1. Stop tracking the runtime database and log, and prevent them from being
   added again. If repository history or a remote may be accessible to others,
   treat the password hashes and log contents as exposed: rotate affected
   account passwords and assess whether Git history cleanup is needed. Removing
   the files in a later commit alone does not remove prior copies.
2. Keep the systemd app bound to localhost if the intended ingress is SSH
   forwarding only. Do not start the Compose deployment unless web-port access
   is intentionally allowed or separately blocked by firewall policy.

## Review limitations

The Compose runtime was not validated on the review workstation because Docker
was unavailable. Temperature-based quiet-mode recovery depends on the accuracy
of the host's kernel sensor readings; this is a hardware reliability caveat,
not an identified security vulnerability.
