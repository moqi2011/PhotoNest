"""分页（文档 04 第 3.1 节）。

会持续新增数据的列表（时间线、相册内容）用游标分页：按 (排序字段, id) 做 keyset 查询，
新上传的照片不会让翻页出现重复或遗漏，翻到第几页都只走一次索引范围扫描。
其他列表用 page/page_size。
"""

from __future__ import annotations

import base64
import binascii
import json
from dataclasses import dataclass
from datetime import date, datetime
from typing import Any
from uuid import UUID

from django.db.models import Q, QuerySet
from django.utils.dateparse import parse_date, parse_datetime
from rest_framework.pagination import PageNumberPagination

from .exceptions import APIError


class InvalidCursor(APIError):
    default_code = "invalid_cursor"
    default_detail = "游标无效，请从第一页重新加载"


@dataclass(frozen=True)
class KeysetPage:
    items: list[Any]
    next_cursor: str | None


def _encode_value(value: Any) -> Any:
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    return value


def _decode_value(value: Any, sample_type: str) -> Any:
    if not isinstance(value, str):
        raise InvalidCursor()
    if sample_type == "datetime":
        parsed: Any = parse_datetime(value)
    elif sample_type == "date":
        parsed = parse_date(value)
    else:
        parsed = value
    if parsed is None:
        raise InvalidCursor()
    return parsed


def encode_cursor(key: Any, pk: UUID) -> str:
    raw = json.dumps([_encode_value(key), str(pk)], separators=(",", ":")).encode()
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def decode_cursor(cursor: str, key_type: str) -> tuple[Any, UUID]:
    try:
        raw = base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4))
        key, pk = json.loads(raw)
        return _decode_value(key, key_type), UUID(pk)
    except (binascii.Error, ValueError, TypeError) as exc:
        raise InvalidCursor() from exc


def keyset_paginate(
    queryset: QuerySet[Any],
    *,
    key: str,
    key_type: str,
    descending: bool,
    cursor: str | None,
    page_size: int,
    pk: str = "id",
) -> KeysetPage:
    """按 (key, pk) 排序取一页。key 不能为空值；key_type 为 datetime / date。

    索引需要包含 (key, pk) 且方向一致，例如时间线的 (owner, taken_at DESC, id DESC)。
    """
    order = [f"-{key}", f"-{pk}"] if descending else [key, pk]
    queryset = queryset.order_by(*order)
    if cursor:
        last_key, last_pk = decode_cursor(cursor, key_type)
        op = "lt" if descending else "gt"
        bound = "lte" if descending else "gte"
        # 冗余的 key <= last_key 让 PostgreSQL 直接用索引做范围扫描
        queryset = queryset.filter(
            Q(**{f"{key}__{bound}": last_key}),
            Q(**{f"{key}__{op}": last_key}) | Q(**{key: last_key, f"{pk}__{op}": last_pk}),
        )
    items = list(queryset[: page_size + 1])
    next_cursor = None
    if len(items) > page_size:
        items = items[:page_size]
        last = items[-1]
        next_cursor = encode_cursor(_attr(last, key), _attr(last, pk))
    return KeysetPage(items, next_cursor)


def _attr(obj: Any, path: str) -> Any:
    for part in path.split("__"):
        obj = getattr(obj, part)
    return obj


def page_size_param(value: str | None, default: int, maximum: int) -> int:
    if value in (None, ""):
        return default
    try:
        size = int(value)
    except ValueError as exc:
        raise APIError("page_size 应为整数", code="validation_error") from exc
    return max(1, min(size, maximum))


class StandardPagination(PageNumberPagination):
    page_size = 50
    page_size_query_param = "page_size"
    max_page_size = 200
