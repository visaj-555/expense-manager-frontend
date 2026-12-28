import { useCallback } from 'react';
import { useNavigate } from 'react-router-dom';
import { queryClient } from '../../lib/queryClient';
import { authService } from '../../services/auth.service';
import { useAppDispatch } from '../../store/hooks';
import { clearAuth } from '../../store/slices/authSlice';

export function useLogout() {
  const dispatch = useAppDispatch();
  const navigate = useNavigate();

  return useCallback(async () => {
    await authService.logout();
    dispatch(clearAuth());
    queryClient.clear();
    navigate('/login', { replace: true });
  }, [dispatch, navigate]);
}
