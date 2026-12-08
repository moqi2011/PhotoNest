export const USERNAME = process.env.E2E_USERNAME ?? 'e2e'
export const PASSWORD = process.env.E2E_PASSWORD ?? 'e2e-password-123'
export const AUTH_FILE = './e2e-results/.auth/user.json'
/** 截图放这里，由 scripts/remote-test.sh 拷回本机查看 */
export const SCREENSHOT_DIR = './e2e-results/screenshots'
