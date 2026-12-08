from celery import shared_task

from . import pipeline


@shared_task
def process_asset(asset_id: str, steps: list[str] | None = None) -> dict[str, str]:
    """处理一张照片。steps 为空时执行全部步骤；也可只重跑某几步，例如 ["thumbs"]。"""
    return pipeline.process_asset(asset_id, steps)
