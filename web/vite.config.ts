import { fileURLToPath, URL } from 'node:url'

import vue from '@vitejs/plugin-vue'
import UnoCSS from 'unocss/vite'
import { defineConfig } from 'vitest/config'

// 开发时 Django 在宿主机 8000 端口运行（见仓库 README）。
// 代理时保留原 Host，Django 的 CSRF Origin 检查才能通过。
const backend = process.env.PHOTONEST_BACKEND ?? 'http://127.0.0.1:8000'

export default defineConfig({
  plugins: [vue(), UnoCSS()],
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  server: {
    proxy: {
      '/api': { target: backend },
      // 开发环境没有 Nginx，派生文件的签名 URL 由 Django 的开发视图代为提供（M1c 时间线开发时补上）
      '/m': { target: backend },
    },
  },
  build: {
    // 生产环境由 Nginx 托管（deploy/nginx），见文档 05
    outDir: 'dist',
    sourcemap: true,
  },
  test: {
    environment: 'jsdom',
    include: ['src/**/*.spec.ts'],
    // e2e/ 下是 Playwright 的端到端测试，不在这里运行
  },
})
