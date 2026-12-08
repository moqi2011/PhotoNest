import { expect, type Page, test } from '@playwright/test'

import { SCREENSHOT_DIR } from './env'

interface Asset {
  id: string
  type: string
  local_date: string
}

async function api<T>(page: Page, path: string): Promise<T> {
  const response = await page.request.get(path)
  expect(response.ok(), path).toBe(true)
  return (await response.json()) as T
}

async function assets(page: Page, query: string): Promise<Asset[]> {
  return (await api<{ results: Asset[] }>(page, `/api/v1/assets?page_size=500&${query}`)).results
}

/** 每个月的照片（从新到旧），用来验证跨月翻页 */
async function monthAssets(page: Page): Promise<{ from: string; to: string; ids: string[] }[]> {
  const { buckets } = await api<{ buckets: { date: string }[] }>(
    page,
    '/api/v1/assets/buckets?granularity=month',
  )
  return Promise.all(
    buckets.map(async ({ date }) => {
      const [y, m] = date.split('-').map(Number) as [number, number]
      const last = new Date(Date.UTC(y, m, 0)).getUTCDate()
      const to = `${date.slice(0, 8)}${String(last).padStart(2, '0')}`
      const list = await assets(page, `from=${date}&to=${to}`)
      return { from: date, to, ids: list.map((a) => a.id) }
    }),
  )
}

const viewer = (page: Page) => page.locator('.pswp')
/** 打开动画结束后查看器才响应键盘 */
const opened = (page: Page) => page.locator('.pswp[data-opened]')
const currentSlide = (page: Page) => page.locator('.pswp__item[aria-hidden="false"]')

function assetParam(page: Page): string | null {
  return new URL(page.url()).searchParams.get('asset')
}

async function expectImageShown(page: Page): Promise<void> {
  const img = currentSlide(page).locator('img.pswp__img, img.pv-live__img').last()
  await expect(img).toBeVisible()
  await expect
    .poll(() => img.evaluate((el: HTMLImageElement) => el.complete && el.naturalWidth > 0))
    .toBe(true)
  // 显示的是大图（preview），不是缩略图
  await expect(img).toHaveAttribute('src', /\/preview\.webp\?/)
  await expect(opened(page)).toBeVisible()
}

