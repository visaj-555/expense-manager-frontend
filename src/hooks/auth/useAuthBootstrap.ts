import { useEffect } from 'react';
import { queryClient } from '../../lib/queryClient';
import { authService } from '../../services/auth.service';
import { useAppDispatch } from '../../store/hooks';
import { clearAuth, setBootstrapping, setUser } from '../../store/slices/authSlice';

export function useAuthBootstrap() {
  const dispatch = useAppDispatch();

  useEffect(() => {
    let cancelled = false;

    async function bootstrap() {
      const user = await authService.getCurrentUser().catch(() => null);
      if (cancelled) return;
      dispatch(user ? setUser(user) : clearAuth());
    }

    dispatch(setBootstrapping(true));
    bootstrap();

    const unsubscribe = authService.onSignedOut(() => {
      dispatch(clearAuth());
      queryClient.clear();
    });

    return () => {
      cancelled = true;
      unsubscribe();
    };
  }, [dispatch]);
}
