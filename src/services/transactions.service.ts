import type {
  CreateTransactionPayload,
  Transaction,
  TransactionQueryParams,
  UpdateTransactionPayload,
} from '@/types/transaction.types'
import { supabase } from '@/api/supabaseClient'
import { containsPattern, endOfDay, fetchPage, unwrap } from '@/api/supabaseQuery'

const TRANSACTION_SELECT = `*,
  account:Account!Transaction_account_fkey(id, name, type),
  category:Category!Transaction_category_fkey(id, name, icon, color)`

export const transactionsService = {
  getAll: (params: TransactionQueryParams = {}) => {
    const { orderBy = 'transactionDate', order = 'desc' } = params
    const ascending = order === 'asc'
    return fetchPage<Transaction>((options) => {
      let query = supabase
        .from('Transaction')
        .select(TRANSACTION_SELECT, options)
        .in('type', params.type && params.type !== 'TRANSFER' ? [params.type] : ['INCOME', 'EXPENSE'])
      if (params.accountId) query = query.eq('accountId', params.accountId)
      if (params.categoryId) query = query.eq('categoryId', params.categoryId)
      if (params.paymentMethod) query = query.eq('paymentMethod', params.paymentMethod)
      if (params.search) query = query.ilike('title', containsPattern(params.search))
      if (params.startDate) query = query.gte('transactionDate', params.startDate)
      if (params.endDate) query = query.lte('transactionDate', endOfDay(params.endDate))
      if (params.minAmount !== undefined) query = query.gte('amount', params.minAmount)
      if (params.maxAmount !== undefined) query = query.lte('amount', params.maxAmount)
      // Many rows share a date, so later pages need a fixed order within the day.
      return query.order(orderBy, { ascending }).order('createdAt', { ascending }).order('id')
    }, params)
  },

  getById: (id: string) =>
    unwrap<Transaction>(supabase.from('Transaction').select(TRANSACTION_SELECT).eq('id', id).single()),

  create: (payload: CreateTransactionPayload) =>
    unwrap<Transaction>(supabase.rpc('create_transaction', { payload })),

  createBulk: (payloads: CreateTransactionPayload[]) =>
    unwrap<{ count: number; data: Transaction[] }>(supabase.rpc('create_transactions', { payloads })),

  update: (id: string, payload: UpdateTransactionPayload) =>
    unwrap<Transaction>(supabase.rpc('update_transaction', { p_id: id, payload })),

  delete: async (id: string) => {
    await unwrap(supabase.rpc('delete_transaction', { p_id: id }))
  },
}
