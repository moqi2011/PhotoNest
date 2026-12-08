import { onBeforeUnmount, onMounted, type Ref, ref } from 'vue'

/** 元素的内容区尺寸，随窗口和布局变化更新。 */
export function useElementSize(target: Ref<HTMLElement | null>) {
  const width = ref(0)
  const height = ref(0)
  let observer: ResizeObserver | null = null

  onMounted(() => {
    const el = target.value
    if (!el) return
    width.value = el.clientWidth
    height.value = el.clientHeight
    observer = new ResizeObserver(([entry]) => {
      if (!entry) return
      width.value = Math.floor(entry.contentRect.width)
      height.value = Math.floor(entry.contentRect.height)
    })
    observer.observe(el)
  })
  onBeforeUnmount(() => observer?.disconnect())

  return { width, height }
}
