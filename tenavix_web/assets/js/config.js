
/** API base URL configuration. */
export function getApiBase() {
  const isBrowser = typeof window !== 'undefined';
  const hostname = isBrowser ? window.location.hostname : '';

  const isLocal = ['localhost', '127.0.0.1'].includes(hostname);

  // Allow API overrides only during local development.
  if (isLocal && typeof localStorage !== 'undefined') {
    const stored = localStorage.getItem('tenavix_api_base');

    if (stored && stored.trim()) {
      return stored.trim().replace(/\/+$/, '');
    }
  }

  // Local development uses the local Dart Shelf server.
  // Production uses the deployed Tenavix backend.
  return isLocal
    ? 'http://localhost:8080'
    : 'https://tenavix-forex-automation.onrender.com';
}

export const STORAGE_KEYS = {
  access: 'tenavix_access_token',
  refresh: 'tenavix_refresh_token',
  user: 'tenavix_user',
  refreshExp: 'tenavix_refresh_expires',
};
