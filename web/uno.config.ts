import { defineConfig, presetWind3 } from 'unocss'

// 布局与间距用 UnoCSS 工具类；表单、按钮、弹窗等交互组件用 Naive UI。
export default defineConfig({
  presets: [presetWind3()],
})
