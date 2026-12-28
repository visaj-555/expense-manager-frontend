import type { AuthError } from '@supabase/supabase-js';
import { AUTH_STORAGE_KEY, supabase, verificationClient } from '../api/supabaseClient';
import { unwrap } from '../api/supabaseQuery';
import type {
  ChangePasswordPayload,
  ForgotPasswordPayload,
  LoginPayload,
  RegisterPayload,
  ResendOtpPayload,
  ResetPasswordPayload,
  User,
  VerifyForgotOtpPayload,
  VerifyOtpPayload,
} from '../types/auth.types';

function assertOk({ error }: { error: AuthError | null }) {
  if (error) throw error;
}

export const authService = {
  register: async ({ name, email, password }: RegisterPayload) => {
    const { data, error } = await supabase.auth.signUp({ email, password, options: { data: { name } } });
    if (error) throw error;
    // Supabase hides that an email is taken: it succeeds, but with no identities.
    if (data.user?.identities?.length === 0) throw new Error('Email already exists');
  },

  verifyOtp: async ({ email, otp }: VerifyOtpPayload) => {
    assertOk(await verificationClient.auth.verifyOtp({ email, token: otp, type: 'email' }));
    await verificationClient.auth.signOut({ scope: 'local' });
  },

  resendOtp: async ({ email, otpType }: ResendOtpPayload) => {
    assertOk(
      otpType === 'FORGOT_PASSWORD'
        ? await supabase.auth.resetPasswordForEmail(email)
        : await supabase.auth.resend({ type: 'signup', email }),
    );
  },

  login: async (payload: LoginPayload) => {
    assertOk(await supabase.auth.signInWithPassword(payload));
  },

  /** The signed-in user, or null when there is no session. */
  getCurrentUser: async (): Promise<User | null> => {
    const { data: sessionData } = await supabase.auth.getSession();
    if (!sessionData.session) return null;

    const { data, error } = await supabase.auth.getUser();
    if (error) throw error;

    const { id, email = '', app_metadata: appMetadata } = data.user;
    const profile = await unwrap<{ name: string }>(supabase.from('User').select('name').eq('id', id).single());
    return { id, email, name: profile.name, role: appMetadata.role ?? 'USER' };
  },

  /** Also fires when the session expires or the user signs out in another tab. */
  onSignedOut: (callback: () => void) => {
    const { data } = supabase.auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_OUT') callback();
    });
    return () => data.subscription.unsubscribe();
  },

  logout: async () => {
    const { error } = await supabase.auth.signOut({ scope: 'local' });
    // Offline, Supabase keeps the session. Signing out must still work on this device.
    if (error) localStorage.removeItem(AUTH_STORAGE_KEY);
  },

  forgotPassword: async ({ email }: ForgotPasswordPayload) => {
    assertOk(await supabase.auth.resetPasswordForEmail(email));
  },

  /** Keeps the recovery session in memory for resetPassword. */
  verifyForgotOtp: async ({ email, otp }: VerifyForgotOtpPayload) => {
    assertOk(await verificationClient.auth.verifyOtp({ email, token: otp, type: 'recovery' }));
  },

  resetPassword: async ({ newPassword }: ResetPasswordPayload) => {
    const { data } = await verificationClient.auth.getSession();
    if (!data.session) throw new Error('Your reset code has expired. Request a new one.');

    assertOk(await verificationClient.auth.updateUser({ password: newPassword }));
    await verificationClient.auth.signOut({ scope: 'global' });
  },

  changePassword: async ({ currentPassword, newPassword }: ChangePasswordPayload) => {
    const { data } = await supabase.auth.getSession();
    const email = data.session?.user.email;
    if (!email) throw new Error('Sign in again to change your password');

    const { error } = await verificationClient.auth.signInWithPassword({ email, password: currentPassword });
    if (error) throw error.code === 'invalid_credentials' ? new Error('Invalid current password') : error;
    await verificationClient.auth.signOut({ scope: 'local' });

    assertOk(await supabase.auth.updateUser({ password: newPassword }));
    await supabase.auth.signOut({ scope: 'others' });
  },
};
