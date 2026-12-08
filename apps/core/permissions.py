"""多用户隔离（文档 03 第 5 节）。

所有返回用户资源的视图都继承 OwnedQuerySetMixin，并实现 scope_queryset()。
禁止在视图中直接使用 Model.objects.all()；查不到的资源由 get_object() 返回 404，
不暴露资源是否存在。
"""

from typing import Any

from django.db.models import QuerySet


class OwnedQuerySetMixin:
    request: Any

    def scope_queryset(self, user: Any) -> QuerySet[Any]:
        """返回当前用户可以看到的查询集，例如 Asset.objects.owned_by(user)。"""
        raise NotImplementedError(f"{type(self).__name__} 必须实现 scope_queryset()")

    def get_queryset(self) -> QuerySet[Any]:
        return self.scope_queryset(self.request.user)
