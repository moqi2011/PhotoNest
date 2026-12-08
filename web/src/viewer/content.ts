/**
 * PhotoSwipe 自定义内容：Live Photo、视频、占位。
 * PhotoSwipe 的界面不是 Vue 组件，这里直接创建 DOM 元素。
 */
import type PhotoSwipe from 'photoswipe'
import type { PhotoSwipeEventsMap } from 'photoswipe'

import { downloadUrl, type ViewerSlide } from './slides'

export interface ViewerText {
  loading: string
  processing: string
  videoUnsupported: string
  download: string
}

/** 按住多久算长按（播放 Live Photo） */
const LONG_PRESS_MS = 300
/** 按住期间移动超过这个距离就是拖动，不是长按 */
const LONG_PRESS_SLOP = 10
/** 视频底部控制条的高度：在这里按下时交给浏览器，不当作翻页手势 */
const VIDEO_CONTROLS_HEIGHT = 64

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  className: string,
  attrs: Record<string, string> = {},
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag)
  node.className = className
  for (const [name, value] of Object.entries(attrs)) node.setAttribute(name, value)
  return node
}

/** photoswipe 没有从入口导出 Content 类 */
type Content = PhotoSwipeEventsMap['contentLoad']['content']

function slideOf(content: Content): ViewerSlide {
  return content.data as ViewerSlide
}

// ---- Live Photo ----------------------------------------------------------------

export function liveVideo(root: Element | null | undefined): HTMLVideoElement | null {
  return root?.querySelector<HTMLVideoElement>('video.pv-live__video') ?? null
}

/** 从头播放一次 Live Photo；按住播放时可以带声音 */
export function playLive(video: HTMLVideoElement, withSound = false): void {
  video.muted = !withSound
  video.currentTime = 0
  video.parentElement?.classList.add('pv-live--playing')
  video.play().catch(() => {
    // 没有用户手势时浏览器不允许带声音播放，改为静音
    if (!video.muted) {
      video.muted = true
      void video.play().catch(() => undefined)
    }
  })
}

export function stopLive(video: HTMLVideoElement): void {
  video.pause()
  video.parentElement?.classList.remove('pv-live--playing')
}

function createLive(slide: ViewerSlide): HTMLDivElement {
  const root = el('div', 'pswp__content pv-live')
  const img = el('img', 'pv-live__img', { src: slide.src ?? '', alt: '', draggable: 'false' })
  // preload="none"：只在播放时下载视频
  const video = el('video', 'pv-live__video', { playsinline: '', preload: 'none' })
  video.src = slide.videoSrc ?? ''
  video.muted = true
  video.addEventListener('ended', () => stopLive(video))
  // 手机上长按图片不要弹出“存储图像”菜单
  root.addEventListener('contextmenu', (event) => event.preventDefault())
  root.append(img, video)
  return root
}

// ---- 视频 ----------------------------------------------------------------------

export function slideVideo(root: Element | null | undefined): HTMLVideoElement | null {
  return root?.querySelector<HTMLVideoElement>('video.pv-video__video') ?? null
}

function createVideo(slide: ViewerSlide, text: ViewerText): HTMLDivElement {
  const root = el('div', 'pswp__content pv-video')
  const video = el('video', 'pv-video__video', {
    controls: '',
    playsinline: '',
    preload: 'metadata',
  })
  if (slide.poster) video.poster = slide.poster
  video.src = slide.videoSrc ?? ''

  const unsupported = (): void => {
    if (root.classList.contains('pv-video--unsupported')) return
    root.classList.add('pv-video--unsupported')
    video.removeAttribute('src')
    video.load()
    const message = el('div', 'pv-message')
    const p = el('p', '')
    p.textContent = text.videoUnsupported
    const link = el('a', 'pv-button', { href: downloadUrl(slide.assetId ?? ''), download: '' })
    link.textContent = text.download
    message.append(p, link)
    root.append(message)
  }
  video.addEventListener('error', unsupported)
  // 浏览器不支持视频编码（例如 HEVC）但支持音频时，不报错而是只放声音、没有画面
  video.addEventListener('loadedmetadata', () => {
    if (video.videoWidth === 0) unsupported()
  })
  root.append(video)
  return root
}

