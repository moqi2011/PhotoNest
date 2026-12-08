/**
 * 时间线多选（文档 04 第 3.4 节）。选中状态是一个 ID 集合，每次修改都返回新集合，
 * 让依赖它的 computed 重新计算。
 */

/** 后端批量接口一次最多处理的照片数（settings.BATCH_MAX_ITEMS） */
export const BATCH_LIMIT = 1000

export function toggled(selected: ReadonlySet<string>, id: string): Set<string> {
  const next = new Set(selected)
  if (!next.delete(id)) next.add(id)
  return next
}

/** 把 ids 全部加入（select=true）或全部移出选择 */
export function withAll(
  selected: ReadonlySet<string>,
  ids: Iterable<string>,
  select: boolean,
): Set<string> {
  const next = new Set(selected)
  for (const id of ids) {
    if (select) next.add(id)
    else next.delete(id)
  }
  return next
}

/**
 * Shift 点选：order 是时间线上的顺序，返回 from 与 to 之间（含两端）的照片。
 * 任何一个不在 order 中时只返回 to。
 */
export function rangeIds(order: readonly string[], from: string, to: string): string[] {
  const a = order.indexOf(from)
  const b = order.indexOf(to)
  if (a < 0 || b < 0) return [to]
  return order.slice(Math.min(a, b), Math.max(a, b) + 1)
}

/** 某一组是否全部已选（空组视为未选） */
export function allSelected(selected: ReadonlySet<string>, ids: readonly string[]): boolean {
  return ids.length > 0 && ids.every((id) => selected.has(id))
}

/** 按后端批量接口的上限分批 */
export function chunks<T>(items: readonly T[], size = BATCH_LIMIT): T[][] {
  const result: T[][] = []
  for (let i = 0; i < items.length; i += size) result.push(items.slice(i, i + size))
  return result
}
