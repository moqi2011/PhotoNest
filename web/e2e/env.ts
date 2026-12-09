export const USERNAME = process.env.E2E_USERNAME ?? 'e2e'
export const PASSWORD = process.env.E2E_PASSWORD ?? 'e2e-password-123'
export const AUTH_FILE = './e2e-results/.auth/user.json'
/** 截图放这里，测试结束后在本机的 web/e2e-results 中查看 */
export const SCREENSHOT_DIR = './e2e-results/screenshots'
