from django.contrib import admin
from django.contrib.auth.admin import UserAdmin as BaseUserAdmin

from .models import Device, User


@admin.register(User)
class UserAdmin(BaseUserAdmin):
    list_display = ["username", "display_name", "is_staff", "is_active", "storage_used"]
    fieldsets = (
        *(BaseUserAdmin.fieldsets or ()),
        ("PhotoNest", {"fields": ("display_name", "storage_quota", "storage_used")}),
    )
    readonly_fields = ["storage_used"]


@admin.register(Device)
class DeviceAdmin(admin.ModelAdmin):
    list_display = ["name", "user", "model", "app_version", "last_seen_at", "revoked_at"]
    list_filter = ["revoked_at"]
    search_fields = ["name", "user__username"]
    readonly_fields = ["refresh_token_jti", "created_at", "last_seen_at"]
