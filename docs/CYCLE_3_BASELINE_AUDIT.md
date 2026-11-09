# Cycle 3 Baseline Audit

**Date:** 2026-11-09  
**Repository branch (engineering workspace):** `master` @ `d8228ac`  
**GitHub `main` (as of last known push):** `cb00750` merge of Cycle 1–2 (+ may lag `package.json` ES module fix)

## 1. Existing functionality

### Backend (Dart / Shelf)

| Area | Status |
|------|--------|
| Auth register / login / refresh / logout | Implemented |
| JWT access + refresh rotation | Implemented; security tests exist |
| Trading account CRUD (register, list, get) | Implemented; ownership checks |
| License auto-issue + EA validate endpoint | Implemented |
| Subscription activate + get | Implemented |
| Admin suspend user | Implemented |
| Admin list users (paginated, filter) | Implemented (Cycle 2) |
| Admin audit events list | Implemented (Cycle 2) |
| PostgreSQL repositories + migration 001 | Implemented |
| CORS + `bin/server.dart` | Implemented |
| Env-based DB credentials (`TENAVIX_DB_*`) | Implemented |

### Frontend (`tenavix_web`)

| Area | Status |
|------|--------|
| Landing page (hero, features, pricing, FAQ, disclaimer) | Present |
| Login / register forms | Present; call real APIs |
| Auth guards | Present |
| Central API client + token storage | Present (`localStorage`) |
| Trader dashboard (accounts, connect, activate sub) | Present |
| Admin dashboard (users, suspend, audit) | Present |
| `package.json` `"type": "module"` | Present in this workspace |

### Tests / CI

| Suite | Status |
|-------|--------|
| Dart unit + security | Present and previously green |
| Dart integration (Postgres) | Present; requires env credentials |
| JS smoke (`api.test.mjs`) | Present; needs `"type": "module"` |
| Playwright E2E | **Not present** |
| GitHub Actions CI | Present (Dart + JS smoke) |

## 2. Broken / fragile functionality

| Issue | Severity | Notes |
|-------|----------|-------|
| Node ESM without `package.json` type module | Medium | Fixed in workspace; confirm on GitHub `main` |
| Analyzer unused imports (older trees) | Low | Cleaned in env-credential commits; re-verify after merge |
| Hardcoded local DB passwords on developer machines | High if committed | Must remain env-only; never commit |
| Tokens in `localStorage` | Medium (XSS surface) | Documented limitation; httpOnly cookies not yet adopted |

## 3. Missing functionality (vs Cycle 3 goals)

| Gap | Backend | Frontend |
|-----|---------|----------|
| How-it-works section on landing | N/A | Partial / missing depth |
| Profile update API | **Missing** | Settings display only |
| Trade / transaction history | **Missing by design (Sprint scope)** | Honest empty state |
| Remote emergency stop | **Missing by design (EA-local)** | Explained in UI |
| Global admin account directory | **Missing** | Not simulated |
| Playwright E2E suite | N/A | **Missing** |
| Measured coverage reports | Partial | Not automated with % |

## 4. Security concerns

1. **Frontend auth is not authorization** — all admin routes must keep server-side RBAC (already enforced).
2. **localStorage tokens** — vulnerable to XSS; mitigate with CSP, careful DOM use, future httpOnly sessions.
3. **CORS `Access-Control-Allow-Origin: *`** — acceptable for local DEMO; tighten for production.
4. **No broker passwords** in backend — preserved.
5. **DEMO default / live disabled** in UI — preserve.

## 5. API / frontend integration map

| UI action | Method | Path | Verified in backend |
|-----------|--------|------|---------------------|
| Register | POST | `/api/v1/auth/register` | Yes |
| Login | POST | `/api/v1/auth/login` | Yes |
| Refresh | POST | `/api/v1/auth/refresh` | Yes |
| Logout | POST | `/api/v1/auth/logout` | Yes |
| List accounts | GET | `/api/v1/accounts` | Yes |
| Create account | POST | `/api/v1/accounts` | Yes |
| Activate subscription | POST | `/api/v1/subscriptions/activate` | Yes |
| Get subscription | GET | `/api/v1/subscriptions/:id` | Yes |
| Admin list users | GET | `/api/v1/admin/users` | Yes |
| Admin suspend | POST | `/api/v1/admin/users/:id/suspend` | Yes |
| Admin audit | GET | `/api/v1/admin/audit-events` | Yes |
| Health | GET | `/health` | Yes |

## 6. Acceptance criteria for Cycle 3 (working set)

1. Baseline audit published (this document).
2. ES module / Node smoke tests pass.
3. Landing page includes how-it-works + complete marketing sections.
4. Auth + trader + admin journeys documented and backed by real endpoints.
5. Dart analyze clean; unit + security tests pass.
6. Integration tests pass when Postgres env is configured.
7. CI workflow remains mandatory for Dart + JS smoke.
8. Security review + completion report written.
9. Playwright E2E: implement if tooling allows; otherwise **BLOCKED** with explicit reason.
10. No credentials committed.

## 7. Required fixes (ordered)

1. Confirm `tenavix_web/package.json` on all clones.
2. Expand landing page (how-it-works, contact clarity).
3. Expand dashboard EA setup / DEMO instructions.
4. Expand JS tests (session, headers).
5. Run Dart quality gates.
6. Document security (token storage, CORS).
7. Playwright: attempt; mark blocked if browsers unavailable in environment.
