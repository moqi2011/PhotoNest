import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 自动备份的范围（B-2）：全部照片，或勾选的相簿（用户建的相簿与个人收藏、截屏等系统分类）。
/// 范围外的照片仍可在相册中手动添加。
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
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: const Text('备份范围'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: _canSave ? _save : null,
          child: const Text('保存', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
      child: ListView(
        children: [
          Section(
            footer: _allPhotos
                ? '自动备份“最近项目”中的所有照片和视频，包括以后新拍的。'
                : '只自动备份所选相簿中的照片和视频；新拍的照片不在这些相簿里时不会自动备份，但仍可在相册中手动添加。同一张照片在多个相簿中只备份一次。',
            children: [
              _CheckTile(title: '全部照片', checked: _allPhotos, onTap: () => setState(() => _allPhotos = true)),
              _CheckTile(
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
                  child: Center(child: CupertinoActivityIndicator()),
                ),
              ],
              error: (error, _) => [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(errorText(error), textAlign: TextAlign.center),
                ),
              ],
              data: _albumSections,
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  List<Widget> _albumSections(List<AlbumInfo> albums) {
    if (albums.isEmpty) {
      return [const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '没有相簿')];
    }
    Widget section(String header, Iterable<AlbumInfo> items) => Section(
      header: header,
      leadingWidth: 44 + 16, // 封面与间距
      children: [
        for (final album in items)
          _AlbumTile(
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
    return [if (user.isNotEmpty) section('我的相簿', user), if (smart.isNotEmpty) section('系统分类', smart)];
  }
}

/// 单选的一行：选中时右侧是对勾（iOS 设置里的选择列表）
class _CheckTile extends StatelessWidget {
  const _CheckTile({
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
    return CupertinoListTile(
      title: Text(title),
      subtitle: subtitle == null
          ? null
          : Text(subtitle!, style: warning ? TextStyle(color: context.destructive) : null),
      trailing: checked ? Icon(CupertinoIcons.checkmark_alt, color: context.tint) : null,
      onTap: onTap,
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile({required this.album, required this.checked, required this.onTap});

  final AlbumInfo album;
  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return CupertinoListTile(
      leadingSize: 44,
      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 14, 8),
      leading: _Cover(coverId: album.coverId, smart: album.isSmart),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${album.count} 项'),
      trailing: Icon(
        checked ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
        color: checked ? context.tint : context.tertiaryLabel,
        size: 24,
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
    final bytes = coverId == null ? null : ref.watch(thumbnailProvider(coverId!)).value;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox.square(
        dimension: 44,
        child: bytes != null
            ? Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true)
            : ColoredBox(
                color: context.resolve(CupertinoColors.tertiarySystemFill),
                child: Icon(
                  smart ? CupertinoIcons.star_fill : CupertinoIcons.photo,
                  color: context.tertiaryLabel,
                  size: 22,
                ),
              ),
      ),
    );
  }
}
