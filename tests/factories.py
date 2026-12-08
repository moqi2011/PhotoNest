import hashlib
import os
from collections.abc import Sequence
from datetime import datetime, timedelta
from datetime import timezone as dt_timezone

import factory
from django.utils import timezone

from apps.accounts.models import Device, User
from apps.core import storage
from apps.library.models import Asset, AssetFile, Blob, Derivative

DEFAULT_PASSWORD = "correct-horse-battery"


class UserFactory(factory.django.DjangoModelFactory[User]):
    class Meta:
        model = User

    username = factory.Sequence(lambda n: f"user{n}")
    display_name = factory.Sequence(lambda n: f"用户{n}")
    password = factory.django.Password(DEFAULT_PASSWORD)


class DeviceFactory(factory.django.DjangoModelFactory[Device]):
    class Meta:
        model = Device

    user = factory.SubFactory(UserFactory)
    name = factory.Sequence(lambda n: f"iPhone {n}")
    model = "iPhone17,1"
    os_version = "26.1"
    app_version = "0.1.0"


def library_asset(
    user: User,
    taken_at: datetime | None = None,
    *,
    tz_offset: int = 480,
    type: str = "photo",
    roles: Sequence[str] = ("original",),
    derivatives: bool = True,
    write_files: bool = False,
    **fields: object,
) -> Asset:
    """直接建一条照片记录（不经过上传与媒体处理），用于浏览接口的测试。

    每个文件内容随机，Blob 不与其他照片共用。derivatives=True 时登记缩略图等派生文件
    （只写数据库，不生成文件）；write_files=True 时把原文件写入 originals。
    """
    taken = taken_at or timezone.now()
    tz = dt_timezone(timedelta(minutes=tz_offset))
    files: dict[str, Blob] = {}
    for role in roles:
        data = os.urandom(32)
        sha = hashlib.sha256(data).hexdigest()
        ext = "mov" if "video" in role else "heic"
        if write_files:
            path = storage.blob_path(sha, ext)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        mime = "video/quicktime" if ext == "mov" else "image/heic"
        files[role] = Blob.objects.create(sha256=sha, size=len(data), ext=ext, mime_type=mime)
    asset = Asset.objects.create(
        owner=user,
        type=type,
        primary_sha256=files["original"].sha256,
        original_filename=f"IMG_{Asset.objects.count():04d}.HEIC",
        taken_at=taken,
        taken_tz_offset=tz_offset,
        local_date=taken.astimezone(tz).date(),
        **fields,
    )
    for role, blob in files.items():
        AssetFile.objects.create(
            asset=asset, role=role, blob=blob, filename=f"IMG_{blob.sha256[:4]}.{blob.ext}"
        )
        if not derivatives:
            continue
        rel = storage.derived_relpath(blob.sha256)
        kinds = ["live_mp4"] if "video" in role else ["thumb", "preview"]
        for kind in kinds:
            name = {"thumb": "thumb.webp", "preview": "preview.webp", "live_mp4": "live.mp4"}[kind]
            Derivative.objects.create(blob=blob, kind=kind, path=f"{rel}/{name}")
    return asset
