import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/ui/common.dart';

Widget _list(ScrollController controller, int count, String prefix) =>
    ListView.builder(
      controller: controller,
      itemCount: count,
      itemBuilder: (context, i) =>
          SizedBox(height: 50, child: Text('$prefix$i')),
    );

void main() {
  testWidgets('只有首页横屏两页同时拖动：滑左页右页同步、滑右页左页同步', (tester) async {
    final group = LinkedScrollGroup(sync: true);
    final left = group.addAndGet();
    final right = group.addAndGet();
    addTearDown(group.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TwoPaneSyncRow(
          left: _list(left, 100, 'L'),
          right: _list(right, 100, 'R'),
        ),
      ),
    );
    // 左页 4、右页 6。
    expect(tester.getSize(find.byType(ListView).first).width, 320);
    expect(tester.getSize(find.byType(ListView).last).width, 480);

    await tester.drag(find.text('L2'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(left.offset, greaterThan(100));
    expect(right.offset, closeTo(left.offset, 1));

    await tester.drag(find.text('R8'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(right.offset, greaterThan(300));
    expect(left.offset, closeTo(right.offset, 1));
  });

  testWidgets('短页滑到底停住不锁死长页', (tester) async {
    final group = LinkedScrollGroup(sync: true);
    final left = group.addAndGet();
    final right = group.addAndGet();
    addTearDown(group.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TwoPaneSyncRow(
          left: _list(left, 20, 'L'),
          right: _list(right, 100, 'R'),
        ),
      ),
    );
    right.jumpTo(2000);
    await tester.pump();
    expect(right.offset, 2000);
    expect(left.offset, left.position.maxScrollExtent);
    expect(left.offset, lessThan(2000));
  });

  testWidgets('别的界面两页不联动：滑一页另一页不动', (tester) async {
    final group = LinkedScrollGroup();
    final left = group.addAndGet();
    final right = group.addAndGet();
    addTearDown(group.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TwoPaneSyncRow(
          left: _list(left, 100, 'L'),
          right: _list(right, 100, 'R'),
        ),
      ),
    );
    await tester.drag(find.text('L2'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(left.offset, greaterThan(100));
    expect(right.offset, 0);
  });

  testWidgets('横屏两页判定：宽横屏分两页，竖屏/窄横屏单页', (tester) async {
    Future<bool> check(Size size) async {
      late bool result;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size),
          child: Builder(
            builder: (context) {
              result = landscapeTwoPane(context);
              return const SizedBox();
            },
          ),
        ),
      );
      return result;
    }

    // Windows 断点：宽 ≥900 且宽>高才分两页。
    expect(await check(const Size(900, 420)), isTrue);
    expect(await check(const Size(899, 420)), isFalse);
    expect(await check(const Size(700, 420)), isFalse);
    expect(await check(const Size(420, 900)), isFalse);
  });
}
