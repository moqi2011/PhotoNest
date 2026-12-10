import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 备份范围（B-2）：全部照片，或勾选的相簿（用户建的相簿与个人收藏、截屏等系统分类）。
///
/// 改动先留在页面里，点“保存”才交给原生：原生在范围改变时会按新范围重新扫描，不能每点一下就重来一次。
class ScopePage extends ConsumerStatefulWidget {
  const ScopePage({super.key, required this.initial});

  final BackupScopeData initial;

  @override
  ConsumerState<ScopePage> createState() => _ScopePageState();
}

class _ScopePageState extends ConsumerState<ScopePage> {
  late bool _allPhotos = widget.initial.allPhotos;
  late final Set<String> _selected = widget.initial.albumIds.toSet();

  bool get _changed =>
      _allPhotos != widget.initial.allPhotos || (!_allPhotos && !_sameSet(_selected, widget.initial.albumIds.toSet()));

  bool get _canSave => _changed && (_allPhotos || _selected.isNotEmpty);

  static bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);

  Future<void> _save() async {
    // 已经不存在的相簿（在系统相册里删掉了）不再保存；相簿还没读出来时原样保存
    final albums = ref.read(albumsProvider).value;
    final existing = albums?.map((a) => a.id).toSet();
    final ids = _selected.where((id) => existing == null || existing.contains(id)).toList();
    await ref
        .read(settingsProvider.notifier)
        .change((s) => s.scope = BackupScopeData(allPhotos: _allPhotos, albumIds: _allPhotos ? [] : ids));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final albums = ref.watch(albumsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('备份范围'),
        actions: [TextButton(onPressed: _canSave ? _save : null, child: const Text('保存'))],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          SectionGroup(
            footer: _allPhotos ? '备份“最近项目”中的所有照片和视频，包括以后新拍的。' : '只备份所选相簿中的照片和视频；新拍的照片不在这些相簿里时不会备份。同一张照片在多个相簿中只备份一次。',
            children: [
              _CheckRow(title: '全部照片', checked: _allPhotos, onTap: () => setState(() => _allPhotos = true)),
              _CheckRow(
                title: '选择的相簿',
                subtitle: _allPhotos ? null : (_selected.isEmpty ? '请至少选择一个相簿' : '已选择 ${_selected.length} 个'),
                warning: _selected.isEmpty,
                checked: !_allPhotos,
                onTap: () => setState(() => _allPhotos = false),
              ),
            ],
          ),
          if (!_allPhotos)
            ...albums.when(
              loading: () => [
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(errorText(error), textAlign: TextAlign.center),
                ),
              ],
              data: _albumGroups,
            ),
        ],
      ),
    );
  }

  List<Widget> _albumGroups(List<AlbumInfo> albums) {
    if (albums.isEmpty) {
      return [const EmptyState(icon: Icons.photo_album_outlined, title: '没有相簿')];
    }
    Widget group(String title, Iterable<AlbumInfo> items) => SectionGroup(
      title: title,
      children: [
        for (final album in items)
          _AlbumRow(
            album: album,
            checked: _selected.contains(album.id),
            onTap: () => setState(() {
              if (!_selected.remove(album.id)) _selected.add(album.id);
            }),
          ),
      ],
    );
    final user = albums.where((a) => !a.isSmart);
    final smart = albums.where((a) => a.isSmart);
    return [if (user.isNotEmpty) group('我的相簿', user), if (smart.isNotEmpty) group('系统分类', smart)];
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.title,
    this.subtitle,
    this.warning = false,
    required this.checked,
    required this.onTap,
  });

  final String title;
  final String? subtitle;

  /// 副标题用红色（还没选相簿）
  final bool warning;
  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(title),
      subtitle: subtitle == null
          ? null
          : Text(subtitle!, style: warning ? TextStyle(color: Theme.of(context).colorScheme.error) : null),
      trailing: checked ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary) : null,
      selected: checked,
      selectedColor: Theme.of(context).colorScheme.onSurface,
      onTap: onTap,
    );
  }
}

class _AlbumRow extends ConsumerWidget {
  const _AlbumRow({required this.album, required this.checked, required this.onTap});

  final AlbumInfo album;
  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: _Cover(coverId: album.coverId, smart: album.isSmart),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${album.count} 项'),
      trailing: Icon(
        checked ? Icons.check_circle : Icons.circle_outlined,
        color: checked ? scheme.primary : scheme.outlineVariant,
      ),
      onTap: onTap,
    );
  }
}

/// 相簿封面：本机读取的缩略图，没有时显示图标
class _Cover extends ConsumerWidget {
  const _Cover({required this.coverId, required this.smart});

  final String? coverId;
  final bool smart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final bytes = coverId == null ? null : ref.watch(thumbnailProvider(coverId!)).value;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.square(
        dimension: 44,
        child: bytes != null
            ? Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true)
            : ColoredBox(
                color: scheme.surfaceContainerHighest,
                child: Icon(smart ? Icons.folder_special_outlined : Icons.photo_album_outlined, color: scheme.outline),
              ),
      ),
    );
  }
}
