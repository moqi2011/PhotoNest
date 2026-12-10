import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 登录：内网地址、外网地址（可选）、用户名、密码。原生探测地址并保存凭据（文档 07 第 3 节）。
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key, this.initial});

  /// 上次登录用的地址与用户名
  final SessionInfo? initial;

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  late final _lan = TextEditingController(text: widget.initial?.lanUrl ?? '');
  late final _wan = TextEditingController(text: widget.initial?.wanUrl ?? '');
  late final _username = TextEditingController(text: widget.initial?.username ?? '');
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  bool get _ready => _lan.text.trim().isNotEmpty && _username.text.trim().isNotEmpty && _password.text.isNotEmpty;

  @override
  void dispose() {
    for (final c in [_lan, _wan, _username, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_ready || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final wan = _wan.text.trim();
    try {
      await ref
          .read(sessionProvider.notifier)
          .login(
            LoginRequest(
              lanUrl: _lan.text.trim(),
              wanUrl: wan.isEmpty ? null : wan,
              username: _username.text.trim(),
              password: _password.text,
            ),
          );
    } catch (error) {
      if (mounted) setState(() => _error = errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(22),
                        child: Image.asset('assets/logo.png', width: 88, height: 88),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'PhotoNest',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: context.label),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '把照片备份到家里的服务器',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, color: context.secondaryLabel),
                    ),
                    const SizedBox(height: 12),
                    CupertinoFormSection.insetGrouped(
                      header: const SectionLabel('服务器'),
                      footer: const SectionLabel('在家时用内网地址直连；填了外网地址，出门时自动切换。'),
                      children: [
                        _field(const ValueKey('lan'), _lan, '内网', 'http://192.168.1.10:8080', TextInputType.url),
                        _field(const ValueKey('wan'), _wan, '外网', '可选，如 https://photos.example.com', TextInputType.url),
                      ],
                    ),
                    CupertinoFormSection.insetGrouped(
                      header: const SectionLabel('账号'),
                      children: [
                        _field(
                          const ValueKey('username'),
                          _username,
                          '用户名',
                          '必填',
                          TextInputType.text,
                          autofill: const [AutofillHints.username],
                        ),
                        _field(
                          const ValueKey('password'),
                          _password,
                          '密码',
                          '必填',
                          TextInputType.visiblePassword,
                          obscure: true,
                          autofill: const [AutofillHints.password],
                          onSubmitted: (_) => _submit(),
                        ),
                      ],
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(36, 0, 36, 8),
                        child: Text(_error!, style: TextStyle(fontSize: 14, color: context.destructive)),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                      child: CupertinoButton.filled(
                        onPressed: _ready && !_busy ? _submit : null,
                        child: _busy
                            ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                            : const Text('登录'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 左边是标签、右边是输入框的一行（iOS 表单）
  Widget _field(
    Key key,
    TextEditingController controller,
    String label,
    String placeholder,
    TextInputType keyboard, {
    bool obscure = false,
    Iterable<String>? autofill,
    ValueChanged<String>? onSubmitted,
  }) {
    return CupertinoTextFormFieldRow(
      key: key,
      prefix: SizedBox(width: 64, child: Text(label)),
      controller: controller,
      placeholder: placeholder,
      keyboardType: keyboard,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: autofill,
      textInputAction: onSubmitted == null ? TextInputAction.next : TextInputAction.done,
      onFieldSubmitted: onSubmitted,
      onChanged: (_) => setState(() {}),
    );
  }
}
