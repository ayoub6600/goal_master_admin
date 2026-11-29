import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/manager_wallet/data/model/manager_wallet_response.dart';

WalletTransactionItem item(String description, {String type = 'balance'}) => WalletTransactionItem.fromJson({
      'id': 1,
      'amount': 30,
      'balance_type': 0,
      'direction': 'debit',
      'type': type,
      'description': description,
      'created_at': '2026-11-29 18:00:00',
    });

void main() {
  test('a `voice_plan:` debit reads «📞 اشتراك مساعد كابتن أيوب», never the raw code', () {
    final t = item('voice_plan:12');
    expect(t.isVoicePlan, isTrue);
    expect(t.displayTitle, '📞 اشتراك مساعد كابتن أيوب');
  });

  test('other rows keep their description, then the type, then a fallback', () {
    expect(item('دفعة حجز').displayTitle, 'دفعة حجز');
    expect(item('', type: 'transfer').displayTitle, 'transfer');
    expect(item('', type: '').displayTitle, 'عملية مالية');
    expect(item('voice:abc').isVoicePlan, isFalse);
  });
}
