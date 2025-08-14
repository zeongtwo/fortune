import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'event/firebase/firebase_options.dart';
import 'event/service/fortune_auth_service.dart';
import 'event/service/deep_link_service.dart';
import 'event/service/fortune_firestore_service.dart';

import 'event/pages/start_page.dart';
import 'event/pages/coupons_page.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    await FortuneAuthService.ensureSignedIn();
    // ignore: avoid_print
    print("✅ Firebase 초기화 및 익명 로그인 성공");
  } catch (e, stacktrace) {
    // ignore: avoid_print
    print("🔥 Firebase 초기화 중 오류 발생: $e");
    // ignore: avoid_print
    print(stacktrace);
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: '운세 이벤트 테스트',
      debugShowCheckedModeBanner: false,
      home: DeepLinkHost(), // ✅ 딥링크 초기화/라우팅 호스트
    );
  }
}

/// ✅ 앱 전역에서 딥링크를 초기화/수신하는 호스트
class DeepLinkHost extends StatefulWidget {
  const DeepLinkHost({super.key});

  @override
  State<DeepLinkHost> createState() => _DeepLinkHostState();
}

class _DeepLinkHostState extends State<DeepLinkHost> {
  final _deepLinks = DeepLinkService();
  bool _navigatedFromLink = false; // 중복 이동 방지

  @override
  void initState() {
    super.initState();
    _deepLinks.init((uri) async {
      // 1) 네비게이션 전에 로그인 보장
      await FortuneAuthService.ensureSignedIn();

      // 2) 파라미터 통합 (inviter/code/inviteCode)
      final inviter   = uri.queryParameters['inviter'];
      final code      = uri.queryParameters['code'] ?? uri.queryParameters['inviteCode'];
      final inviterOrCode = inviter ?? code;

      // 3) 프레임 이후 한 번만 이동
      if (!_navigatedFromLink) {
        _navigatedFromLink = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const StartPage(),
              settings: RouteSettings(
                name: '/event/fortune',
                arguments: {
                  'fromDeepLink': true,
                  'inviter': inviterOrCode,
                  'raw': uri.toString(),
                },
              ),
            ),
          );
        });
      }
    });
  }

  @override
  void dispose() {
    _deepLinks.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const MainMenuPage();
}

/// 메인 메뉴 (진입 시 인바이터 보상 클레임 자동 동기화)
class MainMenuPage extends StatefulWidget {
  const MainMenuPage({super.key});

  @override
  State<MainMenuPage> createState() => _MainMenuPageState();
}

class _MainMenuPageState extends State<MainMenuPage> {
  int _stampCount = 0;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _loadAndSync();
  }

  Future<void> _loadAndSync() async {
    setState(() => _syncing = true);

    // 로그인 보장
    final me = await FortuneAuthService.ensureSignedIn();
    if (me != null) {
      // 1) 미수령 초대 보상 클레임(인바이터 입장)
      final claimed = await FortuneFirestoreService.claimPendingInvitesAndIssueRewards(
        inviterUid: me,
        batchSize: 10,
      );

      // 2) 내 스탬프 수 재로딩
      final doc = await FirebaseFirestore.instance.collection('users').doc(me).get();
      final cnt = (doc.data()?['stampCount'] ?? 0);
      setState(() {
        _stampCount = cnt is int ? cnt : int.tryParse('$cnt') ?? 0;
      });

      if (!mounted) return;
      if (claimed > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('초대 보상 $claimed건 반영 완료!')),
        );
      }
    }

    if (mounted) setState(() => _syncing = false);
  }

  Future<int> _fetchStampCount() async {
    final uid = FortuneAuthService.getCurrentUid();
    if (uid == null) return 0;
    final doc = await FirebaseFirestore.instance.collection('users').doc(uid).get();
    if (doc.exists) {
      final v = doc.data()?['stampCount'] ?? 0;
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? 0;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final syncing = _syncing ? ' (동기화 중...)' : '';
    return Scaffold(
      appBar: AppBar(title: Text("이벤트 메인$syncing")),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text("현재 스탬프: $_stampCount", style: const TextStyle(fontSize: 16)),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const StartPage()),
                );
              },
              child: const Text("운세 이벤트 시작"),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () async {
                final count = await _fetchStampCount();
                if (!context.mounted) return;
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CouponsPage(
                      stampCount: count,
                      onFull: () {
                        // ignore: avoid_print
                        print("🎉 쿠폰 발급!");
                      },
                    ),
                  ),
                );
              },
              child: const Text("쿠폰함 보기"),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _loadAndSync,
              child: const Text("초대 보상 다시 동기화"),
            ),
          ],
        ),
      ),
    );
  }
}
