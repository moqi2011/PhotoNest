"""照片生命周期信号，供将来的 AI 应用等扩展使用（文档 03 第 10.1 节）。本期没有监听者。"""

from django.dispatch import Signal

# 缩略图与预览图生成完成。参数：asset
asset_ready = Signal()

# Asset 被彻底删除（M2 回收站清理时发出）。参数：asset_id、owner_id
asset_purged = Signal()
