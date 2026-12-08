/** 照片多选：点选、Shift 连选、Esc 取消（时间线与相册页共用）。 */
import { computed, onBeforeUnmount, onMounted, shallowRef } from 'vue'

import { rangeIds, toggled, withAll } from '@/timeline/selection'

export interface SelectionOptions {
  /** 当前页面上照片的顺序 */
  order: () => readonly string[]
  /** Shift 连选前调用，例如时间线先加载中间的月份 */
  beforeRange?: (fromId: string, toId: string) => Promise<void>
  /** 返回 true 时 Esc 不取消选择（查看器、对话框打开时由它们处理 Esc） */
  escapeBlocked?: () => boolean
}

export function useSelection(options: SelectionOptions) {
  const selected = shallowRef(new Set<string>())
  const selecting = computed(() => selected.value.size > 0)
  /** 上次点选的照片，Shift 点选时从它选到当前这张 */
  let anchorId: string | null = null

  function clear(): void {
    selected.value = new Set()
    anchorId = null
  }

  async function select(id: string, range: boolean): Promise<void> {
    const anchor = anchorId
    anchorId = id
    if (!range || !anchor || anchor === id) {
      selected.value = toggled(selected.value, id)
      return
    }
    await options.beforeRange?.(anchor, id)
    selected.value = withAll(selected.value, rangeIds(options.order(), anchor, id), true)
  }

  function setAll(ids: readonly string[], select: boolean): void {
    selected.value = withAll(selected.value, ids, select)
  }

  /** 选中的照片按页面上的顺序（下载的 zip 里也是这个顺序） */
  function ids(): string[] {
    const ordered = options.order().filter((id) => selected.value.has(id))
    const listed = new Set(ordered)
    return [...ordered, ...[...selected.value].filter((id) => !listed.has(id))]
  }

  function onKeydown(event: KeyboardEvent): void {
    if (event.key !== 'Escape' || !selecting.value || options.escapeBlocked?.()) return
    clear()
  }

  onMounted(() => window.addEventListener('keydown', onKeydown))
  onBeforeUnmount(() => window.removeEventListener('keydown', onKeydown))

  return { selected, selecting, clear, select, setAll, ids }
}
