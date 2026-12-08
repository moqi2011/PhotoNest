import { onBeforeUnmount, type Ref, ref, watch } from 'vue'

/** 元素的内容区尺寸，随窗口和布局变化更新。元素可以晚于组件出现（v-if）或被替换。 */
export function useElementSize(target: Ref<HTMLElement | null>) {
  const width = ref(0)
  const height = ref(0)
  const observer = new ResizeObserver(([entry]) => {
    if (!entry) return
    width.value = Math.floor(entry.contentRect.width)
    height.value = Math.floor(entry.contentRect.height)
  })

  watch(
    target,
    (el) => {
      observer.disconnect()
      if (!el) return
      width.value = el.clientWidth
      height.value = el.clientHeight
      observer.observe(el)
    },
    { immediate: true, flush: 'post' },
  )
  onBeforeUnmount(() => observer.disconnect())

  return { width, height }
}
