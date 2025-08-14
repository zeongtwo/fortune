import 'dart:async';
import 'package:app_links/app_links.dart';

typedef OnInvite = Future<void> Function(Uri uri);

class DeepLinkService {
  late final AppLinks _appLinks;
  StreamSubscription<Uri>? _sub;

  // 초기/스트림에서 같은 URI가 두 번 들어오는 경우가 있어 간단히 중복 방지
  String? _lastHandled;

  Future<void> init(OnInvite onInvite) async {
    _appLinks = AppLinks();

    // (A) 앱이 '링크로 시작'된 경우
    final initial = await _appLinks.getInitialLink();
    if (initial != null) {
      await _handle(initial, onInvite, source: 'initial');
    }

    // (B) 실행 중 들어오는 링크 (일부 기기/OS에서 초기 링크도 다시 내려올 수 있음)
    _sub = _appLinks.uriLinkStream.listen((uri) async {
      await _handle(uri, onInvite, source: 'stream');
    });
  }

  Future<void> _handle(Uri uri, OnInvite onInvite, {String source = ''}) async {
    final isCustom = uri.scheme == 'abcd1234' && uri.host == 'fortune';

    final isSameHost = uri.scheme == 'https' && uri.host == 'abc123-2580c.web.app';
    final hasInviteParam = uri.queryParameters.containsKey('inviteCode') ||
        uri.queryParameters.containsKey('inviter') ||
        uri.queryParameters.containsKey('code');
    final isFortunePath = uri.pathSegments.isNotEmpty && uri.pathSegments.first == 'fortune';

// ✅ 호스트가 같고 초대 파라미터가 있거나, /fortune 경로면 허용
    final isHttps = isSameHost && (hasInviteParam || isFortunePath);

    if (!(isCustom || isHttps)) {
      return;
    }

    // --- 중복 처리 (같은 URI 연속 수신 방지) ---
    final key = uri.toString();
    if (_lastHandled == key) return;
    _lastHandled = key;

    // print('[DeepLink] $source -> $uri');
    await onInvite(uri);
  }

  void dispose() => _sub?.cancel();
}
