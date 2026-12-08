import { expect, type Page, test } from '@playwright/test'

import { SCREENSHOT_DIR } from './env'

interface Album {
  id: string
  title: string
  description: string
  asset_count: number
  cover: { id: string } | null
}

async function csrf(page: Page): Promise<Record<string, string>> {
  await page.request.get('/api/v1/auth/csrf')
  const cookie = (await page.context().cookies()).find((c) => c.name === 'csrftoken')
  return {
    'X-CSRFToken': cookie!.value,
    Referer: new URL(page.url() || '/', 'https://photonest.e2e').href,
  }
}

async function newestIds(page: Page, count: number): Promise<string[]> {
  const response = await page.request.get(`/api/v1/assets?page_size=${count}`)
  expect(response.ok()).toBe(true)
  return ((await response.json()) as { results: { id: string }[] }).results.map((a) => a.id)
}

async function getAlbum(page: Page, id: string): Promise<Album | null> {
  const response = await page.request.get(`/api/v1/albums/${id}`)
  if (response.status() === 404) return null
  expect(response.ok()).toBe(true)
  return (await response.json()) as Album
}

/** 用接口建一个相册（可带照片），用例结束时删除 */
async function withAlbum(
  page: Page,
  assetIds: string[],
  body: (album: Album) => Promise<void>,
): Promise<void> {
  await page.goto('/albums')
  const headers = await csrf(page)
  const created = await page.request.post('/api/v1/albums', {
    data: { title: `端到端相册 ${Date.now()}` },
    headers,
  })
  expect(created.ok()).toBe(true)
  const album = (await created.json()) as Album
  try {
    if (assetIds.length) {
      const added = await page.request.post(`/api/v1/albums/${album.id}/assets`, {
        data: { asset_ids: assetIds },
        headers,
      })
      expect(added.ok()).toBe(true)
    }
    await body(album)
  } finally {
    await page.request.delete(`/api/v1/albums/${album.id}`, { headers })
  }
}

const tiles = (page: Page) => page.getByTestId('album-grid').locator('.tile')

async function tileIds(page: Page): Promise<string[]> {
  return tiles(page).evaluateAll((els) => els.map((el) => el.getAttribute('data-asset-id')!))
}

async function check(page: Page, id: string): Promise<void> {
  const tile = page.locator(`.tile[data-asset-id="${id}"]`)
  await tile.hover()
  await tile.getByTestId('tile-check').click()
}

