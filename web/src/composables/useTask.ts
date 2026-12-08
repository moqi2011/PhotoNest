/** 执行一个操作：进行中 busy 为 true（按钮禁用），出错时提示。 */
import { useMessage } from 'naive-ui'
import { ref } from 'vue'
import { useI18n } from 'vue-i18n'

import { ApiError } from '@/api/client'

export function useTask() {
  const { t } = useI18n()
  const message = useMessage()
  const busy = ref(false)

  async function run(task: () => Promise<void>): Promise<void> {
    busy.value = true
    try {
      await task()
    } catch (error) {
      message.error(error instanceof ApiError ? error.message : t('errors.network'))
    } finally {
      busy.value = false
    }
  }

  return { busy, run }
}
