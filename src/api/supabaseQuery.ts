import type { PaginatedResponse } from '@/types/api.types'

interface QueryError {
  message: string
  code?: string
}

interface QueryResult {
  data: unknown
  error: QueryError | null
  count?: number | null
}

interface PageQuery extends PromiseLike<QueryResult> {
  range(from: number, to: number): PromiseLike<QueryResult>
}

interface CountOptions {
  count: 'exact'
  head?: boolean
}

type ErrorMessages = Record<string, string>

const NOT_FOUND = 'PGRST116'
const PAGE_OUT_OF_RANGE = 'PGRST103'
export const FOREIGN_KEY_VIOLATION = '23503'
const CHECK_VIOLATION = '23514'

const DEFAULT_MESSAGES: ErrorMessages = {
  [NOT_FOUND]: 'This item no longer exists',
  [FOREIGN_KEY_VIOLATION]: 'This item is still in use',
  [CHECK_VIOLATION]: 'Some values are not allowed. Check the amount and try again.',
}

function toError(error: QueryError, messages?: ErrorMessages): Error {
  const code = error.code ?? ''
  return new Error(messages?.[code] ?? DEFAULT_MESSAGES[code] ?? error.message)
}

/** Resolves to the data, or throws an Error with a readable message. */
export async function unwrap<T>(query: PromiseLike<QueryResult>, messages?: ErrorMessages): Promise<T> {
  const { data, error } = await query
  if (error) throw toError(error, messages)
  return data as T
}

/** Runs a list query for one page and adds the pagination meta the UI expects. */
export async function fetchPage<T>(
  buildQuery: (options: CountOptions) => PageQuery,
  { page = 1, limit = 10 }: { page?: number; limit?: number } = {},
): Promise<PaginatedResponse<T>> {
  const from = (page - 1) * limit
  let result = await buildQuery({ count: 'exact' }).range(from, from + limit - 1)

  // Asking past the last page is an error in Supabase. Return an empty page with the real total.
  if (result.error?.code === PAGE_OUT_OF_RANGE) {
    result = await buildQuery({ count: 'exact', head: true })
  }
  if (result.error) throw toError(result.error)

  const total = result.count ?? 0
  const totalPages = Math.ceil(total / limit)
  return {
    data: (result.data ?? []) as T[],
    meta: { page, limit, total, totalPages, hasNextPage: page < totalPages, hasPreviousPage: page > 1 },
  }
}

/** Case-insensitive "contains" pattern with the user's own wildcards escaped. */
export const containsPattern = (search: string) => `%${search.replace(/[\\%_]/g, '\\$&')}%`

/** Stored dates are UTC midnight, so a day filter covers that whole UTC day. */
export const endOfDay = (date: string) => `${date.slice(0, 10)}T23:59:59.999Z`
