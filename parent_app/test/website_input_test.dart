import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/website_input.dart';

void main() {
  test('email and invalid website rows are excluded without inventing hosts', () {
    for (final raw in ['abcdef@gmail.com', 'mailto:a@gmail.com', 'random words', 'file:///abc.com']) {
      expect(normalizeVisitedDomain(raw), isEmpty);
    }
    expect(normalizeVisitedDomain('https://www.example.org/path'), 'example.org');
  });
  test('legacy email blocks are hidden but normal website and search alerts stay', () {
    expect(isMalformedWebsiteBlock('Blocked abcdef@gmail.com (on your block list)'), isTrue);
    expect(isMalformedWebsiteBlock('Blocked example.org (content rule)'), isFalse);
    expect(isMalformedWebsiteBlock('Searched abcdef@gmail.com on Google'), isFalse);
  });
}