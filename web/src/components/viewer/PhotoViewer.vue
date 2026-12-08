<script setup lang="ts">
/**
 * 大图查看（W-3）：PhotoSwipe 5，缩放、键盘左右切换；Live Photo 悬停/按住播放；视频播放。
 *
 * 在整个图库上翻页：序号由按月统计算出（viewer/sequence.ts），翻到没加载的月份时
 * 先显示占位并请父组件加载，加载后刷新那几张。打开哪一张由父组件通过 assetId 控制（来自 URL）。
 */
import 'photoswipe/style.css'

import PhotoSwipe from 'photoswipe'
import { darkTheme, NConfigProvider, useMessage } from 'naive-ui'
import { computed, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { useI18n } from 'vue-i18n'

import { api, ApiError, unwrap } from '@/api/client'
import type { AssetDetail, AssetListItem } from '@/api/types'
import AssetInfoPanel from '@/components/viewer/AssetInfoPanel.vue'
import type { Month } from '@/timeline/model'
import { installContent, liveVideo, playLive, stopLive } from '@/viewer/content'
import { buildSequence, findAsset, locate, monthKeyOf } from '@/viewer/sequence'
import { downloadUrl, slideFor, type ViewerSlide } from '@/viewer/slides'

const props = defineProps<{
  months: Month[]
  /** 已加载月份的照片（与时间线共用） */
  assets: ReadonlyMap<string, AssetListItem[]>
  /** 要显示的照片；null 表示关闭 */
  assetId: string | null
}>()

const emit = defineEmits<{
  /** 需要这个月的照片 */
  loadMonth: [key: string]
  /** 翻到了另一张 */
  change: [id: string]
  /** 用户关闭了查看器（按 Esc、点关闭、下滑），参数为最后看的那张 */
  close: [id: string | null]
  /** 在详情侧栏里改了照片（收藏、备注） */
  updated: [asset: AssetDetail]
}>()

const { t } = useI18n()
const message = useMessage()

const sequence = computed(() => buildSequence(props.months))
const pswp = shallowRef<PhotoSwipe | null>(null)
/** 以占位显示、等月份加载后需要刷新的序号 */
const waiting = new Set<number>()
/** 由 assetId 变为 null 引起的关闭（浏览器后退），不再通知父组件 */
let closingFromProps = false

// ---- 详情侧栏 ----------------------------------------------------------------
// 渲染在 PhotoSwipe 的根元素里：PhotoSwipe 会把焦点限制在根元素内，侧栏的输入框才能获得焦点

const INFO_WIDTH = 360
/** 窄于这个宽度时侧栏盖住整个屏幕，不缩小照片区域 */
const INFO_SIDE_BY_SIDE_MIN = 768
const INFO_STORAGE_KEY = 'photonest.viewer.info'

const infoOpen = ref(localStorage.getItem(INFO_STORAGE_KEY) === '1')
const infoHost = shallowRef<HTMLElement | null>(null)
/** 当前这一张（响应式，侧栏用） */
const current = ref<string | null>(null)

function sideBySide(): boolean {
  return window.innerWidth >= INFO_SIDE_BY_SIDE_MIN
}

function toggleInfo(): void {
  infoOpen.value = !infoOpen.value
}

watch(infoOpen, (open) => {
  localStorage.setItem(INFO_STORAGE_KEY, open ? '1' : '0')
  applyInfoLayout()
})

function applyInfoLayout(): void {
  const instance = pswp.value
  if (!instance?.element) return
  instance.element.classList.toggle('pv-info-open', infoOpen.value)
  instance.element.style.setProperty('--pv-info-width', sideBySide() ? `${INFO_WIDTH}px` : '100%')
  // 打开动画进行中时重新计算布局会打断动画，PhotoSwipe 就一直停在“正在打开”：
  // 不响应键盘、不能关闭。等动画结束再算（初始布局已经由 getViewportSizeFn 考虑了侧栏）
  if (instance.opener.isOpen) instance.updateSize(true)
  else instance.on('openingAnimationEnd', () => instance.updateSize(true))
}

function isEditable(target: EventTarget | null): boolean {
  return (
    target instanceof HTMLElement &&
    (target.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT'].includes(target.tagName))
  )
}

function assetAt(index: number): AssetListItem | undefined {
  const located = locate(sequence.value, index)
  if (!located) return undefined
  const assets = props.assets.get(located.month.key)
  if (!assets) {
    emit('loadMonth', located.month.key)
    return undefined
  }
  return assets[located.offset]
}

function currentId(): string | null {
  const slide = pswp.value?.currSlide?.data as ViewerSlide | undefined
  return slide?.assetId ?? null
}

function syncCurrent(): void {
  current.value = currentId()
}

/** 查看器外照片的序号：先在已加载的月份里找，找不到就查这张照片属于哪个月，加载那个月 */
async function resolveIndex(id: string): Promise<number | null> {
  const found = findAsset(sequence.value, props.assets, id)
  if (found !== null) return found
  let detail
  try {
    detail = await unwrap(api.GET('/api/v1/assets/{id}', { params: { path: { id } } }))
  } catch (error) {
    if (error instanceof ApiError && error.status === 404) return null
    throw error
  }
  const key = monthKeyOf(detail.local_date)
  if (!props.assets.has(key)) {
    emit('loadMonth', key)
    await new Promise<void>((resolve) => {
      const stop = watch(
        () => props.assets.has(key),
        (has) => {
          if (has) {
            stop()
            resolve()
          }
        },
      )
    })
  }
  return findAsset(sequence.value, props.assets, id)
}

let opening: string | null = null

async function open(id: string): Promise<void> {
  if (opening === id) return
  opening = id
  try {
    const index = await resolveIndex(id)
    if (props.assetId !== id) return // 等待期间已经关闭或换了一张
    if (index === null) {
      message.warning(t('viewer.notFound'))
      emit('close', null)
      return
    }
    create(index)
  } catch {
    message.error(t('viewer.loadFailed'))
    emit('close', null)
  } finally {
    opening = null
  }
}

function create(index: number): void {
  const instance = new PhotoSwipe({
    index,
    loop: false,
    bgOpacity: 1,
    showHideAnimationType: 'zoom',
    preload: [1, 2],
    wheelToZoom: true,
    closeOnVerticalDrag: true,
    imageClickAction: 'zoom-or-close',
    tapAction: 'toggle-controls',
    // 时间线下面的元素在打开前有焦点（点击的缩略图），关闭后回到它
    returnFocus: true,
    closeTitle: t('viewer.close'),
    zoomTitle: t('viewer.zoom'),
    arrowPrevTitle: t('viewer.prev'),
    arrowNextTitle: t('viewer.next'),
    errorMsg: t('viewer.imageFailed'),
    indexIndicatorSep: ' / ',
    // 详情侧栏打开时，照片只占侧栏左边的区域
    getViewportSizeFn: () => ({
      x: window.innerWidth - (infoOpen.value && sideBySide() ? INFO_WIDTH : 0),
      y: window.innerHeight,
    }),
  })

  instance.addFilter('numItems', () => sequence.value.total)
  instance.addFilter('itemData', (_data, i) => {
    const slide = slideFor(assetAt(i))
    if (slide.type === 'loading') waiting.add(i)
    return slide
  })
  // 缩略图在时间线中可见时，从缩略图放大打开、缩小回缩略图；否则淡入淡出
  instance.addFilter('thumbEl', (_el, data) => {
    const id = (data as ViewerSlide).assetId
    const tile = id ? document.querySelector<HTMLElement>(`.tile[data-asset-id="${id}"]`) : null
    const rect = tile?.getBoundingClientRect()
    const visible = rect && rect.bottom > 0 && rect.top < window.innerHeight && rect.width > 0
    // 类型声明要求返回元素，实际上返回 undefined 即为淡入淡出
    return (visible ? tile : undefined) as HTMLElement
  })
  // 所有幻灯片都用缩略图作占位（默认只有第一张），翻页时不会先看到空白
  instance.addFilter('placeholderSrc', (src, content) => content.data.msrc || src)

  installContent(instance, {
    loading: t('viewer.loading'),
    processing: t('viewer.processing'),
    videoUnsupported: t('viewer.videoUnsupported'),
    download: t('viewer.download'),
  })
  registerToolbar(instance)

  instance.on('change', () => {
    syncCurrent()
    const id = currentId()
    if (id) emit('change', id)
  })
  // 侧栏里的输入框中按键是打字，不是翻页、关闭；I 键开关侧栏
  instance.on('keydown', (event) => {
    const e = event.originalEvent
    if (isEditable(e.target)) {
      event.preventDefault()
      if (e.key === 'Escape') (e.target as HTMLElement).blur()
      return
    }
    if (e.key.toLowerCase() === 'i' && !e.ctrlKey && !e.metaKey && !e.altKey) {
      event.preventDefault()
      toggleInfo()
    }
  })
  // 打开动画结束后 PhotoSwipe 才开始响应键盘；端到端测试据此等待
  instance.on('openingAnimationEnd', () => instance.element?.setAttribute('data-opened', ''))
  instance.on('afterInit', () => {
    const host = document.createElement('div')
    host.className = 'pv-info-host'
    instance.element?.append(host)
    infoHost.value = host
    syncCurrent()
    applyInfoLayout()
  })
  // 窗口在宽屏与窄屏之间变化时，侧栏在并排与全屏覆盖之间切换
  instance.on('resize', () => {
    instance.element?.style.setProperty(
      '--pv-info-width',
      sideBySide() ? `${INFO_WIDTH}px` : '100%',
    )
  })
  instance.on('close', () => {
    if (!closingFromProps) emit('close', currentId())
  })
  instance.on('destroy', () => {
    infoHost.value = null
    current.value = null
    pswp.value = null
    waiting.clear()
    closingFromProps = false
  })

  pswp.value = instance
  instance.init()
}

/** 工具栏：Live Photo 标记（悬停播放）、下载原文件 */
function registerToolbar(instance: PhotoSwipe): void {
  instance.on('uiRegister', () => {
    instance.ui?.registerElement({
      name: 'live',
      order: 5,
      isButton: true,
      appendTo: 'bar',
      title: t('viewer.playLive'),
      html: '<span class="pv-live-badge">LIVE</span>',
      onInit: (el, ps) => {
        el.dataset.test = 'viewer-live'
        const video = (): HTMLVideoElement | null => liveVideo(ps.currSlide?.content.element)
        const update = (): void => {
          el.style.display = video() ? '' : 'none'
        }
        ps.on('change', update)
        ps.on('contentAppend', update)
        update()
        el.addEventListener('pointerenter', () => {
          const v = video()
          if (v) playLive(v)
        })
        el.addEventListener('pointerleave', () => {
          const v = video()
          if (v) stopLive(v)
        })
        el.addEventListener('click', () => {
          const v = video()
          if (v) playLive(v, true)
        })
      },
    })
    instance.ui?.registerElement({
      name: 'info',
      order: 9,
      isButton: true,
      appendTo: 'bar',
      title: t('viewer.info'),
      html: {
        isCustomSVG: true,
        inner:
          '<circle class="pv-icn-line" cx="16" cy="16" r="9.5"/><path class="pv-icn-line" d="M16 15v6"/><circle cx="16" cy="11.2" r="1.6" class="pv-icn-dot"/>',
      },
      onClick: () => toggleInfo(),
      onInit: (el, ps) => {
        el.dataset.test = 'viewer-info'
        const update = (): void => el.setAttribute('aria-pressed', String(infoOpen.value))
        // 在组件 setup 之外创建的 watch 不会随组件停止，查看器关闭时手动停止
        ps.on('destroy', watch(infoOpen, update))
        update()
      },
    })
    instance.ui?.registerElement({
      name: 'download',
      order: 8,
      isButton: true,
      tagName: 'a',
      appendTo: 'bar',
      title: t('viewer.download'),
      html: {
        isCustomSVG: true,
        inner: '<path class="pv-icn-line" d="M16 6v14m0 0-6-6m6 6 6-6M8 24h16"/>',
      },
      onInit: (el, ps) => {
        el.setAttribute('download', '')
        el.dataset.test = 'viewer-download'
        const update = (): void => {
          const id = (ps.currSlide?.data as ViewerSlide | undefined)?.assetId
          if (id) el.setAttribute('href', downloadUrl(id))
          else el.removeAttribute('href')
        }
        ps.on('change', update)
        update()
      },
    })
  })
}

// 月份加载后刷新以占位显示的那几张
watch(
  () => props.assets,
  () => {
    const instance = pswp.value
    if (!instance || waiting.size === 0) return
    for (const index of [...waiting]) {
      const located = locate(sequence.value, index)
      if (located && props.assets.has(located.month.key)) {
        waiting.delete(index)
        instance.refreshSlideContent(index)
        // 当前这一张原来是占位：现在知道是哪张照片了，同步到地址栏
        if (index === instance.currIndex) {
          syncCurrent()
          const id = currentId()
          if (id) emit('change', id)
        }
      }
    }
  },
)

watch(
  () => [props.assetId, props.months.length] as const,
  ([id, monthCount]) => {
    const instance = pswp.value
    if (!id) {
      // 浏览器后退：关闭
      if (instance && !instance.isDestroying) {
        closingFromProps = true
        // 打开动画进行中时 PhotoSwipe 会忽略 close()（例如刚打开就按了后退），等动画结束再关
        if (instance.opener.isOpen) instance.close()
        else instance.on('openingAnimationEnd', () => instance.close())
      }
      return
    }
    if (monthCount === 0) return // 按月统计还没取到
    if (!instance) {
      void open(id)
      return
    }
    if (currentId() !== id) {
      // 浏览器前进/后退到另一张
      const index = findAsset(sequence.value, props.assets, id)
      if (index !== null) instance.goTo(index)
    }
  },
  { immediate: true },
)

onBeforeUnmount(() => pswp.value?.destroy())
</script>

<template>
  <!-- PhotoSwipe 自己把界面加到 body 上；详情侧栏放进它的根元素 -->
  <span hidden />
  <Teleport v-if="infoHost && infoOpen && current" :to="infoHost">
    <NConfigProvider :theme="darkTheme" abstract>
      <AssetInfoPanel
        :asset-id="current"
        @close="infoOpen = false"
        @updated="emit('updated', $event)"
      />
    </NConfigProvider>
  </Teleport>
</template>

<style>
/* PhotoSwipe 的元素在 body 下，不能用 scoped 样式 */
.pswp .pv-live,
.pswp .pv-video {
  position: absolute;
  top: 0;
  left: 0;
  user-select: none;
  -webkit-touch-callout: none;
}

.pswp .pv-live__img,
.pswp .pv-live__video,
.pswp .pv-video__video {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  object-fit: contain;
}

.pswp .pv-live__video {
  opacity: 0;
  transition: opacity 0.15s;
  pointer-events: none;
}

.pswp .pv-live--playing .pv-live__video {
  opacity: 1;
}

.pswp .pv-video--unsupported .pv-video__video {
  display: none;
}

.pswp .pv-message {
  position: absolute;
  inset: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 1rem;
  padding: 1rem;
  color: rgb(255 255 255 / 80%);
  text-align: center;
  font-size: 0.95rem;
}

.pswp .pv-button {
  padding: 0.4rem 1rem;
  border: 1px solid rgb(255 255 255 / 50%);
  border-radius: 0.375rem;
  color: #fff;
  text-decoration: none;
}

.pswp .pv-spinner {
  width: 28px;
  height: 28px;
  border: 3px solid rgb(255 255 255 / 25%);
  border-top-color: #fff;
  border-radius: 50%;
  animation: pv-spin 0.8s linear infinite;
}

@keyframes pv-spin {
  to {
    transform: rotate(360deg);
  }
}

.pswp .pv-live-badge {
  display: inline-block;
  margin-top: 16px;
  padding: 0 6px;
  border: 1px solid currentColor;
  border-radius: 4px;
  font-size: 11px;
  font-weight: 600;
  line-height: 18px;
  letter-spacing: 0.05em;
}

/* PhotoSwipe 的图标用 SVG fill 着色，文字标记要自己设颜色 */
.pswp__button--live {
  color: var(--pswp-icon-color);
}

/* 线条图标：PhotoSwipe 把 .pswp__icn 的 color 设为深色（给描边阴影用），不能用 currentColor */
.pswp .pv-icn-dot {
  fill: var(--pswp-icon-color);
}

/* 侧栏打开时，工具栏与“下一张”按钮让出侧栏的位置（窄屏时侧栏盖住全部，无所谓） */
.pswp.pv-info-open .pswp__top-bar {
  width: calc(100% - var(--pv-info-width));
}

.pswp.pv-info-open .pswp__button--arrow--next {
  right: var(--pv-info-width);
}

.pswp .pv-icn-line {
  fill: none;
  stroke: var(--pswp-icon-color);
  stroke-width: 3;
  stroke-linecap: round;
  stroke-linejoin: round;
}

.pswp__button--live {
  width: auto;
  margin-left: 8px;
  padding: 0 10px;
  text-shadow: 0 0 2px var(--pswp-icon-color-secondary);
}

.pswp__button--download {
  /* 只有 PhotoSwipe 的 SVG 按钮内边距，链接要自己居中 */
  display: flex;
  align-items: center;
  justify-content: center;
}
</style>
