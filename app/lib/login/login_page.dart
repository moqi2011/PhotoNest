import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(22),
                        child: Image.asset('assets/logo.png', width: 96, height: 96),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text('PhotoNest', textAlign: TextAlign.center, style: theme.textTheme.headlineMedium),
                    const SizedBox(height: 4),
                    Text(
                      '把照片备份到家里的服务器',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 32),
                    _Section(
                      title: '服务器',
                      footer: '在家时用内网地址直连；填了外网地址，出门时自动切换。',
                      children: [
                        _field(_lan, '内网地址', 'http://192.168.1.10:8080', TextInputType.url),
                        _field(_wan, '外网地址（可选）', 'https://photos.example.com:8443', TextInputType.url),
                      ],
                    ),
                    const SizedBox(height: 20),
                    _Section(
                      title: '账号',
                      children: [
                        _field(_username, '用户名', null, TextInputType.text, autofill: const [AutofillHints.username]),
                        _field(
                          _password,
                          '密码',
                          null,
                          TextInputType.visiblePassword,
                          obscure: true,
                          autofill: const [AutofillHints.password],
                          onSubmitted: (_) => _submit(),
                        ),
                      ],
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _ready && !_busy ? _submit : null,
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                      child: _busy
                          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('登录'),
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

  Widget _field(
    TextEditingController controller,
    String label,
    String? hint,
    TextInputType keyboard, {
    bool obscure = false,
    Iterable<String>? autofill,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboard,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: autofill,
      textInputAction: onSubmitted == null ? TextInputAction.next : TextInputAction.done,
      onSubmitted: onSubmitted,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    );
  }
}

/// 分组的输入框（iOS 设置那种白底圆角分组）
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children, this.footer});

  final String title;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 16, bottom: 6),
          child: Text(title, style: muted),
        ),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 16),
                children[i],
              ],
            ],
          ),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, top: 6),
            child: Text(footer!, style: muted),
          ),
      ],
    );
  }
}
