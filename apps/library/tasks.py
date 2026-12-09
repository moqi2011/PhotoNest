from celery import shared_task

from .services import recalculate_storage_used


@shared_task
def recalculate_storage() -> dict[str, tuple[int, int]]:
    """每天凌晨执行：按实际数据重算各用户的存储用量（文档 04 的 storage_used）。"""
    return recalculate_storage_used()
