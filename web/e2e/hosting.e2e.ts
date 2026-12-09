import { expect, test } from '@playwright/test'

// Nginx 托管前端构建产物（与生产相同的镜像与配置）：前端路由回退到 index.html，缓存策略保证升级后不白屏

test('前端路由直接打开时返回 index.html，每次向服务器确认', async ({ request }) => {
  const response = await request.get('/albums')
  expect(response.status()).toBe(200)
  expect(response.headers()['content-type']).toContain('text/html')
  expect(response.headers()['cache-control']).toBe('no-cache')
  expect(response.headers()['content-security-policy']).toContain("default-src 'self'")
  expect(response.headers()['x-content-type-options']).toBe('nosniff')
  expect(await response.text()).toContain('<div id="app">')
})

test('带哈希的静态文件长期缓存，不存在的文件返回 404', async ({ request }) => {
  const html = await (await request.get('/')).text()
  const script = html.match(/src="(\/assets\/[^"]+\.js)"/)?.[1]
  expect(script, 'index.html 中应引用 /assets/ 下的脚本').toBeTruthy()

  const asset = await request.get(script!)
  expect(asset.status()).toBe(200)
  expect(asset.headers()['content-type']).toContain('javascript')
  expect(asset.headers()['cache-control']).toBe('public, max-age=31536000, immutable')
  expect(asset.headers()['x-content-type-options']).toBe('nosniff')

  // 旧版本页面引用的文件在新镜像里已不存在：应得到 404，而不是 index.html
  const missing = await request.get('/assets/index-00000000.js')
  expect(missing.status()).toBe(404)
})
