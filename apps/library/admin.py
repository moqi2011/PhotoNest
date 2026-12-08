from django.contrib import admin

from .models import Asset, AssetFile, Blob


class AssetFileInline(admin.TabularInline):
    model = AssetFile
    extra = 0
    readonly_fields = ["role", "blob", "filename", "created_at"]
    can_delete = False


@admin.register(Asset)
class AssetAdmin(admin.ModelAdmin):
    list_display = ["original_filename", "owner", "type", "taken_at", "deleted_at"]
    list_filter = ["type", "owner"]
    search_fields = ["original_filename", "primary_sha256"]
    readonly_fields = ["primary_sha256", "cloud_identifier", "uploaded_from", "created_at"]
    inlines = [AssetFileInline]


@admin.register(Blob)
class BlobAdmin(admin.ModelAdmin):
    list_display = ["sha256", "size", "mime_type", "created_at", "verified_at"]
    search_fields = ["sha256"]
