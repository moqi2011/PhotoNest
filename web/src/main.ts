import 'virtual:uno.css'
import './styles/base.css'

import { VueQueryPlugin } from '@tanstack/vue-query'
import { createPinia } from 'pinia'
import { createApp } from 'vue'

import App from './App.vue'
import { i18n } from './i18n'
import { createQueryClient } from './query'
import { createAppRouter } from './router'

const app = createApp(App)
app.use(createPinia())
app.use(createAppRouter())
app.use(i18n)
app.use(VueQueryPlugin, { queryClient: createQueryClient() })
app.mount('#app')