test.describe('桌面', () => {
  test.skip(({ isMobile }) => isMobile, '鼠标操作')

  test('新建相册后进入相册页，列表中出现', async ({ page }) => {
    await page.goto('/albums')
    const title = `新建 ${Date.now()}`
    await page.getByTestId('new-album').click()
    const form = page.getByTestId('album-form')
    await form.getByTestId('album-title-input').locator('input').fill(title)
    await form.getByTestId('album-description-input').locator('textarea').fill('一段描述')
    await form.getByTestId('album-form-submit').click()

    await expect(page).toHaveURL(/\/albums\/[0-9a-f-]{36}$/)
    const id = page.url().split('/').pop()!
    try {
      await expect(page.getByTestId('album-title')).toHaveText(title)
      await expect(page.getByTestId('album-description')).toHaveText('一段描述')
      await expect(page.getByTestId('album-empty')).toBeVisible()
      // 顶栏只有“相册”高亮，点它回到列表
      const navAlbums = page.getByRole('button', { name: '相册', exact: true })
      const navPhotos = page.getByRole('button', { name: '照片', exact: true })
      await expect(navAlbums).toHaveClass(/n-button--primary-type/)
      await expect(navPhotos).not.toHaveClass(/n-button--primary-type/)
      await navAlbums.click()
      await expect(navAlbums).toHaveClass(/n-button--primary-type/)
      await expect(navPhotos).not.toHaveClass(/n-button--primary-type/)
      await expect(page.locator(`[data-album-id="${id}"]`)).toContainText(title)
      await expect(page.locator(`[data-album-id="${id}"]`)).toContainText('0 张')
    } finally {
      await page.request.delete(`/api/v1/albums/${id}`, { headers: await csrf(page) })
    }
  })

  test('相册页：查看大图、排序、设封面、移除照片', async ({ page }, testInfo) => {
    const ids = await newestIds(page, 5)
    await withAlbum(page, ids, async (album) => {
      await page.goto('/albums')
      await page.locator(`[data-album-id="${album.id}"]`).click()
      await expect(page.getByTestId('album-count')).toHaveText('5 张')
      // 默认按拍摄时间从新到旧，与时间线相同
      await expect.poll(() => tileIds(page)).toEqual(ids)
      await page.screenshot({ path: `${SCREENSHOT_DIR}/album-${testInfo.project.name}.png` })

      // 大图：在相册内翻页，关闭后回到相册
      await tiles(page).nth(1).click()
      await expect(page.locator('.pswp[data-opened]')).toBeVisible()
      expect(new URL(page.url()).searchParams.get('asset')).toBe(ids[1])
      await page.keyboard.press('ArrowRight')
      await expect.poll(() => new URL(page.url()).searchParams.get('asset')).toBe(ids[2])
      await page.keyboard.press('Escape')
      await expect(page.locator('.pswp')).toHaveCount(0)
      expect(new URL(page.url()).pathname).toBe(`/albums/${album.id}`)

      // 排序
      await page.getByTestId('album-sort').click()
      await page.getByText('拍摄时间从旧到新', { exact: true }).click()
      await expect.poll(() => tileIds(page)).toEqual([...ids].reverse())
      expect((await getAlbum(page, album.id))?.cover?.id).toBe(ids[0])

      // 设封面：只选一张时才有这个按钮
      await check(page, ids[3]!)
      await check(page, ids[4]!)
      await expect(page.getByTestId('selection-cover')).toHaveCount(0)
      await check(page, ids[4]!)
      await page.getByTestId('selection-cover').click()
      await expect(page.getByText('已设为封面')).toBeVisible()
      expect((await getAlbum(page, album.id))?.cover?.id).toBe(ids[3])

      // 移除照片（照片本身不删除）
      await check(page, ids[0]!)
      await check(page, ids[1]!)
      await page.getByTestId('selection-remove').click()
      await expect(page.getByText('已从相册移除 2 张照片')).toBeVisible()
      await expect.poll(() => tileIds(page)).toEqual([ids[4], ids[3], ids[2]])
      await expect(page.getByTestId('album-count')).toHaveText('3 张')
      expect((await page.request.get(`/api/v1/assets/${ids[0]}`)).ok()).toBe(true)
    })
  })

  test('编辑名称、删除相册', async ({ page }) => {
    const ids = await newestIds(page, 2)
    await withAlbum(page, ids, async (album) => {
      await page.goto(`/albums/${album.id}`)
      await page.getByTestId('album-menu').click()
      await page.getByText('编辑名称和描述').click()
      const form = page.getByTestId('album-form')
      await expect(form.getByTestId('album-title-input').locator('input')).toHaveValue(album.title)
      await form.getByTestId('album-title-input').locator('input').fill(`${album.title} 改`)
      await form.getByTestId('album-form-submit').click()
      await expect(page.getByTestId('album-title')).toHaveText(`${album.title} 改`)
      expect((await getAlbum(page, album.id))?.title).toBe(`${album.title} 改`)

      await page.getByTestId('album-menu').click()
      await page.getByText('删除相册').click()
      await expect(page.locator('.n-dialog')).toContainText('相册里的照片不会被删除')
      await page.locator('.n-dialog').getByRole('button', { name: '删除相册' }).click()
      await expect(page).toHaveURL(/\/albums$/)
      await expect(page.locator(`[data-album-id="${album.id}"]`)).toHaveCount(0)
      expect(await getAlbum(page, album.id)).toBeNull()
      for (const id of ids) expect((await page.request.get(`/api/v1/assets/${id}`)).ok()).toBe(true)
    })
  })

  test('相册不存在；照片不在相册中', async ({ page }) => {
    await page.goto('/albums/00000000-0000-7000-8000-000000000000')
    await expect(page.getByTestId('album-not-found')).toBeVisible()

    const [inside, outside] = await newestIds(page, 2)
    await withAlbum(page, [inside!], async (album) => {
      await page.goto(`/albums/${album.id}?asset=${outside}`)
      await expect(page.getByText('这张照片不在相册中')).toBeVisible()
      await expect.poll(() => new URL(page.url()).searchParams.get('asset')).toBeNull()
      await expect(page.locator('.pswp')).toHaveCount(0)

      // 链接直接打开相册中的照片
      await page.goto(`/albums/${album.id}?asset=${inside}`)
      await expect(page.locator('.pswp[data-opened]')).toBeVisible()
    })
  })
})

test('手机：相册列表与相册页', async ({ page, isMobile }, testInfo) => {
  test.skip(!isMobile, '窄屏布局')
  const ids = await newestIds(page, 6)
  await withAlbum(page, ids, async (album) => {
    await page.goto('/albums')
    const card = page.locator(`[data-album-id="${album.id}"]`)
    await expect(card).toContainText('6 张')
    await page.screenshot({ path: `${SCREENSHOT_DIR}/albums-${testInfo.project.name}.png` })
    await card.tap()
    await expect.poll(() => tileIds(page)).toEqual(ids)
    await page.screenshot({ path: `${SCREENSHOT_DIR}/album-${testInfo.project.name}.png` })
  })
})
