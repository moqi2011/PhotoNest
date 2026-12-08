<script setup lang="ts">
/** 新建或编辑相册：名称与描述。 */
import { NButton, NInput, NModal } from 'naive-ui'
import { computed, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'

const props = defineProps<{
  show: boolean
  heading: string
  busy: boolean
  initialTitle?: string
  initialDescription?: string
}>()
const emit = defineEmits<{
  'update:show': [show: boolean]
  submit: [value: { title: string; description: string }]
}>()

const { t } = useI18n()
const title = ref('')
const description = ref('')
const valid = computed(() => title.value.trim().length > 0)

watch(
  () => props.show,
  (show) => {
    if (!show) return
    title.value = props.initialTitle ?? ''
    description.value = props.initialDescription ?? ''
  },
  { immediate: true },
)

function submit(): void {
  if (!valid.value || props.busy) return
  emit('submit', { title: title.value.trim(), description: description.value.trim() })
}
</script>

<template>
  <NModal
    :show="show"
    preset="card"
    :title="heading"
    class="max-w-[440px]"
    :mask-closable="!busy"
    data-test="album-form"
    @update:show="emit('update:show', $event)"
  >
    <form class="flex flex-col gap-3" @submit.prevent="submit">
      <NInput
        v-model:value="title"
        :placeholder="t('albums.titlePlaceholder')"
        :maxlength="200"
        :disabled="busy"
        autofocus
        data-test="album-title-input"
      />
      <NInput
        v-model:value="description"
        type="textarea"
        :autosize="{ minRows: 2, maxRows: 6 }"
        :placeholder="t('albums.descriptionPlaceholder')"
        :maxlength="10000"
        :disabled="busy"
        data-test="album-description-input"
      />
      <div class="flex justify-end gap-2">
        <NButton :disabled="busy" @click="emit('update:show', false)">
          {{ t('albums.cancel') }}
        </NButton>
        <NButton
          type="primary"
          attr-type="submit"
          :disabled="!valid"
          :loading="busy"
          data-test="album-form-submit"
        >
          {{ t('albums.save') }}
        </NButton>
      </div>
    </form>
  </NModal>
</template>
