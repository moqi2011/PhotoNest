import { expect, type Page, test } from '@playwright/test'

import { SCREENSHOT_DIR } from './env'

interface Detail {
  id: string
  local_date: string
  original_filename: string
  description: string
  is_favorite: boolean
  location: { lat: number; lon: number } | null
  albums: { id: string; title: string }[]
}

async function csrf(page: Page): Promise<Record<string, string>> {
  await page.request.get('/api/v1/auth/csrf')
  const cookie = (await page.context().cookies()).find((c) => c.name === 'csrftoken')
  return {
    'X-CSRFToken': cookie!.value,
    Referer: new URL(page.url() || '/', 'https://photonest.e2e').href,
  }
}

async function detail(page: Page, id: string): Promise<Detail> {
  const response = await page.request.get(`/api/v1/assets/${id}`)
  expect(response.ok()).toBe(true)
  return (await response.json()) as Detail
}

async function patch(page: Page, id: string, data: object): Promise<void> {
  const response = await page.request.patch(`/api/v1/assets/${id}`, {
    data,
    headers: await csrf(page),
  })
  expect(response.ok()).toBe(true)
}

/** 带位置与 EXIF 的一张照片（seed_demo 约六成照片带位置） */
async function photoWithLocation(page: Page): Promise<Detail> {
  const response = await page.request.get('/api/v1/assets?type=photo&page_size=30')
  const { results } = (await response.json()) as { results: { id: string }[] }
  for (const { id } of results) {
    const d = await detail(page, id)
    if (d.location) return d
  }
  throw new Error('演示数据中没有带位置的照片')
}

const panel = (page: Page) => page.getByTestId('info-panel')

/** 打开动画结束后查看器才响应键盘 */
async function viewerReady(page: Page): Promise<void> {
  await expect(page.locator('.pswp[data-opened]')).toBeVisible()
}

async function openWithInfo(page: Page, id: string): Promise<void> {
  await page.goto(`/?asset=${id}`)
  await viewerReady(page)
  if (!(await panel(page).isVisible())) await page.getByTestId('viewer-info').click()
  await expect(panel(page)).toBeVisible()
}

test.beforeEach(async ({ page }) => {
  // 侧栏开关记在 localStorage 中，每个用例从关闭开始
  await page.addInitScript(() => {
    if (!sessionStorage.getItem('e2e-init')) {
      localStorage.removeItem('photonest.viewer.info')
      sessionStorage.setItem('e2e-init', '1')
    }
  })
})

