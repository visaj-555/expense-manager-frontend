import type { Category, CategoryQueryParams, CreateCategoryPayload, UpdateCategoryPayload } from '@/types/category.types'
import { supabase } from '@/api/supabaseClient'
import { FOREIGN_KEY_VIOLATION, containsPattern, fetchPage, unwrap } from '@/api/supabaseQuery'

const categories = () => supabase.from('CategoryWithCount')

const update = (id: string, values: UpdateCategoryPayload & { isArchived?: boolean }) =>
  unwrap<Category>(categories().update(values).eq('id', id).select().single())

export const categoriesService = {
  getAll: (params: CategoryQueryParams = {}) => {
    const { type, isArchived = false, search, orderBy = 'createdAt', order = 'asc' } = params
    return fetchPage<Category>((options) => {
      let query = categories().select('*', options).eq('isArchived', isArchived)
      if (type) query = query.eq('type', type)
      if (search) query = query.ilike('name', containsPattern(search))
      return query.order(orderBy, { ascending: order === 'asc' }).order('id')
    }, params)
  },

  getById: (id: string) => unwrap<Category>(categories().select('*').eq('id', id).single()),

  create: (payload: CreateCategoryPayload) =>
    unwrap<Category>(categories().insert(payload).select().single()),

  update: (id: string, payload: UpdateCategoryPayload) => update(id, payload),

  archive: (id: string) => update(id, { isArchived: true }),

  restore: (id: string) => update(id, { isArchived: false }),

  delete: async (id: string) => {
    await unwrap(categories().delete().eq('id', id).select('id').single(), {
      [FOREIGN_KEY_VIOLATION]: 'Category cannot be deleted because it is currently in use',
    })
  },
}
