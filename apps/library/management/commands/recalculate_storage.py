from typing import Any

from django.core.management.base import BaseCommand

from apps.library.services import recalculate_storage_used


class Command(BaseCommand):
    help = "按实际数据重算各用户的存储用量（每天凌晨也会自动执行）"

    def handle(self, *args: Any, **options: Any) -> None:
        changed = recalculate_storage_used()
        if not changed:
            self.stdout.write("各用户的存储用量都是准确的")
        for username, (old, new) in changed.items():
            self.stdout.write(f"{username}：{old} → {new} 字节")
