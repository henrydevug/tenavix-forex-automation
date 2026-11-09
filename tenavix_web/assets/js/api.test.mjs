/**
 * Node smoke tests for Tenavix web API client helpers.
 * Run from tenavix_web/: node --test assets/js/api.test.mjs
 */
import assert from 'node:assert/strict';
import { describe, it, beforeEach } from 'node:test';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const store = new Map();
globalThis.localStorage = {
  getItem: (k) => (store.has(k) ? store.get(k) : null),
  setItem: (k, v) => store.set(k, String(v)),
  removeItem: (k) => store.delete(k),
};

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const { getApiBase, STORAGE_KEYS } = await import(
  pathToFileURL(path.join(__dirname, 'config.js')).href
);
const { api } = await import(pathToFileURL(path.join(__dirname, 'api.js')).href);

describe('config', () => {
  it('returns http API base', () => {
    assert.equal(typeof getApiBase(), 'string');
    assert.match(getApiBase(), /^https?:\/\//);
  });
  it('defines storage keys', () => {
    assert.ok(STORAGE_KEYS.access);
    assert.ok(STORAGE_KEYS.refresh);
    assert.ok(STORAGE_KEYS.user);
  });
});

describe('session storage', () => {
  beforeEach(() => {
    store.clear();
    api.clearSession();
  });
  it('saves and clears session', () => {
    api.saveSession({
      accessToken: 'access-1',
      refreshToken: 'refresh-1',
      refreshExpiresAt: '2099-01-01T00:00:00Z',
      user: { email: 't@example.com', roles: ['TRADER'] },
    });
    assert.equal(api.getAccessToken(), 'access-1');
    assert.equal(api.getRefreshToken(), 'refresh-1');
    assert.equal(api.getUser().email, 't@example.com');
    api.clearSession();
    assert.equal(api.getAccessToken(), null);
    assert.equal(api.getUser(), null);
  });
});

describe('API client surface', () => {
  it('exposes auth and domain methods', () => {
    assert.equal(typeof api.login, 'function');
    assert.equal(typeof api.register, 'function');
    assert.equal(typeof api.listAccounts, 'function');
    assert.equal(typeof api.createAccount, 'function');
    assert.equal(typeof api.activateSubscription, 'function');
    assert.equal(typeof api.listUsers, 'function');
    assert.equal(typeof api.listAuditEvents, 'function');
    assert.equal(typeof api.suspendUser, 'function');
  });
});
