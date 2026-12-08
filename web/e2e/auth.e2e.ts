import { expect, test } from '@playwright/test'

import { PASSWORD, SCREENSHOT_DIR, USERNAME } from './env'

// 这组用例自己登录，不用已保存的登录状态
test.use({ storageState: { cookies: [], origins: [] } })

test('未登录访问时跳到登录页，登录后回到原页面', async ({ page }) => {
  await page.goto('/albums')
  await expect(page).toHaveURL(/\/login\?next=(%2F|\/)albums$/)
  await page.screenshot({ path: `${SCREENSHOT_DIR}/login.png` })

  await page.locator('input[name="username"]').fill(USERNAME)
  await page.locator('input[name="password"]').fill(PASSWORD)
  await page.getByRole('button', { name: '登录' }).click()
  await expect(page).toHaveURL(/\/albums$/)
})

test('密码错误时显示后端的提示', async ({ page }) => {
  await page.goto('/login')
  await page.locator('input[name="username"]').fill(USERNAME)
  await page.locator('input[name="password"]').fill('wrong-password')
  await page.getByRole('button', { name: '登录' }).click()
  await expect(page.getByTestId('login-error')).toHaveText('用户名或密码错误')
  await expect(page).toHaveURL(/\/login$/)
})

test('退出登录', async ({ page }) => {
  await page.goto('/login')
  await page.locator('input[name="username"]').fill(USERNAME)
  await page.locator('input[name="password"]').fill(PASSWORD)
  await page.getByRole('button', { name: '登录' }).click()
  await page.getByTestId('user-menu').click()
  await page.getByText('退出登录').click()
  await expect(page).toHaveURL(/\/login$/)

  // 会话已失效：再访问需要登录
  await page.goto('/')
  await expect(page).toHaveURL(/\/login/)
})
