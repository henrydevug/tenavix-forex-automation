# Cycle 3 Security Review

**Scope:** Tenavix web client + Dart/Shelf API as of Cycle 3 engineering pass.

## Findings

| ID | Topic | Severity | Status |
|----|--------|----------|--------|
| S1 | Passwords hashed with Argon2id | — | OK |
| S2 | JWT access + rotating refresh tokens | — | OK (unit/security tests) |
| S3 | Admin routes require ADMIN role server-side | — | OK |
| S4 | Account ownership isolation | — | OK |
| S5 | Broker passwords never accepted/stored | — | OK |
| S6 | Tokens in `localStorage` | Medium | Accepted for DEMO; XSS can steal tokens. Prefer httpOnly cookies for production. |
| S7 | CORS allow-all | Medium | Local DEMO only; restrict origins in production. |
| S8 | SQL injection | — | Parameterized queries (`Sql.named`) |
| S9 | XSS in dashboard/admin tables | Low | Values escaped via `escapeHtml` in admin/dashboard scripts |
| S10 | Hardcoded secrets in repo | High if present | Env-based DB password required; never commit real secrets |
| S11 | Live trading | — | UI disables live; EA DEMO-first |

## Token storage decision

**Current:** access + refresh tokens in `localStorage`.

**Rationale:** Simple SPA-style static hosting without a same-site cookie session service.

**Limitation:** Any XSS can exfiltrate tokens. Mitigations: avoid `innerHTML` with untrusted data (use escape helpers), Content-Security-Policy (future), migrate to httpOnly secure cookies + CSRF strategy for production.

## Authorization model

Frontend route guards (`auth-guard.js`) improve UX only. **All privileged operations are enforced in Dart services** via `Authorization.requireAdmin` / ownership checks.

## Residual risk

- No automated Playwright suite in this environment (browser E2E **BLOCKED** for tooling).
- Production hardening of CORS and session cookies remains Cycle 4+ work.
