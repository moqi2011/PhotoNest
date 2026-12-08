import { defineConfig, presetWind3 } from 'unocss'

// 布局与间距用 UnoCSS 工具类；表单、按钮、弹窗等交互组件用 Naive UI。
export default defineConfig({
  // 深色模式跟随系统，与 Naive UI 的主题（App.vue）一致
  presets: [presetWind3({ dark: 'media' })],
})