test('详情侧栏：拍摄时间、相机参数、文件、位置', async ({ page }, testInfo) => {
  const asset = await photoWithLocation(page)
  await page.goto(`/?asset=${asset.id}`)
  await viewerReady(page)
  await expect(panel(page)).toBeHidden()

  // I 键打开
  await page.keyboard.press('i')
  await expect(panel(page)).toBeVisible()
  const [y, m, d] = asset.local_date.split('-').map(Number)
  await expect(page.getByTestId('info-taken-at')).toContainText(`${y}年${m}月${d}日`)
  await expect(panel(page)).toContainText('GMT+8')
  await expect(page.getByTestId('info-camera')).toHaveText('Apple iPhone 16 Pro')
  await expect(page.getByTestId('info-exposure')).toContainText(
    /ƒ\/\d.*\d+\/?\d* s.*ISO \d+.*\d+ mm/,
  )
  await expect(panel(page)).toContainText(asset.original_filename)
  await expect(page.getByTestId('info-files')).toContainText('原始文件')
  await expect(page.getByTestId('info-files')).toContainText('image/jpeg')
  await expect(page.getByTestId('info-location')).toHaveAttribute(
    'href',
    /openstreetmap\.org\/\?mlat=/,
  )
  await expect(page.getByTestId('info-location')).toContainText(/° N, .*° E/)
  await expect(panel(page)).toContainText('不在任何相册中')

  // 全部元数据
  await panel(page)
    .getByText(/全部元数据（\d+ 项）/)
    .click()
  await expect(panel(page).locator('dt', { hasText: /^LensModel$/ })).toBeVisible()
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-info.png` })

  // 翻页后显示下一张的信息
  await page.keyboard.press('ArrowRight')
  await expect.poll(() => new URL(page.url()).searchParams.get('asset')).not.toBe(asset.id)
  await expect(panel(page)).not.toContainText(asset.original_filename)

  // 再按 I 关闭；刷新后保持关闭/打开的状态
  await page.keyboard.press('i')
  await expect(panel(page)).toBeHidden()
  await page.getByTestId('viewer-info').click()
  await page.reload()
  await expect(panel(page)).toBeVisible()
})

test('宽屏时照片让出侧栏的位置，窄屏时侧栏盖住全屏', async ({ page }, testInfo) => {
  const asset = await photoWithLocation(page)
  await openWithInfo(page, asset.id)
  const viewport = page.viewportSize()!
  const panelBox = (await panel(page).boundingBox())!
  const image = page.locator('.pswp__item[aria-hidden="false"] img.pswp__img').last()
  await expect
    .poll(async () => {
      const box = (await image.boundingBox())!
      return box.x + box.width
    })
    .toBeLessThanOrEqual(viewport.width >= 768 ? viewport.width - 360 + 1 : viewport.width)
  if (viewport.width >= 768) {
    expect(Math.round(panelBox.width)).toBe(360)
    const next = (await page.locator('.pswp__button--arrow--next').boundingBox())!
    expect(next.x + next.width).toBeLessThanOrEqual(viewport.width - 360 + 1)
  } else {
    expect(Math.round(panelBox.width)).toBe(viewport.width)
    // 侧栏自己的关闭按钮
    await panel(page).getByRole('button', { name: '关闭详细信息' }).click()
    await expect(panel(page)).toBeHidden()
    await expect(page.locator('.pswp')).toBeVisible()
  }
  await page.screenshot({ path: `${SCREENSHOT_DIR}/${testInfo.project.name}-info-layout.png` })
})

test('收藏：侧栏切换后时间线上出现角标', async ({ page }) => {
  const first = await page.request.get('/api/v1/assets?type=photo&page_size=1')
  const id = ((await first.json()) as { results: { id: string }[] }).results[0]!.id
  await page.goto('/')
  await patch(page, id, { is_favorite: false })
  try {
    await openWithInfo(page, id)
    const heart = page.getByTestId('info-favorite')
    await expect(heart).toHaveAttribute('aria-pressed', 'false')
    await heart.click()
    await expect(heart).toHaveAttribute('aria-pressed', 'true')
    expect((await detail(page, id)).is_favorite).toBe(true)

    await page.keyboard.press('Escape')
    await expect(page.locator('.pswp')).toBeHidden()
    await expect(page.locator(`.tile[data-asset-id="${id}"] [aria-label="收藏"]`)).toBeVisible()
  } finally {
    await patch(page, id, { is_favorite: false })
  }
})

test('备注：失去焦点时保存；输入框中按键不翻页、不关闭', async ({ page }) => {
  const asset = await photoWithLocation(page)
  await page.goto('/')
  await patch(page, asset.id, { description: '' })
  try {
    await openWithInfo(page, asset.id)
    const input = page.getByTestId('info-description').locator('textarea')
    await input.click()
    // 包含 i（开关侧栏）与左右键（翻页）
    await input.pressSequentially('西湖 sunrise')
    await page.keyboard.press('ArrowLeft')
    await page.keyboard.press('ArrowRight')
    await expect(panel(page)).toBeVisible()
    expect(new URL(page.url()).searchParams.get('asset')).toBe(asset.id)

    // Esc 只让输入框失去焦点，查看器不关闭；失去焦点时保存
    await page.keyboard.press('Escape')
    await expect(page.locator('.pswp')).toBeVisible()
    await expect.poll(async () => (await detail(page, asset.id)).description).toBe('西湖 sunrise')

    // 重新打开仍然显示
    await page.reload()
    await expect(page.getByTestId('info-description').locator('textarea')).toHaveValue(
      '西湖 sunrise',
    )
  } finally {
    await patch(page, asset.id, { description: '' })
  }
})

test('所属相册', async ({ page }) => {
  const asset = await photoWithLocation(page)
  await page.goto('/')
  const headers = await csrf(page)
  const created = await page.request.post('/api/v1/albums', {
    data: { title: '端到端测试相册' },
    headers,
  })
  expect(created.ok()).toBe(true)
  const album = (await created.json()) as { id: string }
  try {
    const added = await page.request.post(`/api/v1/albums/${album.id}/assets`, {
      data: { asset_ids: [asset.id] },
      headers,
    })
    expect(added.ok()).toBe(true)
    await openWithInfo(page, asset.id)
    await expect(page.getByTestId('info-albums')).toContainText('端到端测试相册')
  } finally {
    await page.request.delete(`/api/v1/albums/${album.id}`, { headers })
  }
})
