import django.contrib.postgres.fields
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ('accounts', '0001_initial'),
        ('library', '0001_initial'),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.RemoveIndex(
            model_name='asset',
            name='asset_timeline',
        ),
        migrations.AddField(
            model_name='asset',
            name='edited_fields',
            field=django.contrib.postgres.fields.ArrayField(base_field=models.CharField(max_length=30), blank=True, default=list),
        ),
        migrations.AddIndex(
            model_name='asset',
            index=models.Index(models.F('owner'), models.OrderBy(models.F('taken_at'), descending=True), models.OrderBy(models.F('id'), descending=True), condition=models.Q(('deleted_at__isnull', True)), name='asset_timeline'),
        ),
    ]
