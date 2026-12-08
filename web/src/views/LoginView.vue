<script setup lang="ts">
import { NAlert, NButton, NCard, NForm, NFormItem, NInput } from 'naive-ui'
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'

import { ApiError } from '@/api/client'
import { safeNext } from '@/router'
import { useAuthStore } from '@/stores/auth'

const { t } = useI18n()
const auth = useAuthStore()
const route = useRoute()
const router = useRouter()

const username = ref('')
const password = ref('')
const submitting = ref(false)
const error = ref<string | null>(route.query.expired ? t('auth.expired') : null)
const canSubmit = computed(() => username.value.trim() !== '' && password.value !== '')

async function submit(): Promise<void> {
  if (!canSubmit.value) {
    error.value = t('auth.required')
    return
  }
  submitting.value = true
  error.value = null
  try {
    await auth.login(username.value.trim(), password.value)
    await router.replace(safeNext(route.query.next))
  } catch (e) {
    // 用户名密码错误、登录被锁定等，直接显示后端给出的提示
    error.value = e instanceof ApiError ? e.message : t('errors.network')
    password.value = ''
  } finally {
    submitting.value = false
  }
}
</script>

<template>
  <div class="h-full flex items-center justify-center p-4">
    <NCard :title="t('auth.title')" class="w-full max-w-sm">
      <NForm @submit.prevent="submit">
        <NFormItem :label="t('auth.username')" :show-feedback="false" class="mb-4">
          <NInput
            v-model:value="username"
            :input-props="{ autocomplete: 'username', name: 'username' }"
            autofocus
          />
        </NFormItem>
        <NFormItem :label="t('auth.password')" :show-feedback="false" class="mb-4">
          <NInput
            v-model:value="password"
            type="password"
            show-password-on="click"
            :input-props="{ autocomplete: 'current-password', name: 'password' }"
          />
        </NFormItem>
        <NAlert v-if="error" type="error" :show-icon="false" class="mb-4" data-test="login-error">
          {{ error }}
        </NAlert>
        <NButton type="primary" attr-type="submit" block :loading="submitting">
          {{ t('auth.login') }}
        </NButton>
      </NForm>
    </NCard>
  </div>
</template>
