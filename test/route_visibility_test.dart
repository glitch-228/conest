import 'package:conest/src/ui/route_visibility.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a subtree without a local route is not current', (tester) async {
    bool? current;
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Builder(builder: (context) {
        current = allContainingRoutesCurrent(context);
        return const SizedBox();
      }),
    ));
    expect(current, isFalse);
  });
}
