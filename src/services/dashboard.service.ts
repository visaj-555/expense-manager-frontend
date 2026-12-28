import type { DashboardData } from '@/types/dashboard.types'
import { supabase } from '@/api/supabaseClient'
import { unwrap } from '@/api/supabaseQuery'

export const dashboardService = {
  getDashboard: () => unwrap<DashboardData>(supabase.rpc('get_dashboard')),
}
