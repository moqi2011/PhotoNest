import apps.core.ids
import django.db.models.deletion
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):

    initial = True

    dependencies = [
        ('library', '0001_initial'),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.CreateModel(
            name='Album',
            fields=[
                ('id', models.UUIDField(default=apps.core.ids.uuid7, editable=False, primary_key=True, serialize=False)),
                ('title', models.CharField(max_length=200)),
                ('description', models.TextField(blank=True)),
                ('sort_order', models.CharField(choices=[('taken_desc', '拍摄时间从新到旧'), ('taken_asc', '拍摄时间从旧到新'), ('added_desc', '最近添加在前')], default='taken_desc', max_length=20)),
                ('is_shared', models.BooleanField(default=False)),
                ('hide_location', models.BooleanField(default=False)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
                ('updated_at', models.DateTimeField(auto_now=True)),
                ('cover_asset', models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.SET_NULL, related_name='+', to='library.asset')),
                ('owner', models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name='albums', to=settings.AUTH_USER_MODEL)),
            ],
            options={
                'verbose_name': '相册',
                'verbose_name_plural': '相册',
            },
        ),
        migrations.CreateModel(
            name='AlbumAsset',
            fields=[
                ('id', models.UUIDField(default=apps.core.ids.uuid7, editable=False, primary_key=True, serialize=False)),
                ('added_at', models.DateTimeField(auto_now_add=True)),
                ('added_by', models.ForeignKey(null=True, on_delete=django.db.models.deletion.SET_NULL, related_name='+', to=settings.AUTH_USER_MODEL)),
                ('album', models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name='entries', to='albums.album')),
                ('asset', models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name='album_entries', to='library.asset')),
            ],
            options={
                'verbose_name': '相册照片',
                'verbose_name_plural': '相册照片',
            },
        ),
        migrations.AddIndex(
            model_name='album',
            index=models.Index(fields=['owner', '-updated_at'], name='album_owner_updated'),
        ),
        migrations.AddIndex(
            model_name='albumasset',
            index=models.Index(models.F('album'), models.OrderBy(models.F('added_at'), descending=True), models.OrderBy(models.F('id'), descending=True), name='albumasset_added'),
        ),
        migrations.AddConstraint(
            model_name='albumasset',
            constraint=models.UniqueConstraint(fields=('album', 'asset'), name='albumasset_unique'),
        ),
    ]
