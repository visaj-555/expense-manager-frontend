import type {
  CashflowTrend,
  CategoryAnalysis,
  DeepInsights,
  DeepInsightsParams,
  MonthlyAnalyticsParams,
  TopExpense,
  TrendAmount,
  YearlyAnalyticsParams,
} from '@/types/analytics.types'
import { supabase } from '@/api/supabaseClient'
import { unwrap } from '@/api/supabaseQuery'

export const analyticsService = {
  getMonthlyCategoryAnalysis: (params: MonthlyAnalyticsParams = {}) =>
    unwrap<CategoryAnalysis>(
      supabase.rpc('get_category_analysis', { p_period: 'MONTHLY', p_year: params.year, p_month: params.month }),
    ),

  getYearlyCategoryAnalysis: (params: YearlyAnalyticsParams = {}) =>
    unwrap<CategoryAnalysis>(supabase.rpc('get_category_analysis', { p_period: 'YEARLY', p_year: params.year })),

  getCategoryTrend: (categoryId: string) =>
    unwrap<TrendAmount[]>(supabase.rpc('get_category_trend', { p_category_id: categoryId })),

  getCashflowTrend: () => unwrap<CashflowTrend[]>(supabase.rpc('get_cashflow_trend')),

  getTopExpenses: () =>
    unwrap<TopExpense[]>(
      supabase
        .from('Transaction')
        .select('title, amount')
        .eq('type', 'EXPENSE')
        .order('amount', { ascending: false })
        .limit(10),
    ),

  getDeepInsights: (params: DeepInsightsParams = {}) =>
    unwrap<DeepInsights>(
      supabase.rpc('get_deep_insights', {
        p_period: params.period,
        p_year: params.year,
        p_month: params.month,
        p_category_id: params.categoryId || undefined,
      }),
    ),
}
