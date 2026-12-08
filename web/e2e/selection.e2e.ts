import { readFile } from 'node:fs/promises'

import { expect, type Locator, type Page, test } from '@playwright/test'

import { SCREENSHOT_DIR } from './env'

interface Asset {
  id: string
  type: string
  local_date: string
  is_favorite: boolean
}

async function csrf(page: Page): Promise<Record<string, string>> {
  await page.request.get('/api/v1/auth/csrf')
  const cookie = (await page.context().cookies()).find((c) => c.name === 'csrftoken')
  return {
    'X-CSRFToken': cookie!.value,
    Referer: new URL(page.url() || '/', 'https://photonest.e2e').href,
  }
}

/** 最新的照片（与时间线顺序一致） */
async function newest(page: Page, count = 60): Promise<Asset[]> {
  const response = await page.request.get(`/api/v1/assets?page_size=${count}`)
  expect(response.ok()).toBe(true)
  return ((await response.json()) as { results: Asset[] }).results
}

async function asset(page: Page, id: string): Promise<Asset & { deleted?: boolean }> {
  const response = await page.request.get(`/api/v1/assets/${id}`)
  if (response.status() === 404)
    return { id, type: '', local_date: '', is_favorite: false, deleted: true }
  expect(response.ok()).toBe(true)
  return (await response.json()) as Asset
}

const bar = (page: Page) => page.getByTestId('selection-bar')
const tile = (page: Page, id: string) => page.locator(`.tile[data-asset-id="${id}"]`)

async function check(target: Locator): Promise<void> {
  await target.hover()
  await target.getByTestId('tile-check').click()
}

async function expectCount(page: Page, count: number): Promise<void> {
  await expect(page.getByTestId('selection-count')).toHaveText(`已选择 ${count} 项`)
}

async function openTimeline(page: Page): Promise<void> {
  await page.goto('/')
  await expect(page.locator('.tile').first()).toBeVisible()
}

