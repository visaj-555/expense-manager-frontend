import type { ExportPayload, ExportQueryParams } from '@/types/export.types'
import { supabase } from '@/api/supabaseClient'
import { unwrap } from '@/api/supabaseQuery'

export const exportService = {
  get: (params: ExportQueryParams) =>
    unwrap<ExportPayload>(
      supabase.rpc('get_export', { p_range: params.range, p_year: params.year, p_month: params.month }),
    ),
}
