import { isAuthApiError } from '@supabase/supabase-js';
import { useMutation } from '@tanstack/react-query';
import { useNavigate } from 'react-router-dom';
import { authService } from '../../services/auth.service';
import { useAppDispatch } from '../../store/hooks';
import { setUser } from '../../store/slices/authSlice';
import type { LoginPayload } from '../../types/auth.types';

export function useLogin() {
  const dispatch = useAppDispatch();
  const navigate = useNavigate();

  return useMutation({
    mutationFn: async (payload: LoginPayload) => {
      await authService.login(payload);
      const user = await authService.getCurrentUser();
      if (!user) throw new Error('Login failed');
      return user;
    },
    onSuccess: (user) => {
      dispatch(setUser(user));
      navigate('/dashboard', { replace: true });
    },
    onError: async (error, { email }) => {
      if (!isAuthApiError(error) || error.code !== 'email_not_confirmed') return;
      // A failed resend (rate limit) is fine here: the next screen has its own resend button.
      await authService.resendOtp({ email, otpType: 'EMAIL_VERIFICATION' }).catch(() => undefined);
      navigate('/verify-otp', { state: { email } });
    },
  });
}
