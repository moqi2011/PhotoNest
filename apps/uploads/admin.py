from django.contrib import admin

from .models import UploadFile, UploadSession


class UploadFileInline(admin.TabularInline):
    model = UploadFile
    extra = 0
    can_delete = False
    readonly_fields = ["role", "sha256", "size", "filename", "mime_type"]


@admin.register(UploadSession)
class UploadSessionAdmin(admin.ModelAdmin):
    list_display = ["id", "owner", "asset_type", "status", "created_at", "expires_at"]
    list_filter = ["status"]
    readonly_fields = ["primary_sha256", "asset_meta", "asset", "device"]
    inlines = [UploadFileInline]
