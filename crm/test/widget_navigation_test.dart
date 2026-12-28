import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_crm/src/widget_navigation.dart';
import 'package:foorsa_crm/src/crm_shell.dart';

void main() {
  const inbox = WidgetNavigation.inbox;
  const achievements = WidgetNavigation.achievements;
  for (final route in [inbox, achievements]) {
    test('cold start and browser login retain $route once', () {
      final nav = WidgetNavigation();
      expect(nav.tap(route), isNull);
      expect(nav.session(false), isNull);
      nav.loading();
      expect(nav.session(true), route);
      expect(nav.session(true), isNull);
      expect(nav.tap(route), route);
      expect(belongsInOtherView(crmAddressFor(route)!, inChats: false),
          route == inbox);
    });
  }

  test('latest tap wins and old cards open the personal dashboard', () {
    final nav = WidgetNavigation();
    nav.tap(inbox);
    nav.tap('/achievements');
    expect(nav.session(true), achievements);
    nav.loading();
    nav.session(false, expiredAchievements: true);
    expect(nav.session(true), achievements);
    nav.session(false);
    nav.tap(achievements);
    nav.tap(inbox);
    expect(nav.session(true), inbox);
    nav.loading();
    nav.tap(inbox);
    expect(nav.tap('/attendance-check-in'), '/attendance-check-in');
    expect(nav.session(true), isNull);
  });
}
