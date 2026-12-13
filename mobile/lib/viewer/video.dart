import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../albums/tiles.dart' show formatDuration;
import '../native/bridge.dart';
import '../state.dart';

/// 视频的原文件（服务端还没有 1080p 转码，M3）：要带 Token，Nginx 支持 Range，可以拖动进度。
/// Access Token 15 分钟有效：每次开始播放时取一次（快过期时原生先刷新）
Future<(Uri, Map<String, String>)> originalVideo(WidgetRef ref, String assetId) async {
  final native = ref.read(nativeProvider);
  final token = await native.session.accessToken(false);
  final url = resolveServerUrl(ref, '/api/v1/assets/$assetId/files/original?inline=true');
  if (url == null) throw StateError('还没有登录');
  return (Uri.parse(url), {'Authorization': 'Bearer $token'});
}

/// 播放失败的提示：Linux 调试时没有视频插件
String videoErrorText(Object error) =>
    error is MissingPluginException ? '这个平台不能播放视频' : '播放失败：${error is PlatformException ? error.message : error}';

/// 视频页：先是封面与播放按钮，点了才开始加载；[showControls] 时下方显示进度条与播放 / 暂停（随上下两栏显示 / 隐藏）。
/// [active] 为 false（翻到别的页）时暂停
class VideoSlide extends ConsumerStatefulWidget {
  const VideoSlide({
    super.key,
    required this.asset,
    required this.poster,
    required this.active,
    required this.showControls,
  });

  final CloudAsset asset;
  final Widget poster;
  final bool active;
  final bool showControls;

  @override
  ConsumerState<VideoSlide> createState() => _VideoSlideState();
}

class _VideoSlideState extends ConsumerState<VideoSlide> {
  VideoPlayerController? _controller;
  var _loading = false;
  String? _error;

  @override
  void didUpdateWidget(VideoSlide old) {
    super.didUpdateWidget(old);
    if (!widget.active && old.active) _controller?.pause();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final existing = _controller;
    if (existing != null) {
      await existing.play();
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    VideoPlayerController? controller;
    try {
      final (uri, headers) = await originalVideo(ref, widget.asset.id);
      controller = VideoPlayerController.networkUrl(uri, httpHeaders: headers);
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      controller.addListener(_onTick);
      setState(() {
        _controller = controller;
        _loading = false;
      });
      await controller.play();
    } catch (error) {
      await controller?.dispose();
      if (mounted) {
        setState(() {
          _loading = false;
          _error = videoErrorText(error);
        });
      }
    }
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  void _toggle() {
    final c = _controller;
    if (c == null) {
      _start();
    } else if (c.value.isPlaying) {
      c.pause();
    } else {
      // 播完了从头开始
      if (c.value.position >= c.value.duration) c.seekTo(Duration.zero);
      c.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final value = c?.value;
    final playing = value?.isPlaying ?? false;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (c == null || !(value?.isInitialized ?? false))
          Center(child: widget.poster)
        else
          Center(
            child: AspectRatio(aspectRatio: value!.aspectRatio, child: VideoPlayer(c)),
          ),
        if (!playing)
          Center(
            child: _loading
                ? const CupertinoActivityIndicator(radius: 16, color: CupertinoColors.white)
                : GestureDetector(
                    key: const ValueKey('video-play'),
                    onTap: _start,
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: const BoxDecoration(color: Color(0x66000000), shape: BoxShape.circle),
                      child: const Icon(CupertinoIcons.play_fill, size: 32, color: CupertinoColors.white),
                    ),
                  ),
          ),
        if (_error case final error?)
          Positioned(
            left: 24,
            right: 24,
            bottom: MediaQuery.paddingOf(context).bottom + 120,
            child: Text(
              error,
              key: const ValueKey('video-error'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: CupertinoColors.white, fontSize: 14),
            ),
          ),
        if (c != null && value != null && value.isInitialized && widget.showControls)
          Positioned(
            left: 0,
            right: 0,
            bottom: MediaQuery.paddingOf(context).bottom + 56,
            child: _Controls(controller: c, onToggle: _toggle),
          ),
      ],
    );
  }
}

/// 播放 / 暂停、进度条（可拖动）、当前时间与总时长
class _Controls extends StatefulWidget {
  const _Controls({required this.controller, required this.onToggle});

  final VideoPlayerController controller;
  final VoidCallback onToggle;

  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  /// 拖动进度条时的位置（毫秒），松手后才跳转
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final value = widget.controller.value;
    final total = value.duration.inMilliseconds.toDouble();
    final position = _dragging ?? value.position.inMilliseconds.toDouble().clamp(0, total).toDouble();
    const style = TextStyle(color: CupertinoColors.white, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          CupertinoButton(
            key: const ValueKey('video-toggle'),
            padding: const EdgeInsets.all(8),
            onPressed: widget.onToggle,
            child: Icon(
              value.isPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
              color: CupertinoColors.white,
            ),
          ),
          Text(formatDuration(position.round()), style: style),
          Expanded(
            child: CupertinoSlider(
              key: const ValueKey('video-progress'),
              value: total == 0 ? 0 : position,
              max: total == 0 ? 1 : total,
              activeColor: CupertinoColors.white,
              onChangeStart: (v) => setState(() => _dragging = v),
              onChanged: (v) => setState(() => _dragging = v),
              onChangeEnd: (v) async {
                await widget.controller.seekTo(Duration(milliseconds: v.round()));
                if (mounted) setState(() => _dragging = null);
              },
            ),
          ),
          Text(formatDuration(total.round()), style: style),
        ],
      ),
    );
  }
}

/// Live Photo：按住播放配对的视频（服务端转码好的 live，签名 URL），松开停止，前后淡入淡出（文档 07 第 5.3 节）。
/// 视频第一次按住时才加载，之后留着重复用
class LivePhotoLayer extends ConsumerStatefulWidget {
  const LivePhotoLayer({super.key, required this.asset, required this.child});

  final CloudAsset asset;
  final Widget child;

  @override
  ConsumerState<LivePhotoLayer> createState() => _LivePhotoLayerState();
}

class _LivePhotoLayerState extends ConsumerState<LivePhotoLayer> {
  VideoPlayerController? _controller;
  var _pressed = false;
  var _showing = false;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _press() async {
    final url = resolveServerUrl(ref, widget.asset.liveUrl);
    if (url == null) return;
    _pressed = true;
    unawaited(HapticFeedback.mediumImpact());
    var controller = _controller;
    try {
      if (controller == null) {
        controller = VideoPlayerController.networkUrl(Uri.parse(url));
        await controller.initialize();
        controller.addListener(_onTick);
        _controller = controller;
      }
      if (!_pressed || !mounted) return;
      await controller.seekTo(Duration.zero);
      await controller.play();
      setState(() => _showing = true);
    } catch (error) {
      if (mounted) setState(() => _showing = false);
    }
  }

  void _onTick() {
    final c = _controller;
    // 播完了也淡出（不循环）
    if (c != null && _showing && !c.value.isPlaying && c.value.position >= c.value.duration) _release();
  }

  void _release() {
    _pressed = false;
    _controller?.pause();
    if (mounted && _showing) setState(() => _showing = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return GestureDetector(
      onLongPressStart: (_) => _press(),
      onLongPressEnd: (_) => _release(),
      onLongPressCancel: _release,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (c != null && c.value.isInitialized)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  key: const ValueKey('live-video'),
                  opacity: _showing ? 1 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: FittedBox(
                    fit: BoxFit.contain,
                    child: SizedBox(width: c.value.size.width, height: c.value.size.height, child: VideoPlayer(c)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
