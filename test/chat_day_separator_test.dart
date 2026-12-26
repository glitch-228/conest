import 'package:conest/l10n/app_localizations.dart';
import 'package:conest/src/chat_day_separator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (locale, today, yesterday) in [
    (const Locale('en'), 'Today', 'Yesterday'),
    (const Locale('ar'), 'اليوم', 'أمس'),
  ]) {
    testWidgets('day separators translate for $locale', (tester) async {
      final now = DateTime.now();
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Column(children: [
          ChatDaySeparator(timestamp: now, background: Colors.white, foreground: Colors.black),
          ChatDaySeparator(timestamp: DateTime(now.year, now.month, now.day - 1), background: Colors.white, foreground: Colors.black),
        ]),
      ));
      expect(find.text(today), findsOneWidget);
      expect(find.text(yesterday), findsOneWidget);
    });
  }
}
