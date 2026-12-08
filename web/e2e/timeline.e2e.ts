import { expect, type Page, test } from '@playwright/test'

import { SCREENSHOT_DIR } from './env'

interface Bucket {
  date: string
  count: number
}

const monthFormat = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric',
  month: 'long',
  timeZone: 'UTC',
})

/** 与界面一致的月份标题，如 2026年10月 */
function monthTitle(date: string): string {
  const [y, m] = date.split('-').map(Number) as [number, number]
  return monthFormat.format(new Date(Date.UTC(y, m - 1, 1)))
}

/** 演示数据的月份（从新到旧），用接口取，避免在测试里写死 */
async function months(page: Page): Promise<Bucket[]> {
  const response = await page.request.get('/api/v1/assets/buckets')
  expect(response.ok()).toBe(true)
  const { buckets } = (await response.json()) as { buckets: Bucket[] }
  expect(buckets.length).toBeGreaterThan(5)
  return buckets
}

function monthHeading(page: Page, date: string) {
  return page.getByRole('heading', { level: 2, name: monthTitle(date), exact: true })
}

/** 视口里的缩略图都已加载（naturalWidth > 0），没有残留的占位 */
async function expectViewportLoaded(page: Page): Promise<void> {
  await expect
    .poll(
      () =>
        page.evaluate(() => {
          const scroller = document.querySelector<HTMLElement>('[data-test="timeline"]')!
          const view = scroller.getBoundingClientRect()
          const inView = (el: Element) => {
            const r = el.getBoundingClientRect()
            return r.bottom > view.top && r.top < view.bottom
          }
          const images = [...document.querySelectorAll<HTMLImageElement>('.tile img')].filter(
            inView,
          )
          const placeholders = [...document.querySelectorAll('.placeholder')].filter(inView)
          return {
            images: images.length,
            loaded: images.filter((img) => img.complete && img.naturalWidth > 0).length,
            placeholders: placeholders.length,
          }
        }),
      { timeout: 15_000 },
    )
    .toEqual(expect.objectContaining({ placeholders: 0, images: expect.any(Number) }))
  const { images, loaded } = await page.evaluate(() => {
    const all = [...document.querySelectorAll<HTMLImageElement>('.tile img')]
    return { images: all.length, loaded: all.filter((i) => i.naturalWidth > 0).length }
  })
  expect(images).toBeGreaterThan(0)
  expect(loaded).toBe(images)
}

async function scrollBy(page: Page, dy: number): Promise<void> {
  await page.getByTestId('timeline').evaluate((el, delta) => el.scrollBy(0, delta), dy)
}

/** 点时间轴上的某个位置（0 = 顶部，1 = 底部） */
async function clickScrubber(page: Page, fraction: number): Promise<void> {
  const scrubber = page.getByTestId('scrubber')
  await expect(scrubber).toBeVisible()
  const box = (await scrubber.boundingBox())!
  await page.mouse.click(box.x + box.width / 2, box.y + box.height * fraction)
}

test('打开时显示最新的月份，缩略图经 Nginx 签名 URL 加载', async ({ page }, testInfo) => {
  const buckets = await months(page)
  const thumbs: number[] = []
  page.on('response', (response) => {
    if (new URL(response.url()).pathname.startsWith('/m/d/')) thumbs.push(response.status())
  })

  await page.goto('/')
  await expect(monthHeading(page, buckets[0]!.date)).toBeVisible()
  await expectViewportLoaded(page)
  expect(thumbs.length).toBeGreaterThan(0)
  expect(thumbs.every((status) => status === 200)).toBe(true)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-timeline-top.png` })
})

test('向下滚动时按月加载', async ({ page }, testInfo) => {
  const buckets = await months(page)
  const monthRequests = new Set<string>()
  page.on('request', (request) => {
    const url = new URL(request.url())
    if (url.pathname === '/api/v1/assets') monthRequests.add(url.searchParams.get('from') ?? '')
  })

  await page.goto('/')
  await expect(monthHeading(page, buckets[0]!.date)).toBeVisible()
  const initial = monthRequests.size
  // 只加载了视口附近的月份
  expect(initial).toBeLessThan(buckets.length)

  for (let i = 0; i < 6; i++) {
    await scrollBy(page, 800)
    await page.waitForTimeout(300)
  }
  await expectViewportLoaded(page)
  expect(monthRequests.size).toBeGreaterThan(initial)
  await page.screenshot({
    path: `${SCREENSHOT_DIR}/${testInfo.project.name}-timeline-scrolled.png`,
  })
})

test('点击时间轴底部跳到最早的月份', async ({ page }, testInfo) => {
  const buckets = await months(page)
  await page.goto('/')
  await expect(monthHeading(page, buckets[0]!.date)).toBeVisible()

  await clickScrubber(page, 0.999)
  await expect(monthHeading(page, buckets.at(-1)!.date)).toBeInViewport()
  await expectViewportLoaded(page)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-timeline-oldest.png` })
})

