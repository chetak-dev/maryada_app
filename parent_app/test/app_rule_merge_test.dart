import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/app_rules_repository.dart';

void main() {
  group('mergeRules', () {
    test('no ruled package means no rule', () {
      expect(mergeRules([null, null]), isNull);
    });

    test('a single rule passes through unchanged', () {
      final r = mergeRules([
        null,
        const AppRuleData(blocked: true, dailyLimitMinutes: 30),
      ]);
      expect(r!.blocked, isTrue);
      expect(r.dailyLimitMinutes, 30);
      expect(r.bankingAllowed, isFalse);
    });

    test('a mixed group reads as blocked, not as the first package', () {
      final r = mergeRules([
        const AppRuleData(blocked: false),
        const AppRuleData(blocked: true),
      ]);
      expect(r!.blocked, isTrue);
    });

    test('the tightest daily limit wins and none is not a limit', () {
      final r = mergeRules([
        const AppRuleData(dailyLimitMinutes: 0),
        const AppRuleData(dailyLimitMinutes: 60),
        const AppRuleData(dailyLimitMinutes: 15),
      ]);
      expect(r!.dailyLimitMinutes, 15);
    });

    test('banking allowed on any package keeps the app available', () {
      final r = mergeRules([
        const AppRuleData(bankingAllowed: false),
        const AppRuleData(bankingAllowed: true),
      ]);
      expect(r!.bankingAllowed, isTrue);
    });
  });
}
