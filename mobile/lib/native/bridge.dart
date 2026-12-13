import 'dart:async';

import 'native.g.dart';

export 'native.g.dart';

/// 原生接口（文档 07 第 4 节）。在 iOS 上是 Pigeon 生成的实现；在 Linux 上调试界面与测试时换成假实现（fake.dart）。
class NativeBridge {
  NativeBridge({
    required this.session,
    required this.backup,
    required this.cloud,
    required this.library,
    required this.diagnostics,
    required this.preferences,
    required this.events,
  });

  /// iOS：通过平台通道调用 Swift（ios/Runner/Native）
  factory NativeBridge.platform() {
    final events = NativeEventsHub();
    NativeEvents.setUp(events);
    return NativeBridge(
      session: SessionApi(),
      backup: BackupApi(),
      cloud: CloudApi(),
      library: LibraryApi(),
      diagnostics: DiagnosticsApi(),
      preferences: PreferencesApi(),
      events: events,
    );
  }

  final SessionApi session;
  final BackupApi backup;
  final CloudApi cloud;
  final LibraryApi library;
  final DiagnosticsApi diagnostics;
  final PreferencesApi preferences;
  final NativeEventsHub events;
}

/// 原生推送的事件，转成 Dart 的广播流
class NativeEventsHub implements NativeEvents {
  final _snapshots = StreamController<BackupSnapshot>.broadcast();
  final _sessions = StreamController<SessionInfo?>.broadcast();
  final _authorizations = StreamController<PhotoAuthorization>.broadcast();

  Stream<BackupSnapshot> get snapshots => _snapshots.stream;
  Stream<SessionInfo?> get sessions => _sessions.stream;
  Stream<PhotoAuthorization> get authorizations => _authorizations.stream;

  @override
  void onSnapshot(BackupSnapshot snapshot) => _snapshots.add(snapshot);

  @override
  void onSessionChanged(SessionInfo? session) => _sessions.add(session);

  @override
  void onAuthorizationChanged(PhotoAuthorization authorization) => _authorizations.add(authorization);
}