// ---- 占位 ----------------------------------------------------------------------

function createMessage(message: string, spinner: boolean): HTMLDivElement {
  const root = el('div', 'pswp__content pv-message')
  if (spinner) root.append(el('div', 'pv-spinner'))
  const p = el('p', '')
  p.textContent = message
  root.append(p)
  return root
}

// ---- 接入 PhotoSwipe ----------------------------------------------------------

/**
 * 注册自定义内容与交互：
 * - Live Photo：悬停在 LIVE 标记上播放（见 viewer.ts 的工具栏），触屏上按住图片播放；
 * - 视频：切换到这一张时自动播放，离开时暂停；
 * - 只有当前这一张在播放。
 */
export function installContent(pswp: PhotoSwipe, text: ViewerText): void {
  pswp.on('contentLoad', (event) => {
    const { content } = event
    const slide = slideOf(content)
    let element: HTMLDivElement | null = null
    if (slide.type === 'live') element = createLive(slide)
    else if (slide.type === 'video') element = createVideo(slide, text)
    else if (slide.type === 'loading') element = createMessage(text.loading, true)
    else if (slide.type === 'pending') element = createMessage(text.processing, false)
    if (!element) return
    event.preventDefault()
    content.element = element
  })

  // Live Photo 与图片一样可以缩放（容器随缩放改变大小，图片和视频都填满容器）
  pswp.addFilter('isContentZoomable', (zoomable, content) =>
    slideOf(content).type === 'live' ? true : zoomable,
  )

  pswp.on('contentDeactivate', ({ content }) => {
    const video = slideVideo(content.element)
    if (video) video.pause()
    const live = liveVideo(content.element)
    if (live) stopLive(live)
  })

  pswp.on('contentActivate', ({ content }) => {
    const video = slideVideo(content.element)
    if (video && !video.closest('.pv-video--unsupported')) {
      void video.play().catch(() => undefined)
    }
  })

  // 视频控制条上的按下交给浏览器，不当作拖动、翻页
  pswp.on('pointerDown', (event) => {
    const target = event.originalEvent.target
    if (!(target instanceof HTMLVideoElement) || !target.classList.contains('pv-video__video'))
      return
    const rect = target.getBoundingClientRect()
    if (event.originalEvent.clientY > rect.bottom - VIDEO_CONTROLS_HEIGHT) event.preventDefault()
  })

  installLongPress(pswp)
}

/** 触屏（以及鼠标）按住 Live Photo 播放，松开停止；按住后松开不触发缩放、切换工具栏 */
function installLongPress(pswp: PhotoSwipe): void {
  let timer: ReturnType<typeof setTimeout> | undefined
  let start: { x: number; y: number } | null = null
  let playing: HTMLVideoElement | null = null
  let suppressClick = false

  const cancel = (): void => {
    clearTimeout(timer)
    timer = undefined
    start = null
  }
  const release = (): void => {
    cancel()
    if (playing) {
      stopLive(playing)
      playing = null
      suppressClick = true
      // 松开后浏览器紧接着派发 click；之后的点击恢复正常
      setTimeout(() => (suppressClick = false), 400)
    }
  }

  pswp.on('pointerDown', ({ originalEvent }) => {
    const video = liveVideo(pswp.currSlide?.content.element)
    if (!video || !(originalEvent.target instanceof Node)) return
    if (!video.parentElement?.contains(originalEvent.target)) return
    start = { x: originalEvent.clientX, y: originalEvent.clientY }
    timer = setTimeout(() => {
      playing = video
      playLive(video, true)
    }, LONG_PRESS_MS)
  })
  pswp.on('pointerMove', ({ originalEvent }) => {
    if (!start || playing) return
    const dx = originalEvent.clientX - start.x
    const dy = originalEvent.clientY - start.y
    if (Math.hypot(dx, dy) > LONG_PRESS_SLOP) cancel()
  })
  pswp.on('pointerUp', release)
  pswp.on('change', release)

  for (const action of ['imageClickAction', 'tapAction', 'doubleTapAction'] as const) {
    pswp.on(action, (event) => {
      if (suppressClick) event.preventDefault()
    })
  }
}
