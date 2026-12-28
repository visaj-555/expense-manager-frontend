import type {
  Automation,
  AutomationQueryParams,
  CreateAutomationPayload,
  UpdateAutomationPayload,
} from '@/types/automation.types'
import { supabase } from '@/api/supabaseClient'
import { fetchPage, unwrap } from '@/api/supabaseQuery'

const AUTOMATION_SELECT = `*,
  account:Account!RecurringTransaction_account_fkey(id, name, type),
  category:Category!RecurringTransaction_category_fkey(id, name, icon, color)`

export const automationsService = {
  getAll: async (params: AutomationQueryParams = {}) => {
    await unwrap(supabase.rpc('process_due_automations'))
    return fetchPage<Automation>(
      (options) =>
        supabase
          .from('RecurringTransaction')
          .select(AUTOMATION_SELECT, options)
          .order('isActive', { ascending: false })
          .order('nextRunDate')
          .order('id'),
      params,
    )
  },

  create: (payload: CreateAutomationPayload) =>
    unwrap<Automation>(supabase.rpc('create_automation', { payload })),

  update: (id: string, payload: UpdateAutomationPayload) =>
    unwrap<Automation>(supabase.rpc('update_automation', { p_id: id, payload })),

  runDue: (id: string) => unwrap<Automation>(supabase.rpc('run_automation', { p_id: id })),

  delete: async (id: string) => {
    await unwrap(supabase.from('RecurringTransaction').delete().eq('id', id).select('id').single())
  },
}
