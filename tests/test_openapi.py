"""OpenAPI 文档（开发计划 M1a 第 3 周：冻结 v0.1 接口）。

iOS 与 Web 的客户端代码由 docs/api/openapi.yaml 生成。接口有任何变化，这个测试都会失败，
提醒确认改动是有意的，并重新导出：

    scripts/export-openapi.sh
"""

from pathlib import Path

from django.conf import settings
from django.core.management import call_command

SCHEMA_FILE = Path(settings.BASE_DIR) / "docs" / "api" / "openapi.yaml"


def test_schema_has_no_warnings_and_matches_committed(tmp_path):
    generated = tmp_path / "openapi.yaml"
    # --fail-on-warn：operationId 冲突、无法推断类型等问题直接失败
    call_command("spectacular", "--validate", "--fail-on-warn", "--file", str(generated))
    assert generated.read_text() == SCHEMA_FILE.read_text(), (
        "接口与 docs/api/openapi.yaml 不一致；确认改动是有意的后运行 scripts/export-openapi.sh"
    )
