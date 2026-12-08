import { expect, test as setup } from '@playwright/test'

import { AUTH_FILE, PASSWORD, USERNAME } from './env'

setup('等待服务就绪并登录', async ({ page, request }) => {
  // api 容器启动后 Nginx 才开始转发；健康检查通过前先等一会儿
  await expect
    .poll(
      async () => {
        try {
          return (await request.get('/api/v1/server/ping')).status()
        } catch {
          return 0
        }
      },
      { timeout: 120_000, intervals: [1_000] },
    )
    .toBe(200)

  await page.goto('/login')
  await page.locator('input[name="username"]').fill(USERNAME)
  await page.locator('input[name="password"]').fill(PASSWORD)
  await page.getByRole('button', { name: '登录' }).click()
  await expect(page.getByRole('heading', { level: 2 }).first()).toBeVisible()
  await page.context().storageState({ path: AUTH_FILE })
})
