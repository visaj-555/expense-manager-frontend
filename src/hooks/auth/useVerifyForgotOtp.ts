import { useMutation } from '@tanstack/react-query';
import { useNavigate } from 'react-router-dom';
import { authService } from '../../services/auth.service';
import type { VerifyForgotOtpPayload } from '../../types/auth.types';

export function useVerifyForgotOtp() {
  const navigate = useNavigate();

  return useMutation({
    mutationFn: (payload: VerifyForgotOtpPayload) => authService.verifyForgotOtp(payload),
    onSuccess: () => {
      navigate('/reset-password', {
        replace: true,
        state: { codeVerified: true },
      });
    },
  });
}