test('点缩略图打开大图，左右键切换，Esc 关闭', async ({ page }, testInfo) => {
  await page.goto('/')
  const first = page.locator('.tile').first()
  await expect(first).toBeVisible()
  const firstId = (await first.getAttribute('data-asset-id'))!
  const secondId = (await page.locator('.tile').nth(1).getAttribute('data-asset-id'))!

  await first.click()
  await expect(viewer(page)).toBeVisible()
  await expect.poll(() => assetParam(page)).toBe(firstId)
  await expectImageShown(page)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-viewer.png` })

  await page.keyboard.press('ArrowRight')
  await expect.poll(() => assetParam(page)).toBe(secondId)
  await page.keyboard.press('ArrowLeft')
  await expect.poll(() => assetParam(page)).toBe(firstId)

  await page.keyboard.press('Escape')
  await expect(viewer(page)).toBeHidden()
  expect(assetParam(page)).toBeNull()
})

test('浏览器后退关闭大图，停留在时间线', async ({ page }) => {
  await page.goto('/')
  await page.locator('.tile').first().click()
  await expect(viewer(page)).toBeVisible()
  await page.goBack()
  await expect(viewer(page)).toBeHidden()
  await expect(page).toHaveURL(/\/$/)
  await expect(page.getByTestId('timeline')).toBeVisible()
})

test('打开链接直接看某一张；翻到没加载的月份时先加载再显示', async ({ page }) => {
  const months = await monthAssets(page)
  expect(months.length).toBeGreaterThan(3)
  // 倒数第二个月的最后一张，下一张是最早那个月的第一张
  const older = months.at(-2)!
  const oldest = months.at(-1)!

  // 扣住最早那个月的请求，确认翻过去时先显示“加载中”
  let release: (() => void) | null = null
  const held = new Promise<void>((resolve) => (release = resolve))
  await page.route(`**/api/v1/assets?from=${oldest.from}*`, async (route) => {
    await held
    await route.continue()
  })

  await page.goto(`/?asset=${older.ids.at(-1)}`)
  await expect(viewer(page)).toBeVisible()
  await expectImageShown(page)

  await page.keyboard.press('ArrowRight')
  await expect(currentSlide(page).getByText('正在加载…')).toBeVisible()
  release!()
  await expect.poll(() => assetParam(page)).toBe(oldest.ids[0])
  await expectImageShown(page)

  // 最后一张：不再循环回第一张
  for (let i = 1; i < oldest.ids.length; i++) await page.keyboard.press('ArrowRight')
  await expect.poll(() => assetParam(page)).toBe(oldest.ids.at(-1))
  await page.keyboard.press('ArrowRight')
  await page.waitForTimeout(300)
  expect(assetParam(page)).toBe(oldest.ids.at(-1))
})

test('照片不存在时提示并关闭', async ({ page }) => {
  await page.goto('/?asset=01900000-0000-7000-8000-000000000000')
  await expect(page.getByText('照片不存在或已删除')).toBeVisible()
  await expect.poll(() => assetParam(page)).toBeNull()
  await expect(viewer(page)).toBeHidden()
})

test('Live Photo：悬停 LIVE 播放，按住图片播放，松开不缩放', async ({ page }, testInfo) => {
  const [live] = await assets(page, 'type=live_photo')
  expect(live).toBeDefined()
  await page.goto(`/?asset=${live!.id}`)
  await expectImageShown(page)

  const video = currentSlide(page).locator('video.pv-live__video')
  const isPlaying = () =>
    video.evaluate((v: HTMLVideoElement) => !v.paused && v.currentTime > 0 && v.readyState >= 2)

  const badge = page.getByTestId('viewer-live')
  await expect(badge).toBeVisible()
  // 黑色背景上要看得见（PhotoSwipe 的按钮默认没有文字颜色）
  await expect(badge).toHaveCSS('color', 'rgb(255, 255, 255)')
  await badge.hover()
  await expect.poll(isPlaying).toBe(true)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-viewer-live.png` })
  await page.mouse.move(5, 300)
  await expect.poll(() => video.evaluate((v: HTMLVideoElement) => v.paused)).toBe(true)

  // 按住图片中央
  const box = (await currentSlide(page).locator('.pv-live').boundingBox())!
  const zoomBefore = await page.evaluate(() => document.querySelector('.pswp--zoomed-in') !== null)
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.down()
  await expect.poll(isPlaying).toBe(true)
  await page.mouse.up()
  await expect.poll(() => video.evaluate((v: HTMLVideoElement) => v.paused)).toBe(true)
  await page.waitForTimeout(300)
  expect(await page.evaluate(() => document.querySelector('.pswp--zoomed-in') !== null)).toBe(
    zoomBefore,
  )

  // 普通照片上不显示 LIVE
  await page.keyboard.press('ArrowRight')
  await page.waitForTimeout(300)
  const next = await page.evaluate(() =>
    document.querySelector('.pswp__item[aria-hidden="false"] .pv-live'),
  )
  if (!next) await expect(badge).toBeHidden()
})

test('视频：经 Nginx 分段读取原文件并自动播放；下载按钮', async ({ page }, testInfo) => {
  const [video] = await assets(page, 'type=video')
  expect(video).toBeDefined()
  const ranges: number[] = []
  page.on('response', (response) => {
    if (response.url().includes(`/assets/${video!.id}/files/original`))
      ranges.push(response.status())
  })

  await page.goto(`/?asset=${video!.id}`)
  const element = currentSlide(page).locator('video.pv-video__video')
  await expect(element).toBeVisible()
  await expect
    .poll(() => element.evaluate((v: HTMLVideoElement) => !v.paused && v.currentTime > 0.2), {
      timeout: 15_000,
    })
    .toBe(true)
  expect(ranges).toContain(206)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-viewer-video.png` })

  const download = page.getByTestId('viewer-download')
  await expect(download.locator('path')).toHaveCSS('stroke', 'rgb(255, 255, 255)')
  await expect(download).toHaveAttribute('href', `/api/v1/assets/${video!.id}/download`)
  const response = await page.request.get(`/api/v1/assets/${video!.id}/download`)
  expect(response.status()).toBe(200)
  expect(response.headers()['content-disposition']).toMatch(/^attachment;/)
})

test('浏览器无法播放的视频：提示并提供下载', async ({ page }) => {
  const [video] = await assets(page, 'type=video')
  // 模拟 HEVC 等浏览器不支持的编码
  await page.route(`**/api/v1/assets/${video!.id}/files/original*`, (route) =>
    route.fulfill({ status: 200, contentType: 'video/quicktime', body: 'not a playable video' }),
  )
  await page.goto(`/?asset=${video!.id}`)
  const slide = currentSlide(page)
  await expect(slide.getByText('浏览器无法播放这个视频')).toBeVisible()
  await expect(slide.getByRole('link', { name: '下载原文件' })).toHaveAttribute(
    'href',
    `/api/v1/assets/${video!.id}/download`,
  )
})