test('上方的月份加载完成后，视口内容不跳动', async ({ page }, testInfo) => {
  const buckets = await months(page)

  // 先扣住所有按月加载的请求，由测试决定放行的时机
  const held: { from: string; release: () => Promise<void> }[] = []
  let openUntil: string | null = null // 放行 from <= openUntil 的月份（更早的月份）
  let openAll = false
  await page.route('**/api/v1/assets?*', async (route) => {
    const from = new URL(route.request().url()).searchParams.get('from') ?? ''
    if (openAll || (openUntil !== null && from <= openUntil)) return route.continue()
    held.push({ from, release: () => route.continue() })
  })

  await page.goto('/')
  await expect(page.getByTestId('timeline')).toBeVisible()
  // 跳到中间：视口顶部所在的月份及更早的月份放行，上方（更新）的月份先不加载
  await clickScrubber(page, 0.5)
  const timeline = page.getByTestId('timeline')
  const target = await timeline.evaluate((scroller) => {
    const top = scroller.getBoundingClientRect().top
    const headings = [...scroller.querySelectorAll('h2')].filter(
      (h) => h.getBoundingClientRect().bottom <= top + 1,
    )
    // 视口顶部所在的月份：顶部以上最后一个月标题（视口正好从月标题开始时取它本身）
    const first = [...scroller.querySelectorAll('h2')].find(
      (h) => h.getBoundingClientRect().top >= top - 1,
    )
    return (headings.at(-1) ?? first)!.textContent!.trim()
  })
  const targetMonth = buckets.find((b) => monthTitle(b.date) === target)!
  expect(targetMonth).toBeDefined()
  openUntil = targetMonth.date
  const older = held.filter((r) => r.from <= targetMonth.date)
  held.splice(0, held.length, ...held.filter((r) => r.from > targetMonth.date))
  for (const request of older) await request.release()
  await expectViewportLoaded(page)

  // 上方的月份进入虚拟滚动的预渲染范围才会请求。窄屏上一个月就能占满这个范围，
  // 所以一点点往上滚，直到有更新的月份在等待加载（它还在视口上方，看不到）
  for (let i = 0; i < 40 && held.length === 0; i++) {
    await scrollBy(page, -120)
    await page.waitForTimeout(250)
  }
  expect(held.length).toBeGreaterThan(0)

  // 记下视口里第一张照片的位置
  const anchor = await timeline.evaluate((scroller) => {
    const top = scroller.getBoundingClientRect().top
    const tile = [...scroller.querySelectorAll<HTMLElement>('.tile')].find(
      (el) => el.getBoundingClientRect().top >= top,
    )!
    return {
      id: tile.dataset.assetId!,
      offset: tile.getBoundingClientRect().top - top,
      scrollTop: scroller.scrollTop,
      // 视口里不应有未加载的占位：等待加载的月份在视口上方
      placeholders: [...scroller.querySelectorAll('.placeholder')].filter(
        (el) => el.getBoundingClientRect().bottom > top,
      ).length,
    }
  })
  expect(anchor.placeholders).toBe(0)

  // 放行上方的月份：它们从估算高度变为实际高度
  openAll = true
  for (const request of held.splice(0)) await request.release()
  await page.waitForLoadState('networkidle')
  await page.waitForTimeout(500)

  const after = await timeline.evaluate((scroller, id) => {
    const tile = scroller.querySelector<HTMLElement>(`.tile[data-asset-id="${id}"]`)
    return {
      offset: tile ? tile.getBoundingClientRect().top - scroller.getBoundingClientRect().top : null,
      scrollTop: scroller.scrollTop,
    }
  }, anchor.id)
  // 滚动位置做了修正，照片在视口里的位置不变
  expect(after.scrollTop).not.toBe(anchor.scrollTop)
  expect(after.offset).not.toBeNull()
  expect(Math.abs(after.offset! - anchor.offset)).toBeLessThanOrEqual(2)
  await page.screenshot({
    path: `${SCREENSHOT_DIR}/${testInfo.project.name}-timeline-anchored.png`,
  })
})

test('连续打开、刷新页面不会被限流', async ({ page }) => {
  // 每次打开页面都会请求 /auth/csrf；它曾与登录接口共用 Nginx 的限流（10 次/分钟），刷新几次就白屏
  const limited: string[] = []
  page.on('response', (response) => {
    if (response.status() === 429) limited.push(response.url())
  })
  for (let i = 0; i < 15; i++) {
    await page.goto('/albums')
    await expect(page.getByText('还没有相册')).toBeVisible()
  }
  expect(limited).toEqual([])
})
