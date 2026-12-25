// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/support_developer.dart';

void main() {
  group('爱发电链接白名单', () {
    test('官方域名 https 放行', () {
      expect(isValidAfdianUrl('https://afdian.com/a/example'), isTrue);
      expect(isValidAfdianUrl('https://www.afdian.com/a/example'), isTrue);
      expect(isValidAfdianUrl('https://afdian.net/a/example'), isTrue);
    });

    test('仿冒/非 https/空路径拒绝', () {
      expect(isValidAfdianUrl(''), isFalse);
      expect(isValidAfdianUrl('http://afdian.com/a/example'), isFalse);
      expect(isValidAfdianUrl('https://afdian.com.evil.com/a/x'), isFalse);
      expect(isValidAfdianUrl('https://evilafdian.com/a/x'), isFalse);
      expect(isValidAfdianUrl('https://afdian.com'), isFalse);
      expect(isValidAfdianUrl('https://afdian.com/'), isFalse);
    });

    test('lhj 爱发电链接已填，入口显示', () {
      expect(afdianSupportUrl, 'https://afdian.com/a/lhjyxy99');
      expect(isValidAfdianUrl(afdianSupportUrl), isTrue);
      expect(supportEntryVisible, isTrue);
    });
  });

  group('赞助名单', () {
    test('当前无人赞助，名单为空走空状态', () {
      expect(sponsorEntries, isEmpty);
      expect(sortedSponsors(), isEmpty);
    });

    test('按金额从高到低，同额保持录入先后，坏条目剔除', () {
      final sorted = sortedSponsors(const [
        SponsorEntry(name: '甲', amountYuan: 5),
        SponsorEntry(name: '乙', amountYuan: 20),
        SponsorEntry(name: '丙', amountYuan: 20),
        SponsorEntry(name: '丁', amountYuan: 10),
        SponsorEntry(name: ' ', amountYuan: 99),
        SponsorEntry(name: '戊', amountYuan: 0),
      ]);
      expect([for (final e in sorted) e.name], ['乙', '丙', '丁', '甲']);
    });

    test('金额展示整数不带小数', () {
      expect(formatSponsorAmount(5), '¥5');
      expect(formatSponsorAmount(5.5), '¥5.5');
      expect(formatSponsorAmount(5.25), '¥5.25');
    });
  });
}
