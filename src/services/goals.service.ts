import type { CreateGoalPayload, Goal, GoalQueryParams, UpdateGoalPayload } from '@/types/goal.types'
import { supabase } from '@/api/supabaseClient'
import { fetchPage, unwrap } from '@/api/supabaseQuery'

const goals = () => supabase.from('GoalWithProgress')

const update = (id: string, values: UpdateGoalPayload & { isCompleted?: boolean }) =>
  unwrap<Goal>(goals().update(values).eq('id', id).select().single())

export const goalsService = {
  getAll: (params: GoalQueryParams = {}) => {
    const { orderBy = 'createdAt', order = 'desc' } = params
    return fetchPage<Goal>(
      (options) => goals().select('*', options).order(orderBy, { ascending: order === 'asc' }).order('id'),
      params,
    )
  },

  getById: (id: string) => unwrap<Goal>(goals().select('*').eq('id', id).single()),

  create: (payload: CreateGoalPayload) => unwrap<Goal>(goals().insert(payload).select().single()),

  update: (id: string, payload: UpdateGoalPayload) => update(id, payload),

  complete: (id: string) => update(id, { isCompleted: true }),

  delete: async (id: string) => {
    await unwrap(goals().delete().eq('id', id).select('id').single())
  },
}
