import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/app_rule.dart';

AppRule _rule({bool family = false, bool own = false}) => AppRule(
      packageName: 'com.example.game',
      appName: 'Game',
      color: Colors.indigo,
      blocked: own,
      blockedByFamily: family,
    );

void main() {
  test('turning a family-blocked app off for one child records an exception', () {
    final app = _rule(family: true);
    expect(app.effectivelyBlocked, isTrue);
    app.setBlockedForChild(false);
    expect(app.allowedForChild, isTrue);
    expect(app.blocked, isFalse);
    expect(app.effectivelyBlocked, isFalse);
  });

  test('turning it back on removes the exception', () {
    final app = _rule(family: true)..setBlockedForChild(false);
    app.setBlockedForChild(true);
    expect(app.allowedForChild, isFalse);
    expect(app.effectivelyBlocked, isTrue);
  });

  test('an exception also clears the child-level block', () {
    final app = _rule(family: true, own: true)..setBlockedForChild(false);
    expect(app.blocked, isFalse);
    expect(app.effectivelyBlocked, isFalse);
  });

  test('without a family block the switch is the child block', () {
    final app = _rule()..setBlockedForChild(true);
    expect(app.blocked, isTrue);
    expect(app.allowedForChild, isFalse);
    app.setBlockedForChild(false);
    expect(app.effectivelyBlocked, isFalse);
  });

  test('a child-level block stays blocked even with an exception flag', () {
    final app = _rule(family: true, own: true)..allowedForChild = true;
    expect(app.effectivelyBlocked, isTrue);
  });
}
