# Cycle 3 Test Report

**Environment:** Linux engineering workspace  
**Date:** 2026-11-09

## Commands executed

```bash
cd tenavix_web && node --test assets/js/api.test.mjs
cd tenavix_server && dart analyze
cd tenavix_server && dart test test/unit
cd tenavix_server && dart test test/security/security_tests.dart
```

## Results

| Suite | Result | Notes |
|-------|--------|-------|
| Node `api.test.mjs` | **4/4 passed** | Requires `package.json` `"type": "module"` |
| `dart analyze` | **No issues found** | |
| `dart test test/unit` | **14/14 passed** | Includes admin directory tests |
| `dart test test/security` | **9/9 passed** | |
| `dart test test/integration` | **Not re-run** this pass | Requires Postgres + `TENAVIX_DB_*` |
| Playwright E2E | **BLOCKED** | Not installed / not executed in this environment |
| Coverage % | **Not measured** | No lcov report generated |

## Windows developer expectations

```powershell
$env:TENAVIX_DB_PASSWORD="..."
dart test test/integration
node --test tenavix_web\assets\js\api.test.mjs
```

Integration was previously green on Windows after Postgres user setup.
