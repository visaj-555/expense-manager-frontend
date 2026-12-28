import type { Account, AccountQueryParams, CreateAccountPayload, UpdateAccountPayload } from '@/types/account.types'
import { supabase } from '@/api/supabaseClient'
import { FOREIGN_KEY_VIOLATION, containsPattern, fetchPage, unwrap } from '@/api/supabaseQuery'

const update = (id: string, payload: UpdateAccountPayload) =>
  unwrap<Account>(supabase.rpc('update_account', { p_id: id, payload }))

export const accountsService = {
  getAll: (params: AccountQueryParams = {}) => {
    const { type, isArchived = false, search, orderBy = 'createdAt', order = 'desc' } = params
    return fetchPage<Account>((options) => {
      let query = supabase.from('AccountWithBalance').select('*', options).eq('isArchived', isArchived)
      if (type) query = query.eq('type', type)
      if (search) query = query.ilike('name', containsPattern(search))
      return query.order(orderBy, { ascending: order === 'asc' }).order('id')
    }, params)
  },

  getById: (id: string) =>
    unwrap<Account>(supabase.from('AccountWithBalance').select('*').eq('id', id).single()),

  create: (payload: CreateAccountPayload) =>
    unwrap<Account>(supabase.rpc('create_account', { payload })),

  update,

  archive: (id: string) => update(id, { isArchived: true }),

  restore: (id: string) => update(id, { isArchived: false }),

  delete: async (id: string) => {
    await unwrap(supabase.from('Account').delete().eq('id', id).select('id').single(), {
      [FOREIGN_KEY_VIOLATION]:
        'Cannot delete an account that has transactions, transfers or automations. Archive it instead.',
    })
  },
}
