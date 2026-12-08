from django.db import models

from .ids import uuid7


class UUIDModel(models.Model):
    """对外暴露的模型都以 UUIDv7 为主键，不使用自增 ID。"""

    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)

    class Meta:
        abstract = True


class TimestampedModel(models.Model):
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        abstract = True
