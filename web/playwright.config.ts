/**
 * 端到端测试：在 deploy/docker-compose.e2e.yml 的环境里运行（真实的 Nginx、Django、PostgreSQL），
 * 本机用 scripts/remote-test.sh e2e 触发，结果与截图拷回 web/e2e-results。
 */
import { defineConfig, devices } from '@playwright/test'

const baseURL = process.env.E2E_BASE_URL ?? 'https://photonest.e2e'

export default defineConfig({
  testDir: './e2e',
  testMatch: '**/*.e2e.ts',
  outputDir: './e2e-results/artifacts',
  fullyParallel: false,
  forbidOnly: true,
  retries: 0,
  workers: 1,
  timeout: 60_000,
  expect: { timeout: 10_000 },
  reporter: [['list'], ['html', { outputFolder: './e2e-results/report', open: 'never' }]],
  use: {
    baseURL,
    // 自签证书
    ignoreHTTPSErrors: true,
    locale: 'zh-CN',
    timezoneId: 'Asia/Shanghai',
    // 组件上用 data-test 标记（与单元测试一致）
    testIdAttribute: 'data-test',
    screenshot: 'only-on-failure',
    trace: 'retain-on-failure',
  },
  projects: [
    { name: 'setup', testMatch: 'auth.setup.ts' },
    {
      name: 'desktop',
      use: {
        ...devices['Desktop Chrome'],
        viewport: { width: 1440, height: 900 },
        storageState: './e2e-results/.auth/user.json',
      },
      dependencies: ['setup'],
    },
    {
      name: 'mobile',
      // 手机浏览器的窄屏布局（仍然用 Chromium 内核）
      use: {
        ...devices['Pixel 7'],
        storageState: './e2e-results/.auth/user.json',
      },
      dependencies: ['setup'],
      testMatch: /(timeline|viewer|info|selection|albums)\.e2e\.ts/,
    },
  ],
})