test.describe('桌面', () => {
  test.skip(({ isMobile }) => isMobile, '鼠标操作')

  test('点选、Shift 范围选择、Esc 取消', async ({ page }, testInfo) => {
    await openTimeline(page)
    const tiles = page.locator('.tile')

    await check(tiles.nth(1))
    await expect(bar(page)).toBeVisible()
    await expectCount(page, 1)
    // 多选时单击切换选择，不打开大图
    await tiles.nth(2).click()
    await expectCount(page, 2)
    await tiles.nth(2).click()
    await expectCount(page, 1)
    await expect(page.locator('.pswp')).toHaveCount(0)

    await tiles.nth(5).click({ modifiers: ['Shift'] })
    await expectCount(page, 5)
    for (let i = 0; i <= 6; i++) {
      const expected = i >= 1 && i <= 5
      await expect(tiles.nth(i)).toHaveAttribute('aria-pressed', String(expected))
    }
    await page.screenshot({ path: `${SCREENSHOT_DIR}/selection-${testInfo.project.name}.png` })

    await page.keyboard.press('Escape')
    await expect(bar(page)).toHaveCount(0)
    await expect(page.locator('.tile[data-selected]')).toHaveCount(0)
    // 退出多选后单击又是打开大图
    await tiles.first().click()
    await expect(page.locator('.pswp')).toBeVisible()
  })

  test('选择整天', async ({ page }) => {
    const [first] = await newest(page, 500)
    const sameDay = (await newest(page, 500)).filter((a) => a.local_date === first!.local_date)
    await openTimeline(page)

    const day = page.locator('.day-title').first()
    await day.hover()
    await day.getByTestId('day-check').click()
    await expectCount(page, sameDay.length)
    for (const a of sameDay) await expect(tile(page, a.id)).toHaveAttribute('data-selected', '')
    // 再点一次取消这一天
    await day.getByTestId('day-check').click()
    await expect(bar(page)).toHaveCount(0)
  })

  test('批量收藏与取消收藏', async ({ page }) => {
    const targets = (await newest(page)).filter((a) => !a.is_favorite).slice(0, 2)
    expect(targets).toHaveLength(2)
    await openTimeline(page)

    for (const a of targets) await check(tile(page, a.id))
    await page.getByTestId('selection-favorite').click()
    await expect(bar(page)).toHaveCount(0)
    for (const a of targets) {
      await expect(tile(page, a.id).getByLabel('收藏')).toBeVisible()
      expect((await asset(page, a.id)).is_favorite).toBe(true)
    }

    // 选中的都已收藏：按钮变为取消收藏
    for (const a of targets) await check(tile(page, a.id))
    await expect(page.getByTestId('selection-favorite')).toHaveAttribute('aria-label', '取消收藏')
    await page.getByTestId('selection-favorite').click()
    for (const a of targets) {
      await expect(tile(page, a.id).getByLabel('收藏')).toHaveCount(0)
      expect((await asset(page, a.id)).is_favorite).toBe(false)
    }
  })

  test('删除后撤销', async ({ page }) => {
    const targets = (await newest(page)).slice(3, 5)
    await openTimeline(page)

    for (const a of targets) await check(tile(page, a.id))
    await page.getByTestId('selection-delete').click()
    await expect(page.getByTestId('undo-bar')).toContainText('已删除 2 张照片')
    for (const a of targets) {
      await expect(tile(page, a.id)).toHaveCount(0)
      expect((await asset(page, a.id)).deleted).toBe(true)
    }

    await page.getByTestId('undo').click()
    await expect(page.getByTestId('undo-bar')).toHaveCount(0)
    for (const a of targets) {
      await expect(tile(page, a.id)).toBeVisible()
      expect((await asset(page, a.id)).deleted).toBeUndefined()
    }
  })

  test('添加到新相册、已有相册', async ({ page }) => {
    const [a, b, c] = await newest(page, 3)
    await openTimeline(page)
    const title = `批量添加 ${Date.now()}`
    const headers = await csrf(page)
    let albumId: string | undefined
    try {
      await check(tile(page, a!.id))
      await check(tile(page, b!.id))
      await page.getByTestId('selection-album').click()
      const dialog = page.getByTestId('add-to-album')
      await expect(dialog).toBeVisible()
      await dialog.getByTestId('new-album-title').locator('input').fill(title)
      await dialog.getByTestId('create-album').click()
      await expect(page.getByText(`已添加到「${title}」`)).toBeVisible()
      await expect(dialog).toHaveCount(0)
      await expect(bar(page)).toHaveCount(0)

      const albums = (await (await page.request.get('/api/v1/albums')).json()) as {
        results: { id: string; title: string; asset_count: number }[]
      }
      const album = albums.results.find((x) => x.title === title)
      expect(album?.asset_count).toBe(2)
      albumId = album!.id

      // 再选一张加到刚建的相册
      await check(tile(page, c!.id))
      await page.getByTestId('selection-album').click()
      await dialog.locator(`[data-album-id="${albumId}"]`).click()
      await expect(dialog).toHaveCount(0)
      const updated = (await (await page.request.get(`/api/v1/albums/${albumId}`)).json()) as {
        asset_count: number
      }
      expect(updated.asset_count).toBe(3)
    } finally {
      if (albumId) await page.request.delete(`/api/v1/albums/${albumId}`, { headers })
    }
  })

  test('批量下载 zip', async ({ page }) => {
    const photos = (await newest(page)).filter((a) => a.type === 'photo').slice(0, 2)
    expect(photos).toHaveLength(2)
    await openTimeline(page)

    for (const a of photos) await check(tile(page, a.id))
    const [download] = await Promise.all([
      page.waitForEvent('download'),
      page.getByTestId('selection-download').click(),
    ])
    expect(download.suggestedFilename()).toMatch(/^PhotoNest-\d{8}-\d{6}\.zip$/)
    const data = await readFile((await download.path())!)
    expect(data.subarray(0, 4).toString('latin1')).toBe('PK\x03\x04')
    // 目录结尾记录（最后 22 字节）中的文件数
    expect(data.readUInt16LE(data.length - 22 + 10)).toBe(2)
    await expect(bar(page)).toHaveCount(0)
  })
})

test('手机：长按进入多选，轻点继续选择', async ({ page, isMobile }, testInfo) => {
  test.skip(!isMobile, '触屏操作')
  await openTimeline(page)
  const tiles = page.locator('.tile')
  const box = (await tiles.first().boundingBox())!
  const point = { x: box.x + box.width / 2, y: box.y + box.height / 2 }

  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [point] })
  await page.waitForTimeout(700)
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] })

  await expect(bar(page)).toBeVisible()
  await expectCount(page, 1)
  await expect(page.locator('.pswp')).toHaveCount(0)

  await tiles.nth(1).tap()
  await expectCount(page, 2)
  await expect(page.locator('.pswp')).toHaveCount(0)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/selection-${testInfo.project.name}.png` })

  await page.getByTestId('selection-clear').tap()
  await expect(bar(page)).toHaveCount(0)
})
