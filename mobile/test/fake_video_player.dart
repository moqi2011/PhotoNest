import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 测试用的视频播放：记录打开的地址与请求头、播放 / 暂停，初始化后马上就绪（10 秒、1920×1080）
class FakeVideoPlayer extends VideoPlayerPlatform {
  final opened = <DataSource>[];
  final playing = <int, bool>{};
  final positions = <int, Duration>{};
  final _events = <int, StreamController<VideoEvent>>{};
  var _next = 0;

  static FakeVideoPlayer install() {
    final fake = FakeVideoPlayer();
    VideoPlayerPlatform.instance = fake;
    return fake;
  }

  bool isPlaying(int index) => playing[index] ?? false;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _next++;
    opened.add(options.dataSource);
    final events = _events[id] = StreamController<VideoEvent>();
    scheduleMicrotask(
      () => events.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 10),
          size: const Size(1920, 1080),
        ),
      ),
    );
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    await _events.remove(playerId)?.close();
  }

  @override
  Future<void> play(int playerId) async => playing[playerId] = true;

  @override
  Future<void> pause(int playerId) async => playing[playerId] = false;

  @override
  Future<void> seekTo(int playerId, Duration position) async => positions[playerId] = position;

  @override
  Future<Duration> getPosition(int playerId) async => positions[playerId] ?? Duration.zero;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      ColoredBox(key: ValueKey('video-view-${options.playerId}'), color: const Color(0xFF000000));
}
