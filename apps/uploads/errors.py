from rest_framework import status

from apps.core.exceptions import APIError


class AssetExists(APIError):
    status_code = status.HTTP_409_CONFLICT
    default_code = "asset_exists"
    default_detail = "这张照片已经备份过"


class QuotaExceeded(APIError):
    status_code = status.HTTP_507_INSUFFICIENT_STORAGE
    default_code = "quota_exceeded"
    default_detail = "存储空间已超出配额"


class UploadNotPending(APIError):
    status_code = status.HTTP_409_CONFLICT
    default_code = "upload_not_pending"
    default_detail = "上传会话已结束，请重新创建"


class UnknownFileRole(APIError):
    status_code = status.HTTP_404_NOT_FOUND
    default_code = "upload_file_not_found"
    default_detail = "上传会话中没有这个文件"


class InvalidChunk(APIError):
    status_code = status.HTTP_400_BAD_REQUEST
    default_code = "invalid_chunk"
    default_detail = "分片序号或大小不正确"


class UploadIncomplete(APIError):
    status_code = status.HTTP_409_CONFLICT
    default_code = "upload_incomplete"
    default_detail = "还有分片没有上传"


class UploadHashMismatch(APIError):
    status_code = status.HTTP_422_UNPROCESSABLE_ENTITY
    default_code = "upload_hash_mismatch"
    default_detail = "文件校验失败，请重新上传"
