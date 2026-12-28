import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const publishableKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY

if (!url || !publishableKey) {
  throw new Error('Supabase is not configured. Copy .env.example to .env.local and fill in both values.')
}

export const AUTH_STORAGE_KEY = 'expense-manager-auth'

/** Signed-in client. Stores and refreshes the session on its own. */
export const supabase = createClient(url, publishableKey, {
  auth: { storageKey: AUTH_STORAGE_KEY, detectSessionInUrl: false },
})

/**
 * In-memory client for one-off checks (email codes, current password).
 * Verifying a code creates a session, and that must not sign the user in to the app.
 */
export const verificationClient = createClient(url, publishableKey, {
  auth: {
    storageKey: `${AUTH_STORAGE_KEY}-verification`,
    persistSession: false,
    autoRefreshToken: false,
    detectSessionInUrl: false,
  },
})
