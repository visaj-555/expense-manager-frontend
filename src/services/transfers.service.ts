import type {
  CreateTransferPayload,
  Transfer,
  TransferQueryParams,
  UpdateTransferPayload,
} from '@/types/transfer.types'
import { supabase } from '@/api/supabaseClient'
import { containsPattern, endOfDay, fetchPage, unwrap } from '@/api/supabaseQuery'

const TRANSFER_SELECT = `*,
  fromAccount:Account!Transfer_fromAccount_fkey(id, name, type),
  toAccount:Account!Transfer_toAccount_fkey(id, name, type)`

export const transfersService = {
  getAll: (params: TransferQueryParams = {}) => {
    const { orderBy = 'transferDate', order = 'desc' } = params
    const ascending = order === 'asc'
    return fetchPage<Transfer>((options) => {
      let query = supabase.from('Transfer').select(TRANSFER_SELECT, options)
      if (params.fromAccountId) query = query.eq('fromAccountId', params.fromAccountId)
      if (params.toAccountId) query = query.eq('toAccountId', params.toAccountId)
      if (params.search) query = query.ilike('note', containsPattern(params.search))
      if (params.startDate) query = query.gte('transferDate', params.startDate)
      if (params.endDate) query = query.lte('transferDate', endOfDay(params.endDate))
      return query.order(orderBy, { ascending }).order('createdAt', { ascending }).order('id')
    }, params)
  },

  getById: (id: string) =>
    unwrap<Transfer>(supabase.from('Transfer').select(TRANSFER_SELECT).eq('id', id).single()),

  create: (payload: CreateTransferPayload) =>
    unwrap<Transfer>(supabase.rpc('create_transfer', { payload })),

  update: (id: string, payload: UpdateTransferPayload) =>
    unwrap<Transfer>(supabase.rpc('update_transfer', { p_id: id, payload })),

  delete: async (id: string) => {
    await unwrap(supabase.from('Transfer').delete().eq('id', id).select('id').single())
  },
}
