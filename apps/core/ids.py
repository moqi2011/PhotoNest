"""UUIDv7 主键（文档 03 第 5.1 节：有序、索引友好、不可遍历）。

Python 3.12 标准库没有 uuid7()，这里用 uuid-utils 生成，并转换为标准库的 uuid.UUID，
以便 Django UUIDField 直接使用。升级到 Python 3.14 后可改为 uuid.uuid7。
"""

import uuid

from uuid_utils.compat import uuid7 as _uuid7


def uuid7() -> uuid.UUID:
    return _uuid7()
