import 'package:cloud_firestore/cloud_firestore.dart';
import 'fortune_auth_service.dart';

class FortuneFirestoreService {
  static final _db = FirebaseFirestore.instance;

  // ===== 실시간 스트림 =====
  static Stream<DocumentSnapshot<Map<String, dynamic>>> streamUserDoc(String uid) {
    return _db.collection('users').doc(uid).snapshots();
  }

  static Stream<int> streamStampCount(String uid) {
    return streamUserDoc(uid).map((snap) {
      final data = snap.data();
      if (data == null) return 0;
      final raw = data['stampCount'];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      if (raw is String) return int.tryParse(raw) ?? 0;
      return 0;
    }).distinct();
  }

  static Stream<QuerySnapshot<Map<String, dynamic>>> streamLatestCoupon(String uid) {
    return _db
        .collection('coupons')
        .where('ownerUid', isEqualTo: uid)
        .orderBy('issuedAt', descending: true)
        .limit(1)
        .snapshots();
  }

  // ===== 유저 생성/동의 =====
  static Future<void> saveUserIfNew({
    required String name,
    required String birth, // yyyymmdd 권장
    required String gender,
  }) async {
    final uid = FortuneAuthService.getCurrentUid();
    if (uid == null) return;

    final ref = _db.collection('users').doc(uid);
    final snap = await ref.get();
    if (!snap.exists) {
      await ref.set({
        'name': name,
        'birth': birth,
        'gender': gender,
        'stampCount': 0,
        'lastDrawDate': null,
        'consent': {
          'isAgreed': true,
          'agreedAt': FieldValue.serverTimestamp(),
        },
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  static Future<void> saveOrUpdateUserConsent({
    required bool isAgreed,
    String? name,
    String? birth,
    String? gender,
  }) async {
    final uid = FortuneAuthService.getCurrentUid();
    if (uid == null) return;

    final ref = _db.collection('users').doc(uid);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      final now = FieldValue.serverTimestamp();

      if (!snap.exists) {
        if (isAgreed) {
          tx.set(ref, {
            'name': name ?? '',
            'birth': birth ?? '',
            'gender': gender ?? '',
            'stampCount': 0,
            'lastDrawDate': null,
            'consent': {'isAgreed': true, 'agreedAt': now},
            'createdAt': now,
            'updatedAt': now,
          });
        }
        return;
      }

      final data = <String, dynamic>{
        'consent': {'isAgreed': isAgreed, if (isAgreed) 'agreedAt': now},
        'updatedAt': now,
      };
      if (isAgreed) {
        if (name != null) data['name'] = name;
        if (birth != null) data['birth'] = birth;
        if (gender != null) data['gender'] = gender;
      }
      tx.set(ref, data, SetOptions(merge: true));
    });
  }

  // ===== 초대 리워드 =====

  /// 방문자 앱에서 호출: 같은 (inviter, invitee) 조합 1회만 기록 생성
  /// 👉 타인의 users 문서를 수정하지 않기 때문에 규칙에 걸리지 않음
  static Future<void> rewardInviteOnce({
    required String inviterUid,
    required String inviteeUid,
    String? source,
    bool debugAllowSelf = false, // 한 기기 테스트용(실서비스 false)
  }) async {
    if (!debugAllowSelf && inviterUid == inviteeUid) return; // 자기 자신 초대 방지

    final visitorsDoc = _db
        .collection('invites')
        .doc(inviterUid)
        .collection('visitors')
        .doc(inviteeUid);

    await _db.runTransaction((tx) async {
      final vSnap = await tx.get(visitorsDoc);
      if (vSnap.exists) return; // 이미 존재 → 중복 방지

      tx.set(visitorsDoc, {
        'inviterUid': inviterUid,
        'inviteeUid': inviteeUid, // ✅ 통일
        'src': source,
        'createdAt': FieldValue.serverTimestamp(),
        'claimed': false, // 최초 생성은 미수령
      });
    });
  }

  /// 초대한 사람 앱에서 호출: 내 미클레임 방문 기록을 수령(claim)하면서
  /// 스탬프 +1, 10개마다 쿠폰 발급. 반환값은 이번에 클레임한 건수.
  static Future<int> claimPendingInvitesAndIssueRewards({
    required String inviterUid,
    int batchSize = 10,
  }) async {
    // 1) 아직 claimed=false 인 방문 기록 조회
    final q = await _db
        .collection('invites')
        .doc(inviterUid)
        .collection('visitors')
        .where('claimed', isEqualTo: false)
        .orderBy('createdAt', descending: false)
        .limit(batchSize)
        .get();

    if (q.docs.isEmpty) return 0;

    var claimedCount = 0;

    // 2) 각 문서를 트랜잭션으로 안전하게 처리
    for (final doc in q.docs) {
      await _db.runTransaction((tx) async {
        final vRef = doc.reference;
        final fresh = await tx.get(vRef);
        if (!fresh.exists) return;

        final data = fresh.data() as Map<String, dynamic>;
        if (data['claimed'] == true) return; // 누가 먼저 처리했으면 스킵

        final inviterRef = _db.collection('users').doc(inviterUid);
        final inviterSnap = await tx.get(inviterRef);

        int current = 0;
        if (inviterSnap.exists) {
          final raw = inviterSnap.data()?['stampCount'];
          if (raw is int) current = raw;
          else if (raw is num) current = raw.toInt();
          else if (raw is String) current = int.tryParse(raw) ?? 0;
        } else {
          tx.set(inviterRef, {
            'stampCount': 0,
            'createdAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        }

        final next = current + 1;

        // A) 방문 기록 클레임
        tx.set(vRef, {
          'claimed': true,
          'claimedBy': inviterUid,
          'claimedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));

        // B) 스탬프 업데이트
        tx.update(inviterRef, {
          'stampCount': next,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        // C) 10개마다 쿠폰 발급 + 스탬프 초기화
        if (next % 10 == 0) {
          final couponRef = _db.collection('coupons').doc();
          tx.set(couponRef, {
            'ownerUid': inviterUid,
            'issuedAt': FieldValue.serverTimestamp(),
            'status': 'ISSUED',
          });
          tx.update(inviterRef, {'stampCount': 0});
        }

        claimedCount += 1;
      });
    }

    return claimedCount;
  }

  // ===== 운세 1일 1회 기록 =====
  static Future<void> setLastDrawDateToday() async {
    final uid = FortuneAuthService.getCurrentUid();
    if (uid == null) return;

    final now = DateTime.now();
    final ymd = "${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}";

    await _db.collection('users').doc(uid).set(
      {
        'lastDrawDate': ymd,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }
}
