// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 设置页（功能→个性化→高级→其他）+ 关于页。全部做实、即时生效。
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:cupertino_native_better/cupertino_native_better.dart';

import '../engine/accelerator.dart';
import '../engine/diagnostics.dart';
import '../engine/api.dart';
import '../engine/mirrors.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/support_developer.dart';
import '../engine/translate.dart';
// DownloadPlatform 双定义期间本页用 settings 版（设置字段口径）。
import '../engine/update_logic.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'l10n.dart';
import 'glyphs.dart';
import 'installed.dart';
import 'link_open.dart';
import 'onboarding.dart';
import 'pages.dart';
import 'profile.dart';

/// 新版提示小红点（关于入口/版本行共用）。
Widget selfUpdateDot(BuildContext context) => Container(
  width: 9,
  height: 9,
  decoration: BoxDecoration(
    shape: BoxShape.circle,
    color: context.colorScheme.error,
  ),
);

Widget _dotChevron(BuildContext context, bool dot) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    if (dot) ...[selfUpdateDot(context), const SizedBox(width: 8)],
    const GlyphIcon(Glyphs.chevronForward, size: 16),
  ],
);

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state, this.category});

  final AppState state;

  /// null=设置主页（只留分类入口）；非 null=二级页分类名。
  final String? category;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int? _cacheBytes;

  AppState get state => widget.state;
  AppSettings get settings => state.settings;

  @override
  void initState() {
    super.initState();
    _refreshCache();
  }

  Future<void> _refreshCache() async {
    final bytes = await state.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  void _update(void Function(AppSettings s) change) {
    state.updateSettings(change);
    iconFrameMode = settings.iconFrameMode;
    iconFrameColor = settings.iconFrameColor;
    if (mounted) setState(() {});
  }

  Future<bool> _guardSensitive(String reason) async {
    if (!settings.biometricLock) return true;
    final result = await PlatformBridge.instance.authenticateBiometrics(reason);
    if (!result.ok && mounted) {
      showBanner(
        context,
        result.error.isEmpty
            ? tr('验证未通过，已取消', 'Verification failed; cancelled')
            : result.error,
        error: true,
      );
    }
    return result.ok;
  }

  Widget _switchRow({
    required Glyph glyph,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return DecorationListItem(
      leading: GlyphIcon(glyph),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle),
      trailing: CNSwitch(value: value, onChanged: onChanged),
      onPressed: () => onChanged(!value),
    );
  }

  String _accelLatencyLabel(String id) {
    final ms = accelLatencyOf(id);
    if (ms == null) return tr('未测速', 'Not tested');
    if (ms < 0) return tr('测速失败', 'Test failed');
    return '$ms ms';
  }

  String _accelUsesLabel(AccelRoute r) {
    final parts = <String>[
      if (r.supports(AccelUse.download)) tr('下载', 'Download'),
      if (r.supports(AccelUse.api)) 'API',
      if (r.supports(AccelUse.web)) tr('网页', 'Web'),
      if (r.supports(AccelUse.raw)) 'raw',
      if (r.supports(AccelUse.auth)) tr('登录尝试', 'Sign-in attempt'),
    ];
    return parts.join('/');
  }

  String _accelCurrentSummary() {
    if (!settings.accelEnabled) {
      return tr(
        '免注册稳定线路默认优先，需注册线路排后；点按查看全部线路、开关与排序',
        'Stable no-registration routes first, registration routes last; tap to view, toggle and reorder',
      );
    }
    final accel = Accelerator.instance;
    String nameOf(AccelRoute r) => r.isDirect ? accel.directName : r.name;
    return tr(
      '当前 API ${nameOf(accel.selected(AccelUse.api))} · 下载 ${nameOf(accel.selected(AccelUse.download))} · 登录 ${settings.accelMode == accelModeFull ? tr('加速尝试/回退直连', 'route attempt / direct fallback') : tr('直连', 'Direct')}',
      'API ${nameOf(accel.selected(AccelUse.api))} · Download ${nameOf(accel.selected(AccelUse.download))} · Sign-in ${settings.accelMode == accelModeFull ? 'route attempt / direct fallback' : 'Direct'}',
    );
  }

  /// 加速档位选择：切全部加速必须风险确认，取消保持安全档。
  Future<void> _accelModeSheet() async {
    final chosen = await showChoiceSheet(
      context,
      title: tr('加速档位', 'Acceleration mode'),
      labels: [
        tr('安全档（默认）', 'Safe (default)'),
        tr('全部加速', 'Full acceleration'),
      ],
      subtitles: [
        tr(
          '只加速公开搜索/下载/raw；登录、星标与 Token 永远直连 GitHub',
          'Only public search/download/raw; sign-in, stars and token always direct',
        ),
        tr(
          '登录与 Token 也走加速线路，适合根本访问不了 GitHub 时；需确认风险',
          'Sign-in and token also use routes, for when GitHub is unreachable; risk confirmation required',
        ),
      ],
      current: settings.accelMode == accelModeFull ? 1 : 0,
    );
    if (chosen == null || !mounted) return;
    if (chosen == 0) {
      _update((s) {
        s.accelMode = accelModeSafe;
        s.accelFullAck = false;
      });
      return;
    }
    final ok = await showConfirmDialog(
      context,
      title: tr('开启全部加速？', 'Enable full acceleration?'),
      body: tr(
        '全部加速下，登录过程与 GitHub Token 会经所选加速线路转发，线路运营方理论上能看到登录过程与 Token。只建议在直连完全不可用时开启，随时可切回安全档。线路不支持登录时会自动回退直连，不会假装已加速。',
        'With full acceleration, sign-in and your GitHub token are forwarded through the selected route, whose operator could theoretically see them. Use only when direct access is completely unavailable; you can switch back to Safe anytime. Unsupported routes fall back to direct.',
      ),
      confirmLabel: tr('我已了解，开启全部加速', 'I understand, enable'),
      destructive: true,
    );
    if (ok == true && mounted) {
      _update((s) {
        s.accelMode = accelModeFull;
        s.accelFullAck = true;
        s.accelEnabled = true;
      });
      state.probeAcceleratorNow();
    }
  }

  /// 加速线路列表：逐条名称/是否需注册/用途/测速，单独开关、
  /// 点按上移改优先级；需注册条目可打开官方注册页、填地址
  /// 与密钥（密钥进安全存储，不收集该服务密码、不代注册）。
  Future<void> _accelRoutesSheet() async {
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final routes = Accelerator.instance
              .routes()
              .where((r) => !r.isDirect)
              .toList();
          void refresh() {
            if (mounted) setState(() {});
            setSheetState(() {});
          }

          return PrismScaffold(
            bar: prismBar(
              sheetContext,
              AppBar(
                leading: IconButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const GlyphIcon(Glyphs.close),
                  tooltip: tr('关闭', 'Close'),
                ),
                title: Text(tr('加速线路与优先级', 'Acceleration routes & priority')),
                centerTitle: true,
              ),
            ),
            // 懒构建：约百行线路只建可见行，整段构建是闪退源。
            body: CustomScrollView(
              slivers: [
                SliverSections(
                  slivers: [
                    generateSliverSection<int>(
                      title: tr(
                        '全部线路（点按上移，开关启停）',
                        'All routes (tap to move up, switch to toggle)',
                      ),
                      footer: tr(
                        '默认免注册稳定线路优先、需注册排后；自动选线尊重此顺序。直连始终兜底。未填地址的需注册线路不参与选线。',
                        'Stable no-registration routes first by default, registration routes last; auto selection respects this order. Direct is always the fallback. Registration routes without an address do not participate.',
                      ),
                      items: [for (var i = 0; i < routes.length; i++) i, -1],
                      itemBuilder: (i) => i >= 0
                          ? DecorationListItem(
                              leading: const GlyphIcon(AppGlyphs.link),
                              title: Text(
                                '${i + 1}. ${routes[i].name}'
                                '${routes[i].requiresRegistration ? tr('（需注册）', ' (registration)') : tr('（免注册）', ' (no registration)')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${_accelUsesLabel(routes[i])} · ${_accelLatencyLabel(routes[i].id)}'
                                '${routes[i].manualOnly ? tr(' · 需手动导入，不自动选线', ' · Manual import, not auto-selected') : ''}'
                                '${!routes[i].ready ? tr(' · 未填地址，不参与选线', ' · No address yet, not participating') : ''}'
                                '${routes[i].note.isNotEmpty ? ' · ${routes[i].note}' : ''}',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: CNSwitch(
                                value: routes[i].enabled,
                                onChanged: (v) {
                                  _update((s) {
                                    s.accelRouteDisabled = v
                                        ? s.accelRouteDisabled
                                              .where((e) => e != routes[i].id)
                                              .toList()
                                        : [
                                            ...s.accelRouteDisabled,
                                            routes[i].id,
                                          ];
                                  });
                                  refresh();
                                },
                              ),
                              onPressed: () async {
                                // 需注册/自填条目点按先给操作菜单，其余上移。
                                if (routes[i].requiresRegistration ||
                                    routes[i].isCustom) {
                                  await _accelRouteActions(routes[i], refresh);
                                  return;
                                }
                                if (i == 0) return;
                                _update((s) {
                                  final order = List<String>.of(
                                    s.accelRouteOrder,
                                  );
                                  final idx = order.indexOf(routes[i].id);
                                  if (idx > 0) {
                                    order.insert(idx - 1, order.removeAt(idx));
                                    s.accelRouteOrder = order;
                                  }
                                });
                                refresh();
                              },
                            )
                          : DecorationListItem(
                              leading: const GlyphIcon(AppGlyphs.refresh),
                              title: Text(
                                tr('恢复默认优先级', 'Restore default priority'),
                              ),
                              subtitle: Text(
                                tr(
                                  '免注册稳定线路优先、需注册排后，不稳定线路默认关闭',
                                  'Stable no-registration routes first, registration last, unstable routes off by default',
                                ),
                              ),
                              onPressed: () {
                                _update((s) {
                                  s.accelRouteOrder = defaultAccelRouteOrder(
                                    s.mirrorOrder,
                                  );
                                  s.accelRouteDisabled = List.of(
                                    defaultAccelRouteDisabled,
                                  );
                                  s.accelManualRouteId = '';
                                });
                                refresh();
                              },
                            ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _accelRouteActions(
    AccelRoute route,
    void Function() refresh,
  ) async {
    final labels = <String>[
      if (route.requiresRegistration)
        tr('打开官方注册/登录页', 'Open official sign-up / sign-in'),
      tr('填写加速地址', 'Set route address'),
      if (route.requiresRegistration)
        tr('填写服务密钥（可选）', 'Set service key (optional)'),
      tr('上移一位（提高优先级）', 'Move up (higher priority)'),
      tr('手动指定为首选线路', 'Pin as preferred route'),
    ];
    final chosen = await showChoiceSheet(
      context,
      title: route.name,
      labels: labels,
      current: -1,
    );
    if (chosen == null || !mounted) return;
    var idx = chosen;
    if (route.requiresRegistration) {
      if (idx == 0) {
        await openWeb(context, state, route.registerUrl, title: route.name);
        return;
      }
      idx--;
    }
    if (idx == 0) {
      final current = route.isCustom
          ? settings.accelCustomTemplate
          : (settings.accelServiceAddresses[route.id] ?? '');
      final v = await showAppInputDialog(
        context,
        title: tr('加速地址', 'Route address'),
        value: current,
        hintText: 'https://example.com/{url}',
        validator: (text) {
          final t = (text ?? '').trim();
          if (t.isEmpty) return null;
          return isValidAccelTemplate(t)
              ? null
              : tr(
                  '只接受 https 地址模板',
                  'Only https address templates are accepted',
                );
        },
      );
      if (v == null || !mounted) return;
      _update((s) {
        if (route.isCustom) {
          s.accelCustomTemplate = v.trim();
        } else {
          s.accelServiceAddresses = {
            ...s.accelServiceAddresses,
            route.id: v.trim(),
          };
        }
      });
      refresh();
      return;
    }
    idx--;
    if (route.requiresRegistration) {
      if (idx == 0) {
        final v = await showAppInputDialog(
          context,
          title: tr('服务密钥', 'Service key'),
          hintText: tr(
            '粘贴该服务的 Token/密钥，留空清除；不要填账号密码',
            'Paste the service token/key, empty to clear; never your password',
          ),
        );
        if (v == null || !mounted) return;
        await state.setAccelServiceKey(route.id, v);
        refresh();
        return;
      }
      idx--;
    }
    if (idx == 0) {
      _update((s) {
        final order = List<String>.of(s.accelRouteOrder);
        final at = order.indexOf(route.id);
        if (at > 0) {
          order.insert(at - 1, order.removeAt(at));
          s.accelRouteOrder = order;
        }
      });
      refresh();
      return;
    }
    _update((s) => s.accelManualRouteId = route.id);
    refresh();
  }

  /// 镜像优先级半屏：全量目录逐项小字备注（地区/用途/状态），
  /// 点按上移一位、开关启停，至少保留一个开启；下载与搜索共用。
  Future<void> _mirrorPrioritySheet() async {
    final mirrors = await Api.instance.mirrors();
    if (!mounted) return;
    final byId = {for (final m in mirrors) m.id: m};
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final order = settings.mirrorOrder;
          final disabled = settings.mirrorDisabled;
          final enabledCount = order
              .where((id) => !disabled.contains(id))
              .length;
          return PrismScaffold(
            bar: prismBar(
              sheetContext,
              AppBar(
                leading: IconButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const GlyphIcon(Glyphs.close),
                  tooltip: tr('关闭', 'Close'),
                ),
                title: Text(tr('镜像优先级', 'Mirror priority')),
                centerTitle: true,
              ),
            ),
            // 懒构建：93 行镜像只建可见行。
            body: CustomScrollView(
              slivers: [
                SliverSections(
                  slivers: [
                    generateSliverSection<int>(
                      title: tr(
                        '全部镜像（点按上移，开关启停）',
                        'Mirror all (tap to move up, switch to start and stop)',
                      ),
                      footer:
                          tr(
                            '共 ${order.length} 个，已开启 $enabledCount 个。下载按此顺序逐个尝试',
                            'There are ${order.length} in total, $enabledCount has been opened. Download and try one by one in this order',
                          ) +
                          tr(
                            '（最多 8 个后回退直连），搜索失败按此顺序切镜像（最多 6 个）。',
                            '(Up to 8 and then fall back to direct connection). If the search fails, mirrors will be cut in this order (up to 6).',
                          ) +
                          tr(
                            '公益镜像随时可能失效，备注含适配地区与状态；只代理公开链接，不带账号令牌。',
                            'The community mirror may expire at any time, and the remarks include the adaptation region and status; it only acts as a proxy for public links, without account tokens.',
                          ),
                      items: [
                        for (var i = 0; i < order.length; i++)
                          if (byId[order[i]] != null) i,
                        -1,
                      ],
                      itemBuilder: (i) => i >= 0
                          ? DecorationListItem(
                              leading: const GlyphIcon(AppGlyphs.link),
                              title: Text(
                                '${i + 1}. ${byId[order[i]]!.name}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${byId[order[i]]!.region} · ${byId[order[i]]!.note}'
                                '${byId[order[i]]!.status.isNotEmpty ? tr(' · 探活 ${byId[order[i]]!.status}', '· Status: ${byId[order[i]]!.status}') : ''}'
                                '${i == 0 ? tr(' · 最高优先级', '·Highest priority') : tr(' · 点按上移一位', '· Tap to move up')}',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: CNSwitch(
                                value: !disabled.contains(order[i]),
                                onChanged: (v) {
                                  if (!v && enabledCount <= 1) {
                                    showBanner(
                                      sheetContext,
                                      tr(
                                        '至少保留一个镜像开启',
                                        'Keep at least one mirror open',
                                      ),
                                      error: true,
                                    );
                                    return;
                                  }
                                  _update((s) {
                                    s.mirrorDisabled = v
                                        ? s.mirrorDisabled
                                              .where((e) => e != order[i])
                                              .toList()
                                        : [...s.mirrorDisabled, order[i]];
                                  });
                                  setSheetState(() {});
                                },
                              ),
                              onPressed: i == 0
                                  ? null
                                  : () {
                                      _update((s) {
                                        final next = List<String>.of(
                                          s.mirrorOrder,
                                        );
                                        final item = next.removeAt(i);
                                        next.insert(i - 1, item);
                                        s.mirrorOrder = next;
                                      });
                                      setSheetState(() {});
                                    },
                            )
                          : DecorationListItem(
                              leading: const GlyphIcon(AppGlyphs.refresh),
                              title: Text(
                                tr('恢复默认优先级', 'Restore default priority'),
                              ),
                              subtitle: Text(
                                tr(
                                      'EdgeOne → gh-proxy.org → 香港 → Fastly CDN → IPv6 → gh-proxy.com…，',
                                      'EdgeOne → gh-proxy.org → Hong Kong → Fastly CDN → IPv6 → gh-proxy.com…,',
                                    ) +
                                    tr(
                                      '近期可靠组开启、失效/未实测组关闭',
                                      'Recently, the reliable group has been opened, and the invalid/untested group has been closed.',
                                    ),
                              ),
                              onPressed: () {
                                _update((s) {
                                  s.mirrorOrder = List.of(defaultMirrorOrder);
                                  s.mirrorDisabled = List.of(
                                    defaultMirrorDisabled,
                                  );
                                });
                                setSheetState(() {});
                              },
                            ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    if (category == null) return _home(context);
    final title = switch (category) {
      'download' => tr('下载与更新', 'Downloads & updates'),
      'library' => tr('安装记录', 'Install records'),
      'advanced' => tr('高级与诊断', 'Advanced & diagnostics'),
      'tabs' => tr('标签栏与首页', 'Tab bar & home'),
      'translate' => tr('翻译', 'Translation'),
      'data' => tr('数据管理', 'Data management'),
      _ => tr('外观与个性化', 'Appearance & personalization'),
    };
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(leading: const GlassBackButton(), title: Text(title)),
      ),
      body: SectionsView(
        children: [
          switch (category) {
            'download' => _downloadSection(),
            'library' => _librarySection(),
            'advanced' => _advancedSection(),
            'tabs' => _tabsHomeSection(),
            'translate' => _translateSection(),
            'data' => _dataSection(),
            _ => _appearanceSection(),
          },
        ],
      ),
    );
  }

  /// 设置主页：只留分类入口，点进二级页才是具体开关。
  Widget _home(BuildContext context) {
    Widget entry(
      Glyph glyph,
      String title,
      String subtitle,
      String category, [
      GlyphTone tone = GlyphTone.settings,
    ]) {
      return DecorationListItem(
        leading: GlyphIcon(glyph),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
        onPressed: () => pushPage(
          context,
          () => SettingsPage(state: state, category: category),
        ),
      );
    }

    final user = state.githubUser;
    final hasHiddenEntry =
        !settings.showSearchTab ||
        !settings.showLibraryTab ||
        !settings.showFavoritesTab;
    return SectionsView(
      children: [
        // 账号板块：独立置顶，与下方设置分类分开（lhj 定版）。
        // 登录后头像+名称直接显示在账号块；未登录显示登录入口。
        generateSection(
          title: tr('账号', 'Account'),
          items: [
            DecorationListItem(
              leading: Avatar(
                url: state.isLoggedIn ? (user?.avatarUrl ?? '') : '',
                cacheable: true,
                size: 56,
                radius: 18,
                fallbackGlyph: AppGlyphs.person,
              ),
              title: Text(
                state.isLoggedIn
                    ? ((user?.name.isNotEmpty ?? false)
                          ? user!.name
                          : (user?.login ?? tr('GitHub 账号', 'GitHub account')))
                    : tr('登录 GitHub', 'Sign in to GitHub'),
              ),
              subtitle: Text(
                state.isLoggedIn
                    ? tr(
                        '@${user?.login ?? ''} · 星标已同步，点进「我的」',
                        '@${user?.login ?? ''} · The stars have been synchronized, click on "My"',
                      )
                    : tr(
                        '登录后收藏就是星标，未登录本地收藏',
                        'After logging in, the collection will be a star. If you are not logged in, the local collection will be displayed.',
                      ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => state.isLoggedIn
                  ? pushPage(
                      context,
                      () => PrismScaffold(
                        bar: prismBar(
                          context,
                          AppBar(title: Text(tr('我的', 'Me'))),
                        ),
                        body: ProfilePage(state: state),
                      ),
                    )
                  : showGithubLogin(context, state),
            ),
          ],
        ),
        // 外观与界面板块
        generateSection(
          title: tr('外观与界面', 'Appearance & interface'),
          items: [
            entry(
              AppGlyphs.star,
              tr('外观与个性化', 'Appearance & personalization'),
              tr(
                '主题、种子色、玻璃、减动画、启动页',
                'Theme, seed color, glass, subtraction animation, startup page',
              ),
              'appearance',
              GlyphTone.data,
            ),
            entry(
              AppGlyphs.phone,
              tr('标签栏与首页', 'Tab bar & home'),
              tr(
                '标签显示/独立搜索、启动默认页、发现默认分类',
                'Tag display/independent search, start default page, discover default categories',
              ),
              'tabs',
              GlyphTone.data,
            ),
          ],
        ),
        // 功能板块
        generateSection(
          title: tr('功能', 'Features'),
          items: [
            entry(
              AppGlyphs.download,
              tr('下载与更新', 'Downloads & updates'),
              tr(
                '安装方式、自动检查、自动安装、镜像、加载失败等待',
                'Install method, automatic checking, automatic installation, mirroring, loading failure waiting',
              ),
              'download',
              GlyphTone.connection,
            ),
            entry(
              AppGlyphs.link,
              tr('翻译', 'Translation'),
              tr(
                '引擎顺序与开关、浏览器翻译、翻译搜索',
                'Engine order and switches, browser translation, translation search',
              ),
              'translate',
              GlyphTone.connection,
            ),
            entry(
              AppGlyphs.compass,
              tr('安装记录', 'Install records'),
              tr(
                '安装/续签记录与到期提醒',
                'Install/renewal records and expiry reminders',
              ),
              'library',
              GlyphTone.system,
            ),
          ],
        ),
        if (hasHiddenEntry)
          generateSection(
            title: tr('快捷入口', 'Shortcuts'),
            footer: tr(
              '已从标签栏取消的页面在这里进入，可在「标签栏与首页」恢复显示。',
              'Pages that have been canceled from the tab bar are entered here and can be restored in the "Tab Bar and Home Page".',
            ),
            items: [
              if (!settings.showSearchTab)
                DecorationListItem(
                  leading: const GlyphIcon(Glyphs.search),
                  title: Text(tr('搜索', 'Search')),
                  subtitle: Text(
                    tr('已从标签栏取消，在这里进入', 'Hidden from tab bar; open here'),
                  ),
                  trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                  // 与其他入口同一搜索页，不再外套一层标题栏造成双标题。
                  onPressed: () => openSearchPage(context, state),
                ),
              if (!settings.showLibraryTab)
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.phone),
                  title: Text(tr('记录', 'Records')),
                  subtitle: Text(
                    tr('已从标签栏取消，在这里进入', 'Hidden from tab bar; open here'),
                  ),
                  trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                  onPressed: () => pushPage(
                    context,
                    () => PrismScaffold(
                      bar: prismBar(
                        context,
                        AppBar(title: Text(tr('记录', 'Records'))),
                      ),
                      body: InstalledPage(state: state),
                    ),
                  ),
                ),
              if (!settings.showFavoritesTab)
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.star),
                  title: Text(state.favoriteLabel),
                  subtitle: Text(
                    tr('已从标签栏取消，在这里进入', 'Hidden from tab bar; open here'),
                  ),
                  trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                  onPressed: () => pushPage(
                    context,
                    () => PrismScaffold(
                      bar: prismBar(
                        context,
                        AppBar(title: Text(state.favoriteLabel)),
                      ),
                      body: FavoritesPage(
                        state: state,
                        onGoDiscover: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        // 数据管理板块：单独列出，汇总各处数据（lhj 定版）。
        generateSection(
          title: tr('数据管理', 'Data management'),
          items: [
            entry(
              AppGlyphs.folder,
              tr('数据管理', 'Data management'),
              tr(
                '导入/导出配置、下载缓存、已下载包、关联记录、搜索历史、待处理安装包',
                'Import/export configuration, download cache, downloaded packages, link records, search history, pending packages',
              ),
              'data',
              GlyphTone.data,
            ),
          ],
        ),
        // 高级板块
        generateSection(
          title: tr('高级', 'Advanced'),
          items: [
            entry(
              AppGlyphs.log,
              tr('高级与诊断', 'Advanced & diagnostics'),
              tr(
                '预加载、帧率诊断、内置浏览器、启动引导',
                'Preloading, frame rate diagnostics, built-in browser, startup boot',
              ),
              'advanced',
              GlyphTone.settings,
            ),
          ],
        ),
        // 关于板块
        generateSection(
          title: tr('关于', 'About'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('关于 GitApps', 'About GitApps')),
              subtitle: Text(
                state.hasSelfUpdate && !settings.hideUpdateHints
                    ? tr(
                        '有新版 ${state.selfUpdateTag} · 版本、开源出处与许可',
                        'There is a new version ${state.selfUpdateTag} · Version, open source source and license',
                      )
                    : tr(
                        '版本、开源出处与许可',
                        'Versions, open source provenance and licensing',
                      ),
              ),
              trailing: _dotChevron(
                context,
                state.hasSelfUpdate && !settings.hideUpdateHints,
              ),
              onPressed: () => pushPage(context, () => AboutPage(state: state)),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _pickDownloadPlatform(BuildContext context) async {
    final chosen = await showChoiceSheet(
      context,
      title: tr('下载平台', 'Download platform'),
      labels: [for (final p in DownloadPlatform.values) p.label],
      subtitles: [for (final p in DownloadPlatform.values) p.description],
      current: DownloadPlatform.values.indexOf(settings.downloadPlatform),
    );
    if (chosen != null) {
      final platform = DownloadPlatform.values[chosen];
      _update((s) => s.downloadPlatform = platform);
      if (context.mounted) {
        showBanner(
          context,
          tr(
            '下载平台已改为 ${platform.shortLabel}，详情页筛选与统计按此挑包',
            'Download platform changed to ${platform.shortLabel}; detail filters and statistics now follow it',
          ),
        );
      }
    }
  }

  Widget _downloadSection() {
    return generateSection(
      title: tr('下载与更新', 'Downloads & updates'),
      footer: tr(
        '只下载 iOS 安装包（.ipa/.tipa）；仓库只有其他平台包时会明确提示，不会下错文件。',
        'Only iOS packages (.ipa/.tipa) are downloaded; other-platform-only releases are reported clearly.',
      ),
      items: [
        // 下载平台（预览版5，与安卓同入口，iOS 版默认
        // iOS）：详情页筛选/统计按所选系统挑包，非 iOS
        // 包仅下载保存、不在本机误装。
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('下载平台', 'Download platform')),
          subtitle: Text(
            tr(
              '当前 ${settings.downloadPlatform.label}；详情页版本筛选与统计按此挑包，非 iOS 包仅下载保存',
              'Current ${settings.downloadPlatform.label}; detail version filters and statistics follow it, non-iOS packages are download-only',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickDownloadPlatform(context),
        ),
        _switchRow(
          glyph: AppGlyphs.update,
          title: tr('自动检查更新', 'Auto-check for updates'),
          subtitle: tr(
            '后台检查已关联应用与 GitApps 自身新版，只提示不自动下载',
            'Check the new version of the associated application and GitApps itself in the background, but only prompts that it will not be downloaded automatically.',
          ),
          value: settings.autoCheckUpdates,
          onChanged: (v) => _update((s) => s.autoCheckUpdates = v),
        ),
        _switchRow(
          glyph: AppGlyphs.update,
          title: tr('关闭所有更新提示', 'Hide all update hints'),
          subtitle: tr(
            '开启后顶栏、标签栏角标与关于页不再提示更新，只在记录页显示可更新；检查更新照常进行',
            'When on, no update hints in the top bar, tab badge or About; updates show only in Records. Checking still runs',
          ),
          value: settings.hideUpdateHints,
          onChanged: (v) => _update((s) => s.hideUpdateHints = v),
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr(
            '下载完成自动安装',
            'Automatic installation after download is complete',
          ),
          subtitle: tr(
            '关掉后只下载，手动安装',
            'Only download after turning off, install manually',
          ),
          value: settings.autoInstall,
          onChanged: (v) => _update((s) => s.autoInstall = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('安装方式', 'Installation method')),
          subtitle: Text(switch (settings.installMethod) {
            'auto' => tr(
              '自动：${settings.installPriority.map((m) => installMethodLabels[m] ?? m).join(' → ')}',
              'Automatic:${settings.installPriority.map((m) => installMethodLabels[m] ?? m).join(' → ')}',
            ),
            'inApp' => tr('应用内安装（Apple ID 重签）', 'In-app install'),
            'certificate' => tr('证书安装（自备证书重签）', 'Certificate install'),
            'trollStore' => tr('巨魔/越狱安装', 'TrollStore / jailbreak'),
            'container' => tr('容器运行（突破 3 个上限）', 'Container'),
            _ => tr('分享/下载', 'Share / download'),
          }),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickInstallMethod(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('自动安装优先级', 'Auto-install priority')),
          subtitle: Text(
            settings.installPriority
                .map((m) => installMethodLabels[m] ?? m)
                .join(' → '),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _installPrioritySheet(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('安装方式就绪状态', 'Install readiness')),
          subtitle: Text(
            tr(
              '查看配对、Apple ID、证书与已检测侧载工具状态',
              'Check pairing, Apple ID, certificate and detected sideload tools',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final msg = await state.requestInstallPermissions();
            if (mounted) showBanner(this.context, msg);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.person),
          title: Text(tr('Apple ID 登录（应用内安装）', 'Apple ID sign-in')),
          subtitle: Text(
            tr(
              '建议使用小号；密码只传给本机原生层，不保存到设置或日志。免费账号 7 天续签、最多 3 个侧载应用',
              'Use a secondary account; password goes only to the native layer and is not saved in settings or logs',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            if (await _guardSensitive(
              tr('验证身份以管理 Apple ID', 'Verify to manage Apple ID'),
            )) {
              if (mounted) _appleIdLogin(context);
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('Anisette 来源', 'Anisette source')),
          subtitle: Text(_anisetteLabel(settings.anisetteSource)),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickAnisetteSource(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('本机回环方式', 'Loopback method')),
          subtitle: Text(_loopbackLabel(settings.loopbackBranch)),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickLoopbackBranch(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('导入证书（.p12 + 描述文件）', 'Import certificate')),
          subtitle: Text(
            tr(
              '证书安装用；文件存本机钥匙串，不上传。GitApps 不卖证书、不推荐购买共享证书',
              'For certificate install; stored in Keychain only',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            if (!await _guardSensitive(
              tr('验证身份以导入证书', 'Verify to import certificate'),
            )) {
              return;
            }
            final (ok, msg, _) = await PlatformBridge.instance
                .importCertificate();
            if (mounted) {
              showBanner(
                context,
                ok ? tr('证书已导入', 'Certificate imported') : msg,
                error: !ok,
              );
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('导入配对文件', 'Import pairing file')),
          subtitle: Text(
            tr(
              '应用内安装首次需电脑配对一次（推荐 iloader），也可导入已有配对文件',
              'In-app install needs one computer pairing (iloader recommended)',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            if (!await _guardSensitive(
              tr('验证身份以导入配对文件', 'Verify to import pairing file'),
            )) {
              return;
            }
            final (ok, msg, _) = await PlatformBridge.instance
                .importPairingFile();
            if (mounted) {
              showBanner(
                context,
                ok ? tr('配对文件已导入', 'Pairing file imported') : msg,
                error: !ok,
              );
            }
          },
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr('已安装巨魔', 'TrollStore installed'),
          subtitle: tr(
            '仅 iOS 14.0–17.0 特定版本；系统检测不了，请如实选择',
            'iOS 14.0-17.0 only; cannot be detected',
          ),
          value: settings.hasTrollStore,
          onChanged: (v) => _update((s) => s.hasTrollStore = v),
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr('已越狱', 'Jailbroken'),
          subtitle: tr(
            '开启后自动安装可走巨魔/越狱方式（分享给 TrollStore Lite 等）',
            'Enables jailbreak install path',
          ),
          value: settings.isJailbroken,
          onChanged: (v) => _update((s) => s.isJailbroken = v),
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr('证书随机前缀（防封号检查）', 'Random bundle prefix'),
          subtitle: tr(
            '默认开：证书安装给包名加随机前缀规避 PPQ 检查；换前缀等于换应用、数据不保留',
            'On by default; changing prefix loses app data',
          ),
          value: settings.ppqRandomPrefix,
          onChanged: (v) => _update((s) => s.ppqRandomPrefix = v),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('续签到期提醒', 'Renewal expiry reminders'),
          subtitle: tr(
            '签名快到期时本地通知提醒一键续签（免费账号 7 天）',
            'Local notification before signing expires',
          ),
          value: settings.expiryReminder,
          onChanged: (v) async {
            _update((s) => s.expiryReminder = v);
            if (v) {
              await PlatformBridge.instance.requestNotificationPermission();
            }
          },
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr('灵动岛下载进度', 'Live Activities'),
          subtitle: tr(
            '默认关闭；开启后下载/续签进度显示在灵动岛与锁屏，可随时关闭',
            'Off by default; shows progress on Dynamic Island when on',
          ),
          value: settings.liveActivities,
          onChanged: (v) {
            _update((s) => s.liveActivities = v);
            PlatformBridge.instance.setLiveActivitiesEnabled(v);
          },
        ),
        _switchRow(
          glyph: AppGlyphs.lock,
          title: tr('Face ID / Touch ID 锁', 'Face ID / Touch ID lock'),
          subtitle: tr(
            '默认关闭；开启后导入证书、配对文件与管理 Apple ID 前需验证身份',
            'Off by default; verification required for certificate, pairing and Apple ID actions',
          ),
          value: settings.biometricLock,
          onChanged: (v) async {
            if (v) {
              final info = await PlatformBridge.instance.biometricsAvailable();
              if (!info.available) {
                if (mounted) {
                  showBanner(
                    context,
                    tr(
                      '此设备未设置 Face ID / Touch ID，无法开启',
                      'Biometrics are not set up on this device',
                    ),
                    error: true,
                  );
                }
                return;
              }
              final ok = await PlatformBridge.instance.authenticateBiometrics(
                tr('验证身份以开启生物识别锁', 'Verify to enable biometric lock'),
              );
              if (!ok.ok) {
                if (mounted) {
                  showBanner(
                    context,
                    ok.error.isEmpty
                        ? tr('验证未通过，未开启', 'Verification failed')
                        : ok.error,
                    error: true,
                  );
                }
                return;
              }
            }
            _update((s) => s.biometricLock = v);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.info),
          title: Text(tr('电脑配对引导', 'Computer pairing guide')),
          subtitle: Text(
            tr(
              '首次配对推荐 iloader（Win/Mac/Linux），备选 Sideloadly、爱思助手；配对后安装续签全在手机完成。中国区装不了 WireGuard 时可用代理客户端反射回环',
              'iloader recommended for first pairing; then all on-device',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () {
            showBanner(
              context,
              tr(
                '电脑装 iloader，数据线连手机，登录 Apple ID 装 GitApps 并生成配对文件，再回本页导入配对文件',
                'Install iloader on computer, connect by cable, sign in and pair, then import the pairing file here',
              ),
            );
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('下载线程数', 'Download threads')),
          subtitle: Text(
            tr(
                  '${settings.downloadThreads} 线程（默认 32，上限 128）；小文件自动降连接，',
                  '${settings.downloadThreads} Threads (default 32, max 128); small files automatically drop connections.',
                ) +
                tr(
                  '线程过高可能被服务器限流或更耗电',
                  'If the number of threads is too high, the server may limit the current flow or consume more power.',
                ),
          ),
          onPressed: () async {
            final v = await showAppNumberDialog(
              context,
              title: tr('下载线程数', 'Download threads'),
              value: settings.downloadThreads.toDouble(),
              min: 1,
              max: 128,
              integer: true,
              suffixText: tr('线程', 'Thread'),
            );
            if (v != null) _update((s) => s.downloadThreads = v.round());
          },
          trailing: NumberStepperTrailing(
            value: settings.downloadThreads.toDouble(),
            valueLabel: '${settings.downloadThreads}',
            min: 1,
            max: 128,
            semanticLabel: tr('下载线程数', 'Download threads'),
            onChanged: (v) => _update((s) => s.downloadThreads = v.round()),
            onTapValue: () async {
              final v = await showAppNumberDialog(
                context,
                title: tr('下载线程数', 'Download threads'),
                value: settings.downloadThreads.toDouble(),
                min: 1,
                max: 128,
                integer: true,
                suffixText: tr('线程', 'Thread'),
              );
              if (v != null) _update((s) => s.downloadThreads = v.round());
            },
          ),
        ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('下载镜像', 'Download mirror'),
          subtitle: settings.mirrorEnabled
              ? tr(
                  '当前首选：${settings.mirrorName.isEmpty ? tr('按优先级', 'By priority') : settings.mirrorName}（第三方镜像有完整性风险）',
                  'Current top choice: ${settings.mirrorName.isEmpty ? tr('按优先级', 'By priority') : settings.mirrorName} (Third-party mirrors have integrity risks)',
                )
              : tr(
                  '已关闭，只直连 GitHub（默认打开，下载停滞自动换镜像线路；镜像由第三方运营，有完整性风险）',
                  'Off: direct GitHub only (on by default; stalled downloads switch mirror lines automatically. Mirrors are third-party operated and carry integrity risks)',
                ),
          value: settings.mirrorEnabled,
          onChanged: (v) => _update((s) => s.mirrorEnabled = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('镜像优先级', 'Mirror priority')),
          subtitle: Text(
            tr(
                  '共 ${settings.mirrorOrder.length} 个镜像含各国适配备注，',
                  'A total of ${settings.mirrorOrder.length} images include country adaptation notes.',
                ) +
                tr(
                  '已开启 ${settings.mirrorOrder.where((id) => !settings.mirrorDisabled.contains(id)).length} 个；',
                  '${settings.mirrorOrder.where((id) => !settings.mirrorDisabled.contains(id)).length} has been opened;',
                ) +
                tr('下载与搜索共用此顺序', 'Download and search share this order'),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: _mirrorPrioritySheet,
        ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('搜索镜像自动切换', 'Auto-switch search mirrors'),
          subtitle: tr(
            '搜索无结果或联网失败时自动切镜像搜 GitHub；搜索词会经第三方镜像，关掉则只走后端与直连',
            'When the search has no results or fails to connect to the Internet, it will automatically switch to the mirror to search GitHub; the search terms will go through the third-party mirror. If it is turned off, only the backend and direct connection will be used.',
          ),
          value: settings.searchMirrorAuto,
          onChanged: (v) => _update((s) => s.searchMirrorAuto = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: Text(tr('加载失败等待', 'Load-failure wait')),
          subtitle: Text(
            settings.loadFailureWaitSeconds == 0
                ? tr(
                    '当前 0 秒：联网失败立即显示加载失败',
                    'Current 0 seconds: If the network fails, the loading failure will be displayed immediately.',
                  )
                : tr(
                        '当前 ${settings.loadFailureWaitSeconds} 秒（默认 5 秒）：',
                        'Current ${settings.loadFailureWaitSeconds} seconds (default 5 seconds):',
                      ) +
                      tr(
                        '瞬时联网失败先自动重试，等满再显示加载失败',
                        'If the instantaneous connection fails, it will automatically retry and wait until it is full before displaying the loading failure.',
                      ),
          ),
          onPressed: () async {
            final v = await showAppNumberDialog(
              context,
              title: tr('加载失败等待', 'Load-failure wait'),
              value: settings.loadFailureWaitSeconds.toDouble(),
              min: 0,
              max: 30,
              integer: true,
              suffixText: tr('秒', 'Seconds'),
            );
            if (v != null) {
              _update((s) => s.loadFailureWaitSeconds = v.round());
            }
          },
          trailing: NumberStepperTrailing(
            value: settings.loadFailureWaitSeconds.clamp(0, 30).toDouble(),
            valueLabel: tr(
              '${settings.loadFailureWaitSeconds} 秒',
              '${settings.loadFailureWaitSeconds}s',
            ),
            min: 0,
            max: 30,
            semanticLabel: tr('加载失败等待', 'Load-failure wait'),
            onChanged: (v) =>
                _update((s) => s.loadFailureWaitSeconds = v.round()),
            onTapValue: () async {
              final v = await showAppNumberDialog(
                context,
                title: tr('加载失败等待', 'Load-failure wait'),
                value: settings.loadFailureWaitSeconds.toDouble(),
                min: 0,
                max: 30,
                integer: true,
                suffixText: tr('秒', 'Seconds'),
              );
              if (v != null) {
                _update((s) => s.loadFailureWaitSeconds = v.round());
              }
            },
          ),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('镜像自动切换', 'Mirror automatic switching'),
          subtitle: tr(
            '镜像已启用时，下载失败自动换下一个镜像，最终回退直连；第三方镜像有完整性风险',
            'When the mirror is enabled, if the download fails, it will automatically switch to the next mirror and eventually fall back to direct connection; third-party mirrors have integrity risks.',
          ),
          value: settings.mirrorAutoSwitch,
          onChanged: (v) => _update((s) => s.mirrorAutoSwitch = v),
        ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('GitHub 加速', 'GitHub acceleration'),
          subtitle: settings.accelEnabled
              ? tr(
                  '已开启（${settings.accelMode == accelModeFull ? tr('全部加速', 'Full') : tr('安全档', 'Safe')}）：进软件自动测速选线含直连；只加速本软件请求，不占 VPN，其他软件不受影响。加速线路会看到公开下载/搜索地址',
                  'On: routes are speed-tested on entry including direct. Only this app is accelerated, no VPN is used, other apps are unaffected. Routes can see public download/search URLs',
                )
              : tr(
                  '默认开启全部加速（引导页可关闭）：关时不测速、不走加速线路（镜像设置照旧）。只加速本软件请求，不占 VPN 通道，其他软件不受影响',
                  'Full acceleration on by default (can be turned off in onboarding): when off, no speed test and no accelerated routes (mirror settings unchanged). Only this app is accelerated, no VPN channel is used',
                ),
          value: settings.accelEnabled,
          onChanged: (v) {
            _update((s) => s.accelEnabled = v);
            if (v) state.probeAcceleratorNow();
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('加速档位', 'Acceleration mode')),
          subtitle: Text(
            settings.accelMode == accelModeFull
                ? tr(
                    '全部加速：登录与 Token 也走加速线路（已确认风险），线路不支持时回退直连',
                    'Full: sign-in and token also use routes (risk confirmed); falls back to direct when unsupported',
                  )
                : tr(
                    '安全档（默认）：只加速公开搜索/下载/raw，登录与 Token 永远直连 GitHub',
                    'Safe (default): only public search/download/raw; sign-in and token always go direct to GitHub',
                  ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: _accelModeSheet,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('加速线路与优先级', 'Acceleration routes & priority')),
          subtitle: Text(_accelCurrentSummary()),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: _accelRoutesSheet,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: Text(tr('重新测速选线', 'Retest routes')),
          subtitle: Text(
            !settings.accelEnabled
                ? tr('先开启 GitHub 加速再测速', 'Turn on GitHub acceleration first')
                : state.accelProbing
                ? tr('测速中…', 'Testing…')
                : tr(
                    '含直连一起测延迟，自动选最优；直连够快优先直连',
                    'Tests latency including direct and picks the best; direct wins when fast enough',
                  ),
          ),
          onPressed: settings.accelEnabled && !state.accelProbing
              ? () async {
                  await state.probeAcceleratorNow();
                  if (mounted) setState(() {});
                }
              : null,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(
            tr('安装选择顺序（自动）', 'Installation selection order (automatic)'),
          ),
          subtitle: Text(
            settings.pickOrder.map((c) => pickCriteria[c] ?? c).join(' → '),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickOrderSheet(context),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('后台检查更新与续签到期', 'Background update & expiry checks'),
          subtitle:
              tr(
                '默认关；开后系统择机唤醒做到期检查并本地通知，不会自动下载或安装',
                'Off by default; when on, iOS wakes the app for expiry checks and local notifications; nothing downloads or installs automatically',
              ) +
              tr(
                '（iOS 后台受限：系统择机唤醒检查并通知，安装需打开应用确认）',
                '(iOS background is limited: checks run when the system wakes the app; install needs confirmation)',
              ),
          value: settings.backgroundAutoUpdate,
          onChanged: (v) async {
            _update((s) => s.backgroundAutoUpdate = v);
            final ok = await PlatformBridge.instance.setBackgroundAutoUpdate(v);
            if (!ok) {
              // 原生闹钟登记/取消失败：恢复原开关状态，不假成功。
              _update((s) => s.backgroundAutoUpdate = !v);
            }
            if (mounted) {
              showBanner(
                context,
                !ok
                    ? tr(
                        '后台自动更新设置失败，已恢复原状态',
                        'Failed to change background auto-update; previous state restored',
                      )
                    : v
                    ? tr(
                        '后台检查已开启，系统择机唤醒检查到期并通知',
                        'Background checks on; iOS will wake the app to check expiry and notify',
                      )
                    : tr(
                        '后台检查已关闭，后台任务已取消',
                        'Background checks off; background tasks cancelled',
                      ),
                error: !ok,
              );
            }
          },
        ),
      ],
    );
  }

  /// 安装方式选择（iOS 五种）：真检测就绪状态，未就绪明确标注。
  Future<void> _pickInstallMethod(BuildContext context) async {
    final status = await PlatformBridge.instance.installMethodStatus();
    if (!context.mounted) return;
    const methods = [
      'auto',
      'inApp',
      'certificate',
      'trollStore',
      'container',
      'share',
    ];
    final index = await showChoiceSheet(
      context,
      title: tr('安装方式', 'Installation method'),
      labels: [
        tr('自动（按优先级）', 'Auto (by priority)'),
        tr('应用内安装', 'In-app install'),
        tr('证书安装', 'Certificate install'),
        tr('巨魔/越狱安装', 'TrollStore / jailbreak'),
        tr('容器运行', 'Container'),
        tr('分享/下载', 'Share / download'),
      ],
      subtitles: [
        settings.installPriority
            .map((m) => installMethodLabels[m] ?? m)
            .join(' → '),
        status.paired && status.appleIdLoggedIn
            ? tr('已配对并登录 Apple ID', 'Paired and signed in')
            : tr(
                '未就绪：需电脑配对一次并登录 Apple ID，免费账号 7 天续签、最多 3 个',
                'Not ready: pair once and sign in with Apple ID',
              ),
        status.hasCertificate
            ? tr('已导入证书', 'Certificate imported')
            : tr('未导入证书，在下方导入 .p12 与描述文件', 'No certificate yet'),
        tr(
          '仅 iOS 14.0–17.0 特定版本，系统检测不了是否已装巨魔',
          'iOS 14.0-17.0 only; TrollStore cannot be detected',
        ),
        status.liveContainerDetected
            ? tr('已检测到容器应用，突破 3 个上限', 'Container detected')
            : tr('未检测到容器应用', 'Container not detected'),
        tr('分享给侧载工具或存到文件', 'Share to a sideload tool or Files'),
      ],
      current: methods.indexOf(settings.installMethod).clamp(0, 5),
    );
    if (index == null || !context.mounted) return;
    _update((s) => s.installMethod = methods[index]);
    if (mounted) setState(() {});
  }

  /// 自动安装优先级调整：点一项上移一位，真实生效并持久化。
  Future<void> _installPrioritySheet(BuildContext context) async {
    var order = List<String>.of(settings.installPriority);
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => PrismScaffold(
          bar: prismBar(
            sheetContext,
            AppBar(
              leading: IconButton(
                onPressed: () => Navigator.of(sheetContext).pop(),
                icon: const GlyphIcon(Glyphs.close),
                tooltip: tr('关闭', 'Close'),
              ),
              title: Text(tr('自动安装优先级', 'Auto-install priority')),
              centerTitle: true,
            ),
          ),
          body: SectionsView(
            children: [
              generateSection(
                title: tr(
                  '点一项上移（越靠前优先级越高）',
                  'Click an item to move it up (the higher it is, the higher the priority)',
                ),
                footer:
                    tr(
                      '自动安装按此顺序真检测可用性，就绪的先用，',
                      'Auto install checks readiness in this order.',
                    ) +
                    tr(
                      '未就绪或失败顺延下一个，最后降级分享。改动立即生效。',
                      'Not ready or failed falls through to the next; share is last.',
                    ),
                items: [
                  for (var i = 0; i < order.length; i++)
                    DecorationListItem(
                      title: Text(
                        '${i + 1}. ${installMethodLabels[order[i]] ?? order[i]}',
                      ),
                      subtitle: Text(
                        i == 0
                            ? tr('最高优先级', 'Highest priority')
                            : tr('点按上移一位', 'Tap to move up'),
                      ),
                      trailing: i == 0
                          ? null
                          : const GlyphIcon(AppGlyphs.arrowUp, size: 16),
                      onPressed: i == 0
                          ? null
                          : () {
                              setSheetState(() {
                                final item = order.removeAt(i);
                                order.insert(i - 1, item);
                              });
                              _update(
                                (s) => s.installPriority = List.of(order),
                              );
                            },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 安装选择顺序调整：点一项上移一位，顺序真实生效并持久化。
  Future<void> _pickOrderSheet(BuildContext context) async {
    var order = List<String>.of(settings.pickOrder);
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => PrismScaffold(
          bar: prismBar(
            sheetContext,
            AppBar(
              leading: IconButton(
                onPressed: () => Navigator.of(sheetContext).pop(),
                icon: const GlyphIcon(Glyphs.close),
                tooltip: tr('关闭', 'Close'),
              ),
              title: Text(tr('安装选择顺序', 'Installation selection sequence')),
              centerTitle: true,
            ),
          ),
          body: SectionsView(
            children: [
              generateSection(
                title: tr(
                  '点一项上移（越靠前优先级越高）',
                  'Click an item to move it up (the higher it is, the higher the priority)',
                ),
                footer:
                    tr(
                      '默认自动按此顺序挑包；改动立即生效，',
                      'By default, packages are automatically picked in this order; changes take effect immediately.',
                    ) +
                    tr(
                      '记录页更新与详情下载都按新顺序。',
                      'Record updates and detail downloads use the new order.',
                    ),
                items: [
                  for (var i = 0; i < order.length; i++)
                    DecorationListItem(
                      title: Text(
                        '${i + 1}. ${pickCriteria[order[i]] ?? order[i]}',
                      ),
                      subtitle: Text(
                        i == 0
                            ? tr('最高优先级', 'Highest priority')
                            : tr('点按上移一位', 'Tap to move up'),
                      ),
                      trailing: i == 0
                          ? null
                          : const GlyphIcon(AppGlyphs.arrowUp, size: 16),
                      onPressed: i == 0
                          ? null
                          : () {
                              setSheetState(() {
                                final item = order.removeAt(i);
                                order.insert(i - 1, item);
                              });
                              _update((s) => s.pickOrder = List.of(order));
                              state.invalidateUpdateCache();
                            },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 翻译配置页：引擎顺序/开关真配置，翻译链按此走，改动即时生效。
  Widget _translateSection() {
    final order = settings.translateEngineOrder;
    final disabled = settings.translateEngineDisabled;
    return Column(
      children: [
        generateSection(
          title: tr('翻译功能', 'Translation'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.compass),
              title: Text(tr('翻译目标语言', 'Translate to')),
              subtitle: Text(
                settings.translateTarget == 'auto'
                    ? '${translateTargetOptions['auto']} · ${Translator.instance.targetLabel}'
                    : translateTargetOptions[settings.translateTarget] ??
                          settings.translateTarget,
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final keys = translateTargetOptions.keys.toList();
                final i = await showChoiceSheet(
                  context,
                  title: tr('翻译目标语言', 'Translate to'),
                  labels: [for (final k in keys) translateTargetOptions[k]!],
                  current: keys
                      .indexOf(settings.translateTarget)
                      .clamp(0, keys.length - 1),
                );
                if (i != null) {
                  _update((st) {
                    st.translateTarget = keys[i];
                    // 顺序未手动调过时，按新目标语种特调引擎链
                    // （手动调过的顺序不覆盖）。
                    if (isDefaultTranslateOrder(st.translateEngineOrder)) {
                      final resolved = resolveTranslateTarget(
                        st.translateTarget,
                        st.language,
                        WidgetsBinding
                            .instance
                            .platformDispatcher
                            .locale
                            .languageCode,
                        WidgetsBinding
                                .instance
                                .platformDispatcher
                                .locale
                                .countryCode ??
                            '',
                      );
                      st.translateEngineOrder = recommendedTranslateEngineOrder(
                        resolved,
                      );
                    }
                  });
                }
              },
            ),
            _switchRow(
              glyph: AppGlyphs.link,
              title: tr('自动翻译', 'Auto-translate'),
              subtitle: tr(
                '总开关，默认开：所有界面自动译为${Translator.instance.targetLabel}；关掉后各分项都不自动译，手动翻译仍可用',
                'Master switch, on by default: auto-translate everywhere; manual translation still works when off',
              ),
              value: settings.autoTranslate,
              onChanged: (v) => _update((s) => s.autoTranslate = v),
            ),
            _switchRow(
              glyph: AppGlyphs.translate,
              title: tr('顶栏翻译按钮', 'Top bar translation button'),
              subtitle: tr(
                '顶栏右侧的翻译按钮，默认关闭；开启后发现/搜索/收藏等标签页卡片简介才翻译，关闭恢复原文，也可直接点顶栏按钮开关',
                'Button at the right of the top bar, off by default; when on, card descriptions on tab pages are translated, when off the original shows',
              ),
              value: settings.tabBarTranslate,
              onChanged: (v) => _update((s) {
                s.tabBarTranslate = v;
                if (v) {
                  s.autoTranslate = true;
                  s.autoTranslateCards = true;
                }
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.compass,
              title: tr('列表卡片简介', 'List card descriptions'),
              subtitle: tr(
                '发现/搜索/收藏/星标等列表卡片简介翻译；还需开启上方顶栏翻译按钮（默认关）',
                'Auto-translate descriptions on Discover/Search/Favorites cards',
              ),
              value: settings.autoTranslateCards,
              onChanged: (v) => _update((s) {
                s.autoTranslateCards = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.star,
              title: tr('详情页简介', 'Detail description'),
              subtitle: tr(
                '进仓库详情自动翻译简介，默认开；可点「恢复原文」切回',
                'Auto-translate the repo description on the detail page',
              ),
              value: settings.autoTranslateDetail,
              onChanged: (v) => _update((s) {
                s.autoTranslateDetail = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.refresh,
              title: tr('更新内容', 'Release notes'),
              subtitle: tr(
                '详情页更新内容自动翻译，默认开；可切回原文',
                'Auto-translate release notes on the detail page',
              ),
              value: settings.autoTranslateNotes,
              onChanged: (v) => _update((s) {
                s.autoTranslateNotes = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.link,
              title: tr('主题标签', 'Topic tags'),
              subtitle: tr(
                '详情页主题小标签翻译，默认关闭；也可点详情页「翻译标签」手动译，点按标签仍按原标签搜索',
                'Auto-translate topic tags; tapping still searches the original tag',
              ),
              value: settings.autoTranslateTopics,
              onChanged: (v) => _update((s) {
                s.autoTranslateTopics = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.link,
              title: tr('浏览器网页', 'Browser pages'),
              subtitle: tr(
                '内置浏览器页面自动译为${Translator.instance.targetLabel}，默认开，也可在浏览器菜单开关',
                'Auto-translate built-in browser pages; also toggleable in the browser menu',
              ),
              value: settings.browserTranslate,
              onChanged: (v) => _update((s) {
                s.browserTranslate = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: tr('翻译搜索', 'Translated search'),
              subtitle: tr(
                '母语词扩展英文再搜（如下载器→downloader），默认开',
                'Expand native-language words to English when searching',
              ),
              value: settings.translationSearch,
              onChanged: (v) => _update((s) {
                s.translationSearch = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
          ],
        ),
        generateSection(
          title: tr(
            '翻译引擎（点按上移，开关启停）',
            'Translation engine (tap to move up, switch to start and stop)',
          ),
          footer:
              tr(
                '已按目标语种（${Translator.instance.targetLabel}）特调默认顺序：',
                'The default order has been specially adjusted according to the target language (${Translator.instance.targetLabel}):',
              ) +
              tr(
                '译中文国内引擎优先，译其他语种国际多语种引擎优先。',
                'Domestic engines for Chinese translation are given priority, and international multilingual engines for translation into other languages are given priority.',
              ) +
              tr(
                '仓库简介/更新内容与浏览器翻译按此顺序逐个尝试，失败自动切下一个，',
                'Repository introduction/update content and browser translation are tried one by one in this order. If it fails, the next one will be automatically cut.',
              ) +
              tr(
                '界面标注实际命中引擎。全部免费免配置，不带账号与令牌。至少保留一个开启。',
                'Interface annotation actually hits the engine. All free and configuration-free, no account or token required. Leave at least one open.',
              ) +
              tr(
                '打开软件时会后台测速各类翻译，未手动调过顺序时优先用测速最快的；手动调过顺序则按你的顺序。',
                'On opening the app, translation engines are speed-tested in the background and the fastest is preferred unless you have manually reordered them.',
              ),
          items: [
            for (var i = 0; i < order.length; i++)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.link),
                title: Text(
                  '${i + 1}. ${translateEngineLabels[order[i]] ?? order[i]}',
                ),
                subtitle: Text(
                  '${translateEngineNotes[order[i]] ?? ''}'
                  '${Translator.instance.latencyMs[order[i]] != null ? tr(' · 上次测速 ${Translator.instance.latencyMs[order[i]]} 毫秒', ' · Last speed test ${Translator.instance.latencyMs[order[i]]} ms') : ''}'
                  '${i == 0 ? tr(' · 最高优先级', '·Highest priority') : tr(' · 点按上移一位', '· Tap to move up')}',
                ),
                trailing: CNSwitch(
                  value: !disabled.contains(order[i]),
                  onChanged: (v) {
                    if (!v &&
                        resolveTranslateEngines(order, [
                          ...disabled,
                          order[i],
                        ]).isEmpty) {
                      showBanner(
                        context,
                        tr(
                          '至少保留一个翻译引擎开启',
                          'Keep at least one translation engine open',
                        ),
                        error: true,
                      );
                      return;
                    }
                    _update((s) {
                      s.translateEngineDisabled = v
                          ? s.translateEngineDisabled
                                .where((e) => e != order[i])
                                .toList()
                          : [...s.translateEngineDisabled, order[i]];
                    });
                  },
                ),
                onPressed: i == 0
                    ? null
                    : () => _update((s) {
                        final next = List<String>.of(s.translateEngineOrder);
                        final item = next.removeAt(i);
                        next.insert(i - 1, item);
                        s.translateEngineOrder = next;
                      }),
              ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: Text(
                tr(
                  '按目标语种恢复推荐顺序',
                  'Restore recommendation order by target language',
                ),
              ),
              subtitle: Text(
                tr(
                  '${recommendedTranslateEngineOrder(Translator.instance.target).map((id) => translateEngineLabels[id] ?? id).join(' → ')}，全部开启',
                  '${recommendedTranslateEngineOrder(Translator.instance.target).map((id) => translateEngineLabels[id] ?? id).join(' → ')}, all enabled',
                ),
              ),
              onPressed: () => _update((s) {
                s.translateEngineOrder = recommendedTranslateEngineOrder(
                  Translator.instance.target,
                );
                s.translateEngineDisabled = [];
              }),
            ),
          ],
        ),
      ],
    );
  }

  Widget _appearanceSection() {
    const themeModes = ['system', 'light', 'dark', 'pureBlack'];
    final themeLabels = [
      tr('跟随系统', 'System'),
      tr('浅色', 'Light'),
      tr('深色', 'Dark'),
      tr('纯黑', 'Pure black'),
    ];
    const colorStyles = ['vivid', 'tinted', 'soft', 'monochrome'];
    final colorStyleLabels = [
      tr('鲜艳', 'Vivid'),
      tr('染色', 'Tinted'),
      tr('柔和', 'Soft'),
      tr('单色', 'Monochrome'),
    ];
    final glassLabels = [
      tr('关闭', 'Close'),
      tr('标准（流畅优先）', 'Standard (smooth priority)'),
      tr(
        '超强（折射明显，更吃性能）',
        'Super strong (obvious refraction, more performance)',
      ),
      tr(
        '全局液态玻璃（所有可点击与卡片全玻璃，最吃性能）',
        'Global liquid glass (every tappable & card glass, heaviest)',
      ),
    ];
    final frameLabels = [
      tr('关闭', 'Close'),
      tr('默认', 'Default'),
      tr('极其明显', 'Very prominent'),
    ];
    final seedName = seedColorPresets
        .where((preset) => preset.color == settings.seedColor)
        .map((preset) => preset.name)
        .firstOrNull;
    return generateSection(
      title: tr('外观与个性化', 'Appearance & personalization'),
      footer: tr(
        '玻璃档位显式传参：标准档流畅优先，超强档折射更明显但更吃性能；全局液态玻璃把所有按钮、卡片、列表行、词条、输入框都换成玻璃效果，就是这么夸张，最吃性能，低端机可能掉帧。',
        'The glass gear explicitly transmits parameters: the standard gear is smoother and the super gear has more obvious refraction but requires more performance; global liquid glass turns every button, card, list row, chip and input into glass — deliberately exaggerated and the heaviest, so low-end devices may drop frames.',
      ),
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('语言', 'Language')),
          subtitle: Text(L10n.pickerLabelOf(settings.language)),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('语言', 'Language'),
              labels: L10n.pickerLabels,
              current: L10n.pickerIndexOf(settings.language),
            );
            if (i != null)
              _update((s) {
                s.language = uiLanguageSettingValues[i];
                L10n.setting = s.language;
                // 界面语言变了、翻译目标跟随 auto 时，引擎链随语种特调。
                if (s.translateTarget == 'auto' &&
                    isDefaultTranslateOrder(s.translateEngineOrder)) {
                  s.translateEngineOrder = recommendedTranslateEngineOrder(
                    resolveTranslateTarget(
                      s.translateTarget,
                      s.language,
                      WidgetsBinding
                          .instance
                          .platformDispatcher
                          .locale
                          .languageCode,
                      WidgetsBinding
                              .instance
                              .platformDispatcher
                              .locale
                              .countryCode ??
                          '',
                    ),
                  );
                }
              });
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('主题', 'Theme')),
          subtitle: Text(
            themeLabels[themeModes
                .indexOf(settings.themeMode)
                .clamp(0, themeLabels.length - 1)],
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('主题', 'Theme'),
              labels: themeLabels,
              current: themeModes
                  .indexOf(settings.themeMode)
                  .clamp(0, themeLabels.length - 1),
            );
            if (i != null) _update((s) => s.themeMode = themeModes[i]);
          },
        ),
        DecorationListItem(
          leading: _ColorDot(Color(settings.seedColor)),
          title: Text(tr('种子色', 'Seed color')),
          subtitle: Text(seedName ?? tr('自定义颜色', 'Custom color')),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('种子色', 'Seed color'),
              labels: [for (final p in seedColorPresets) p.name],
              leadings: [
                for (final p in seedColorPresets) _ColorDot(Color(p.color)),
              ],
              current: seedColorPresets.indexWhere(
                (p) => p.color == settings.seedColor,
              ),
            );
            if (i != null)
              _update((s) => s.seedColor = seedColorPresets[i].color);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('配色风格', 'Color matching style')),
          subtitle: Text(
            colorStyleLabels[colorStyles
                .indexOf(settings.colorStyle)
                .clamp(0, colorStyleLabels.length - 1)],
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('配色风格', 'Color matching style'),
              labels: colorStyleLabels,
              current: colorStyles
                  .indexOf(settings.colorStyle)
                  .clamp(0, colorStyleLabels.length - 1),
            );
            if (i != null) _update((s) => s.colorStyle = colorStyles[i]);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('液态玻璃', 'Liquid glass')),
          subtitle: Text(glassLabels[settings.glass.clamp(0, 3)]),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('液态玻璃', 'Liquid glass'),
              labels: glassLabels,
              current: settings.glass.clamp(0, 3),
            );
            if (i != null) _update((s) => s.glass = i);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.phone),
          title: Text(tr('图标框', 'Icon box')),
          subtitle: Text(
            '${frameLabels[settings.iconFrameMode.clamp(0, 2)]} · '
            '${settings.iconFrameColor == 0 ? tr('颜色跟随主题', 'Color follows theme') : tr('自定义颜色', 'Custom color')}',
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('图标框', 'Icon box'),
              labels: frameLabels,
              subtitles: [
                tr(
                  '头像与应用图标不描边',
                  'Avatars and application icons are not outlined',
                ),
                tr('默认描边', 'Default stroke'),
                tr('加粗高对比描边', 'Bold high contrast strokes'),
              ],
              current: settings.iconFrameMode.clamp(0, 2),
            );
            if (i != null) _update((s) => s.iconFrameMode = i);
          },
        ),
        DecorationListItem(
          leading: _ColorDot(
            settings.iconFrameColor == 0
                ? context.colorScheme.primary
                : Color(settings.iconFrameColor),
          ),
          title: Text(tr('图标框颜色', 'Icon box color')),
          subtitle: Text(
            settings.iconFrameColor == 0
                ? tr('跟随主题', 'Follow theme')
                : seedColorPresets
                          .where((p) => p.color == settings.iconFrameColor)
                          .map((p) => p.name)
                          .firstOrNull ??
                      tr('自定义颜色', 'Custom color'),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('图标框颜色', 'Icon box color'),
              labels: [
                tr('跟随主题', 'Follow theme'),
                for (final p in seedColorPresets) p.name,
              ],
              leadings: [
                _ColorDot(context.colorScheme.primary),
                for (final p in seedColorPresets) _ColorDot(Color(p.color)),
              ],
              current: settings.iconFrameColor == 0
                  ? 0
                  : () {
                      final idx = seedColorPresets.indexWhere(
                        (p) => p.color == settings.iconFrameColor,
                      );
                      return idx < 0 ? -1 : idx + 1;
                    }(),
            );
            if (i != null)
              _update(
                (s) => s.iconFrameColor = i == 0
                    ? 0
                    : seedColorPresets[i - 1].color,
              );
          },
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('减动画', 'Subtract animation'),
          subtitle: tr(
            '应用层拦截动画时长；标签栏果冻等库内漏网件仍会动',
            'The application layer intercepts the animation duration; leaky network components in the library such as tab bar jelly will still move',
          ),
          value: settings.reduceMotion,
          onChanged: (v) => _update((s) => s.reduceMotion = v),
        ),
        _switchRow(
          glyph: AppGlyphs.info,
          title: tr('触感反馈', 'Tactile feedback'),
          subtitle: tr(
            '应用内按钮点按轻震动；标签栏震动不受此控制',
            'In-app button taps lightly vibrate; tab bar vibration is not controlled by this',
          ),
          value: settings.haptics,
          onChanged: (v) {
            _update((s) => s.haptics = v);
            hapticsEnabled = v;
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('应用图标', 'App icon')),
          subtitle: Text(
            tr(
              '默认纯黑梯形白猫，可切换浅色/深色备用图标；iOS 18 深色与染色变体随系统外观',
              'Switch alternate light/dark icons; iOS 18 dark and tinted variants follow the system',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final current = await PlatformBridge.instance.alternateIconName();
            if (!mounted) return;
            final labels = [
              tr('默认图标', 'Default icon'),
              tr('浅色备用图标', 'Light alternate icon'),
              tr('深色备用图标', 'Dark alternate icon'),
            ];
            final names = <String?>[null, 'AppIconLight', 'AppIconDark'];
            final i = await showChoiceSheet(
              context,
              title: tr('应用图标', 'App icon'),
              labels: labels,
              current: names.indexOf(current).clamp(0, 2),
            );
            if (i == null) return;
            final ok = await PlatformBridge.instance.setAlternateIcon(names[i]);
            if (mounted) {
              showBanner(
                context,
                ok
                    ? tr('应用图标已切换', 'App icon changed')
                    : tr(
                        '切换失败：当前签名可能不支持备用图标',
                        'Failed: alternate icons may not survive this signing',
                      ),
                error: !ok,
              );
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.info),
          title: Text(tr('大字号封顶', 'Large font size cap')),
          subtitle: Text(
            tr(
              '系统字体放大时最多 ${settings.maxTextScale.toStringAsFixed(1)} 倍',
              'System fonts can be enlarged up to ${settings.maxTextScale.toStringAsFixed(1)} times',
            ),
          ),
          onPressed: () async {
            final v = await showAppNumberDialog(
              context,
              title: tr('大字号封顶', 'Large font size cap'),
              value: settings.maxTextScale,
              min: 1.0,
              max: 2.0,
              suffixText: tr('倍', 'Times'),
            );
            if (v != null) _update((s) => s.maxTextScale = v);
          },
          trailing: NumberStepperTrailing(
            value: settings.maxTextScale,
            valueLabel: settings.maxTextScale.toStringAsFixed(1),
            min: 1.0,
            max: 2.0,
            step: 0.1,
            semanticLabel: tr('大字号封顶', 'Large font size cap'),
            onChanged: (v) =>
                _update((s) => s.maxTextScale = (v * 10).round() / 10),
            onTapValue: () async {
              final v = await showAppNumberDialog(
                context,
                title: tr('大字号封顶', 'Large font size cap'),
                value: settings.maxTextScale,
                min: 1.0,
                max: 2.0,
                suffixText: tr('倍', 'Times'),
              );
              if (v != null) _update((s) => s.maxTextScale = v);
            },
          ),
        ),
      ],
    );
  }

  Widget _librarySection() {
    return generateSection(
      title: tr('安装记录', 'Install records'),
      footer: tr(
        'iOS 不允许应用读取已装应用列表，因此这里不做自动识别；记录来自 GitApps 发起的下载与安装，外部工具装的应用到期时间可能未知。',
        'iOS does not let apps read the installed-app list, so there is no automatic recognition here; records come from installs started in GitApps.',
      ),
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.phone),
          title: Text(tr('安装/续签记录', 'Install / renewal records')),
          subtitle: Text(
            tr(
              '查看签名到期倒计时并一键续签；删除记录不会卸载应用',
              'See signing expiry and renew; deleting a record does not uninstall the app',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => pushPage(
            context,
            () => PrismScaffold(
              bar: prismBar(context, AppBar(title: Text(tr('记录', 'Records')))),
              body: InstalledPage(state: state),
            ),
          ),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('续签到期提醒', 'Renewal expiry reminders'),
          subtitle: tr(
            '签名快到期时本地通知提醒一键续签（免费账号 7 天）',
            'Local notification before signing expires',
          ),
          value: settings.expiryReminder,
          onChanged: (v) async {
            _update((s) => s.expiryReminder = v);
            if (v) {
              await PlatformBridge.instance.requestNotificationPermission();
            }
          },
        ),
      ],
    );
  }

  Widget _advancedSection() {
    return generateSection(
      title: tr('高级与诊断', 'Advanced & diagnostics'),
      footer:
          tr(
            '预加载与缓存结合：提前拉下一页、其他分类与头像并落盘缓存，断网先显示旧的、联网换新的；新鲜缓存不重复拉，优先补没缓存的分类；',
            'Preload works with the cache: next pages, other categories and avatars are fetched ahead and saved to the on-disk cache, so offline shows the old content first and new content replaces it when online; fresh cache is not refetched, and categories without cache are filled first;',
          ) +
          tr(
            '页数越大越流畅，也越费流量。关掉后只在滚动到底时加载。',
            'The larger the number of pages, the smoother it will be, and the more traffic will be consumed. After turning it off, it will only load when scrolling to the bottom.',
          ),
      items: [
        _switchRow(
          glyph: AppGlyphs.external,
          title: tr('内置浏览器', 'Built-in browser'),
          subtitle: settings.useBuiltInBrowser
              ? tr(
                  '已开启：仓库主页与开发者链接在应用内打开，下载链接走下载引擎',
                  'Enabled: The repository homepage and developer links are opened in the app, and the download links go to the download engine.',
                )
              : tr(
                  '已关闭：网页跳系统浏览器打开（登录授权与编辑资料仍在软件内）',
                  'Closed: The webpage jumps to the system browser and is opened (login authorization and editing information are still within the software)',
                ),
          value: settings.useBuiltInBrowser,
          onChanged: (v) => _update((s) => s.useBuiltInBrowser = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(
            tr('用 GitApps 打开 GitHub 链接', 'Open GitHub links with GitApps'),
          ),
          subtitle: Text(
            tr(
              'iOS 不允许抢占 github.com 默认打开；在浏览器点分享选 GitApps，或复制链接回 GitApps 粘贴，仓库链接直达详情',
              'iOS does not allow taking over github.com links; use Share to GitApps or paste the link in GitApps',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () {
            if (context.mounted) {
              showBanner(
                context,
                tr(
                  '在浏览器打开仓库页，点分享按钮选 GitApps 即可直达详情',
                  'Open a repo in the browser, tap Share and choose GitApps',
                ),
              );
            }
          },
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('预加载', 'Preload'),
          subtitle: settings.preloadEnabled
              ? tr(
                  '已开启：提前加载并缓存后续页、其他分类与头像',
                  'Enabled: Preload and cache subsequent pages, other categories and avatars',
                )
              : tr(
                  '已关闭：滚动到底才加载下一页',
                  'Closed: Scroll to the end before loading the next page',
                ),
          value: settings.preloadEnabled,
          onChanged: (v) => _update((s) => s.preloadEnabled = v),
        ),
        DecorationListItem(
          separated: false,
          title: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr(
                    '预加载页数（当前 ${settings.preloadPages} 页）',
                    'Number of preloaded pages (currently ${settings.preloadPages} pages)',
                  ),
                  style: context.listTitleStyle,
                ),
                const SizedBox(height: 8),
                SegmentedControl<int>(
                  segments: [
                    (1, tr('1 页', '1 page')),
                    (2, tr('2 页', '2 pages')),
                    (3, tr('3 页', '3 pages')),
                  ],
                  value: settings.preloadPages.clamp(1, 3),
                  onChanged: (v) => _update((s) => s.preloadPages = v),
                ),
              ],
            ),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: Text(tr('帧率诊断', 'Frame rate diagnostics')),
          subtitle: Text(FrameStats.instance.summary),
          trailing: CNSwitch(
            value: settings.frameDiagnostics,
            onChanged: (v) {
              state.updateSettings((s) => s.frameDiagnostics = v);
              FrameStats.instance.setEnabled(v);
              if (v) FrameStats.instance.reset();
              setState(() {});
            },
          ),
          onPressed: settings.frameDiagnostics
              ? () {
                  FrameStats.instance.reset();
                  setState(() {});
                  showBanner(
                    context,
                    tr(
                      '帧率统计已清零，滑动列表后再回来查看',
                      'The frame rate statistics have been cleared. Please check back after sliding the list.',
                    ),
                  );
                }
              : null,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: Text(tr('最近错误记录', 'Recent error log')),
          subtitle: Text(
            AppErrorLog.instance.entries.isEmpty
                ? tr('暂无错误记录', 'No errors logged')
                : AppErrorLog.instance.entries
                      .take(3)
                      .map((e) => '[${e.source}] ${e.message}')
                      .join('\n'),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: AppErrorLog.instance.entries.isEmpty
              ? null
              : () {
                  AppErrorLog.instance.clear();
                  setState(() {});
                  showBanner(context, tr('错误记录已清除', 'Error log cleared'));
                },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: Text(tr('重新查看启动引导', 'Recheck boot boot')),
          subtitle: Text(
            tr(
              '5 页功能介绍与配置导入导出',
              '5 pages of function introduction and configuration import and export',
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => Navigator.of(context).push(
            NoDragCardRoute(
              builder: (_) => OnboardingPage(
                state: state,
                onDone: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 数据管理（lhj 定版单独板块）：散在下载/应用库/高级/外观里的
  /// 数据项全部汇总到这里，原位置不再重复放。全部真操作、带确认。
  Widget _dataSection() {
    return Column(
      children: [
        generateSection(
          title: tr('本机数据概览', 'Native data overview'),
          footer: tr(
            '以下数据都只存在本机；登录令牌加密存本机，不在备份里，也不在这里清除（退出登录在「我的」）。',
            'The following data only exists on this machine; the login token is encrypted and stored on this machine, and is not in the backup, nor is it cleared here (log out in "My").',
          ),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.folder),
              title: Text(tr('数据概览', 'Data overview')),
              subtitle: Text(
                tr(
                      '${state.favoriteLabel} ${state.favorites.length} 个 · ',
                      '${state.favoriteLabel} ${state.favorites.length} ·',
                    ) +
                    tr(
                      '识别记录 ${state.matches.length} 条 · ',
                      'Identification records ${state.matches.length} ·',
                    ) +
                    tr(
                      '待确认安装 ${state.pendingInstalls.length} 条 · ',
                      'Pending installation confirmation ${state.pendingInstalls.length} items ·',
                    ) +
                    tr(
                      '已下载包 ${state.downloadedPackages.length} 个 · ',
                      'Downloaded packages ${state.downloadedPackages.length} ·',
                    ) +
                    tr(
                      '搜索历史 ${state.searchHistory.length} 条',
                      'Search history ${state.searchHistory.length}',
                    ) +
                    '${_cacheBytes == null ? '' : tr(' · 下载缓存 ${formatBytes(_cacheBytes ?? 0)}', '· Download cache ${formatBytes(_cacheBytes ?? 0)}')}',
              ),
            ),
          ],
        ),
        generateSection(
          title: tr('备份与恢复', 'Backup and recovery'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.download),
              title: Text(tr('导出配置', 'Export configuration')),
              subtitle: Text(
                tr(
                  '设置/收藏/关联/安装记录存为一个备份文件，不含密码令牌',
                  'Settings/Favorites/Associations/Installation records are saved as a backup file, excluding password tokens',
                ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final ok = await PlatformBridge.instance.exportBackupFile(
                  'gitapps-backup.json',
                  state.exportBackup(),
                );
                if (mounted) {
                  showBanner(
                    context,
                    ok
                        ? tr('备份已导出', 'Backup exported')
                        : tr('已取消导出', 'Export canceled'),
                  );
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: Text(tr('导入配置', 'Import configuration')),
              subtitle: Text(
                tr(
                  '从备份文件导入，校验通过才替换现有数据',
                  'Import from the backup file and replace the existing data only after the verification is passed.',
                ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final text = await PlatformBridge.instance.importBackupFile();
                if (text == null || !mounted) return;
                final ok = await _confirm(
                  context,
                  tr('恢复备份？', 'Restore backup?'),
                  tr(
                    '当前设置、收藏、关联与安装记录会被备份内容替换。',
                    'Current settings, favorites, associations and installation records will be replaced with the backup content.',
                  ),
                );
                if (ok != true || !mounted) return;
                try {
                  state.importBackup(text);
                  // 恢复副作用全同步：帧诊断/触感/图标框/后台任务/缓存大小，
                  // 外壳主题等经 state 通知即时重建，不留旧状态。
                  FrameStats.instance.setEnabled(
                    state.settings.frameDiagnostics,
                  );
                  hapticsEnabled = state.settings.haptics;
                  iconFrameMode = state.settings.iconFrameMode;
                  iconFrameColor = state.settings.iconFrameColor;
                  final backgroundOk = await PlatformBridge.instance
                      .setBackgroundAutoUpdate(
                        state.settings.backgroundAutoUpdate,
                      );
                  await _refreshCache();
                  if (!mounted) return;
                  setState(() {});
                  showBanner(
                    context,
                    backgroundOk
                        ? tr('备份恢复完成', 'Backup and restore completed')
                        : tr(
                            '备份已恢复，但后台自动更新任务同步失败，请重新开关一次',
                            'Backup restored, but background auto-update sync failed; toggle it once more',
                          ),
                    error: !backgroundOk,
                  );
                } catch (e) {
                  showBanner(
                    context,
                    tr(
                      '恢复失败，现有数据未改动：${e is FormatException ? e.message : e}',
                      'Restore failed, existing data has not been changed: ${e is FormatException ? e.message : e}',
                    ),
                    error: true,
                  );
                }
              },
            ),
          ],
        ),
        generateSection(
          title: tr('下载数据', 'Download data'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.folder),
              title: Text(tr('下载缓存', 'Download cache')),
              subtitle: Text(
                _cacheBytes == null
                    ? state.downloadDir
                    : '${formatBytes(_cacheBytes ?? 0)} · ${state.downloadDir}',
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final ok = await _confirm(
                  context,
                  tr('清空下载缓存？', 'Clear download cache?'),
                  tr(
                    '下载目录里的 IPA 文件会被删除，已安装的应用不受影响。',
                    'The IPA files in the download directory will be deleted, and installed applications will not be affected.',
                  ),
                );
                if (ok == true) {
                  final cleared = await state.clearCache();
                  await _refreshCache();
                  if (mounted) {
                    showBanner(
                      context,
                      cleared
                          ? tr('下载缓存已清空', 'Download cache cleared')
                          : tr(
                              '正在下载，不能清空缓存',
                              'Downloading, cannot clear cache',
                            ),
                      error: !cleared,
                    );
                  }
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('清理已下载包', 'Clean downloaded packages')),
              subtitle: Text(
                state.downloadedPackages.isEmpty
                    ? tr(
                        '暂无已下载包记录',
                        'There is no downloaded package record yet',
                      )
                    : tr(
                        '已记录 ${state.downloadedPackages.length} 个，清理后需重新下载',
                        '${state.downloadedPackages.length} has been recorded and needs to be downloaded again after cleaning.',
                      ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final ok = await _confirm(
                  context,
                  tr('清理已下载包？', 'Clean downloaded packages?'),
                  tr(
                    '已下载的安装包文件会被删除，已安装的应用不受影响，之后需重新下载。',
                    'The downloaded IPA package file will be deleted, but the installed applications will not be affected and will need to be downloaded again.',
                  ),
                );
                if (ok != true || !mounted) return;
                final count = state.clearDownloadedPackages();
                await _refreshCache();
                if (!mounted) return;
                showBanner(
                  context,
                  count < 0
                      ? tr(
                          '正在下载，不能清理已下载包',
                          'Downloading, cannot clean downloaded packages',
                        )
                      : tr(
                          '已清理 $count 个已下载包',
                          'Cleaned $count downloaded packages',
                        ),
                  error: count < 0,
                );
                setState(() {});
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(
                tr('清除待确认安装记录', 'Clear pending installation records'),
              ),
              subtitle: Text(
                state.pendingInstalls.isEmpty
                    ? tr(
                        '暂无待确认安装记录',
                        'There is no installation record yet to be confirmed.',
                      )
                    : tr(
                        '共 ${state.pendingInstalls.length} 条，只删记录，不卸载应用、不删已下载包',
                        'Total ${state.pendingInstalls.length} items, only delete records, do not uninstall applications, do not delete downloaded packages',
                      ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: state.pendingInstalls.isEmpty
                  ? null
                  : () async {
                      final ok = await _confirm(
                        context,
                        tr('清除待确认安装记录？', 'Clear pending installation records?'),
                        tr(
                          '记录页待处理安装包列表会清空；已下载包与已装应用不动。',
                          'The pending-package list in Records will be cleared; downloaded packages and installed apps are untouched.',
                        ),
                      );
                      if (ok == true && mounted) {
                        state.clearPendingInstalls();
                        setState(() {});
                        showBanner(
                          context,
                          tr(
                            '待确认安装记录已清除',
                            'Pending confirmation that the installation record has been cleared',
                          ),
                        );
                      }
                    },
            ),
          ],
        ),
        generateSection(
          title: tr('关联与历史', 'Links and history'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('清除关联记录', 'Clear link records')),
              subtitle: Text(
                tr(
                  '已保存 ${state.matches.length} 条关联记录',
                  '${state.matches.length} link records saved',
                ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final ok = await _confirm(
                  context,
                  tr('清除关联记录？', 'Clear link records?'),
                  tr(
                    '手动/历史关联记录会被清掉；收藏与安装/续签记录不动。需要时可搜索仓库或粘贴链接重新关联。',
                    'Manual/history link records will be cleared; favorites and install/renewal records stay. Link again by search or pasted URL when needed.',
                  ),
                );
                if (ok == true) {
                  state.clearRecognition();
                  if (mounted) {
                    setState(() {});
                    showBanner(context, tr('关联记录已清除', 'Link records cleared'));
                  }
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('清除搜索历史', 'Clear search history')),
              subtitle: Text(
                state.searchHistory.isEmpty
                    ? tr('暂无搜索历史', 'No search history yet')
                    : tr(
                        '共 ${state.searchHistory.length} 条，清除后搜索页不再显示最近搜索',
                        'A total of ${state.searchHistory.length} items. After clearing, the search page will no longer display recent searches.',
                      ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: state.searchHistory.isEmpty
                  ? null
                  : () async {
                      final ok = await _confirm(
                        context,
                        tr('清除搜索历史？', 'Clear search history?'),
                        tr(
                          '最近搜索记录会被清空，热门搜索不受影响。',
                          'Recent search history will be cleared, and popular searches will not be affected.',
                        ),
                      );
                      if (ok == true && mounted) {
                        state.clearSearchHistory();
                        setState(() {});
                        showBanner(
                          context,
                          tr('搜索历史已清除', 'Search history cleared'),
                        );
                      }
                    },
            ),
          ],
        ),
        generateSection(
          title: tr('重置', 'Reset'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: Text(tr('恢复个性化默认', 'Restore personalized defaults')),
              subtitle: Text(
                tr(
                  '重置外观、启动项、标签栏显示与预加载，不动收藏/识别/记录',
                  'Reset appearance, startup items, tab bar display and preloading, and do not move collection/recognition/recording',
                ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _resetPersonalization(context),
            ),
          ],
        ),
      ],
    );
  }

  /// 标签栏定制 + 首页自定义合并为一个板块（lhj 2026-12-23）。
  Widget _tabsHomeSection() {
    return Column(
      children: [
        generateSection(
          title: tr('标签栏定制', 'Tab bar customization'),
          footer: tr(
            '发现与设置不能取消；取消后改在设置主页进入。',
            'Discovery and settings cannot be canceled; after canceling, enter on the settings home page.',
          ),
          items: [
            _switchRow(
              glyph: Glyphs.search,
              title: tr('搜索显示在标签栏', 'Searches appear in the tab bar'),
              subtitle: tr(
                '关掉后在设置主页进入搜索',
                'After turning it off, enter the search on the settings home page.',
              ),
              value: settings.showSearchTab,
              onChanged: (v) => _update((s) {
                s.showSearchTab = v;
                if (!v) s.separateSearchButton = false;
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.phone,
              title: tr('记录显示在标签栏', 'Records are shown in the tab bar'),
              subtitle: tr(
                '关掉后在设置主页进入记录',
                'After turning it off, open Records from Settings.',
              ),
              value: settings.showLibraryTab,
              onChanged: (v) => _update((s) => s.showLibraryTab = v),
            ),
            _switchRow(
              glyph: AppGlyphs.star,
              title: tr(
                '${state.favoriteLabel}显示在标签栏',
                '${state.favoriteLabel}Displayed in the tab bar',
              ),
              subtitle: tr(
                '关掉后在设置主页进入${state.favoriteLabel}',
                'After turning it off, go to the settings homepage and enter ${state.favoriteLabel}',
              ),
              value: settings.showFavoritesTab,
              onChanged: (v) => _update((s) => s.showFavoritesTab = v),
            ),
            _switchRow(
              glyph: AppGlyphs.info,
              title: tr('关于显示在标签栏', 'About displaying in tab bar'),
              subtitle: tr(
                '关掉后在设置主页进入关于',
                'After turning it off, go to the Settings homepage and enter About',
              ),
              value: settings.showAboutTab,
              onChanged: (v) => _update((s) => s.showAboutTab = v),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: tr('独立搜索按钮样式', 'Independent search button style'),
              subtitle: tr(
                '开启后搜索单独列在标签栏旁的圆形按钮；默认关，搜索在标签栏内',
                'When turned on, search for the circular button listed separately next to the tab bar; the default is off, and the search is in the tab bar.',
              ),
              value: settings.separateSearchButton,
              onChanged: (v) => _update((s) {
                s.separateSearchButton = v;
                if (v) s.showSearchTab = true;
              }),
            ),
            DecorationListItem(
              leading: const GlyphIcon(Glyphs.search),
              title: Text(tr('独立搜索按钮位置', 'Standalone search button position')),
              subtitle: Text(
                settings.separateSearchSide == 'left'
                    ? tr(
                        '左侧（标签栏左边）；开启独立搜索按钮后生效',
                        'Left of the tab bar; applies when the standalone search button is on',
                      )
                    : tr(
                        '右侧（标签栏右边）；开启独立搜索按钮后生效',
                        'Right of the tab bar; applies when the standalone search button is on',
                      ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                final chosen = await showChoiceSheet(
                  context,
                  title: tr('独立搜索按钮位置', 'Standalone search button position'),
                  labels: [tr('左侧', 'Left'), tr('右侧', 'Right')],
                  current: settings.separateSearchSide == 'left' ? 0 : 1,
                );
                if (chosen != null) {
                  _update(
                    (s) =>
                        s.separateSearchSide = chosen == 0 ? 'left' : 'right',
                  );
                }
              },
            ),
            _switchRow(
              glyph: Glyphs.eye,
              title: tr('仅选中标签显示文字', 'Label only on selected tab'),
              subtitle: tr(
                '开启后只有当前标签显示文字，其余只显示图标；默认关',
                'When on, only the current tab shows its label, others show icons only. Off by default.',
              ),
              value: settings.tabBarSelectedLabelOnly,
              onChanged: (v) => _update((s) {
                s.tabBarSelectedLabelOnly = v;
                if (v) s.tabBarIconOnly = false;
              }),
            ),
            _switchRow(
              glyph: Glyphs.eyeOff,
              title: tr('仅图标标签栏', 'Icon-only tab bar'),
              subtitle: tr(
                '开启后标签栏全部只显示图标、不显示文字；默认关，与仅选中互斥',
                'When on, the tab bar shows icons only with no labels. Off by default, mutually exclusive with label-on-selected.',
              ),
              value: settings.tabBarIconOnly,
              onChanged: (v) => _update((s) {
                s.tabBarIconOnly = v;
                if (v) s.tabBarSelectedLabelOnly = false;
              }),
            ),
            _switchRow(
              glyph: Glyphs.chevronDown,
              title: tr('滚动时收起标签栏', 'Collapse tab bar on scroll'),
              subtitle: tr(
                '开启后向下滚动收起标签栏，向上滚动、回到顶部或点底部把手展开；默认关',
                'When on, scrolling down collapses the tab bar; scroll up, return to top, or tap the bottom handle to expand. Off by default.',
              ),
              value: settings.tabBarAutoCollapse,
              onChanged: (v) => _update((s) => s.tabBarAutoCollapse = v),
            ),
            _switchRow(
              glyph: Glyphs.dragHandle,
              title: tr('紧凑标签栏', 'Compact tab bar'),
              subtitle: tr(
                '开启后标签栏整体缩小显示；默认关',
                'When on, the tab bar is shown smaller overall. Off by default.',
              ),
              value: settings.tabBarCompact,
              onChanged: (v) => _update((s) => s.tabBarCompact = v),
            ),
          ],
        ),
        generateSection(
          title: tr('首页自定义', 'Home page customization'),
          items: [
            _switchRow(
              glyph: Glyphs.search,
              title: tr('首页上方搜索框', 'Search box at the top of the homepage'),
              subtitle: tr(
                '关掉后首页不显示搜索框，仍可从搜索页搜索',
                'After turning it off, the search box will not be displayed on the homepage, but you can still search from the search page.',
              ),
              value: settings.showHomeSearchBox,
              onChanged: (v) => _update((s) => s.showHomeSearchBox = v),
            ),
            _switchRow(
              glyph: Glyphs.eyeOff,
              title: tr('首页隐藏已记录应用', 'Hide recorded apps on home'),
              subtitle: tr(
                '开启后首页列表不显示已有安装记录的应用，默认关',
                'When on, apps with install records are hidden from home. Off by default.',
              ),
              value: settings.hideInstalledHome,
              onChanged: (v) => _update((s) => s.hideInstalledHome = v),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: tr('搜索页隐藏已记录应用', 'Hide recorded apps in search'),
              subtitle: tr(
                '开启后搜索结果不显示已有安装记录的应用，默认关，与首页单独开关',
                'When on, apps with install records are hidden from search. Off by default, separate from home.',
              ),
              value: settings.hideInstalledSearch,
              onChanged: (v) => _update((s) => s.hideInstalledSearch = v),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.compass),
              title: Text(tr('启动默认页', 'Start default page')),
              subtitle: Text(
                [
                  tr('发现', 'Discover'),
                  tr('搜索', 'Search'),
                  tr('记录', 'Records'),
                  state.favoriteLabel,
                  tr('设置', 'Settings'),
                ][settings.defaultTab.clamp(0, 4)],
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _pickDefaultTab(context),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.star),
              title: Text(tr('发现默认分类', 'Discover default categories')),
              subtitle: Text(
                [
                  tr('推荐', 'Recommended'),
                  tr('热门趋势', 'Trending'),
                  tr('最新发布', 'Latest releases'),
                  tr('最受欢迎', 'Most popular'),
                  tr('开发者旗下产品', 'Developer\'s apps'),
                ][settings.defaultCategory.clamp(0, 4)],
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _pickDefaultCategory(context),
            ),
          ],
        ),
      ],
    );
  }

  Future<bool?> _confirm(BuildContext context, String title, String body) {
    return showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: title,
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('确定', 'OK')),
          ),
        ],
        child: Text(body),
      ),
    );
  }

  String _anisetteLabel(String value) => switch (value) {
    'remote' => tr('远程服务器（默认尝试）', 'Remote server'),
    'local' => tr('本机生成（需原生组件支持）', 'On-device generation'),
    _ => tr('自动（远程优先，失败再试本机）', 'Auto (remote first)'),
  };

  String _loopbackLabel(String value) => switch (value) {
    'localDevVpn' => 'LocalDevVPN',
    'wireGuard' => 'WireGuard',
    'proxyReflect' => tr('代理客户端反射', 'Proxy-client reflection'),
    _ => tr('自动（按可用方式尝试）', 'Auto'),
  };

  Future<void> _pickAnisetteSource(BuildContext context) async {
    const values = ['auto', 'remote', 'local'];
    final chosen = await showChoiceSheet(
      context,
      title: tr('Anisette 来源', 'Anisette source'),
      labels: [for (final v in values) _anisetteLabel(v)],
      subtitles: [
        tr('推荐；服务器不可达时如实报错并可改其他方式', 'Recommended'),
        tr('依赖远程 Anisette 服务可用性', 'Depends on remote service availability'),
        tr('依赖本机 Anisette 组件，未接通时明确报错', 'Requires on-device component'),
      ],
      current: values.indexOf(settings.anisetteSource).clamp(0, 2),
    );
    if (chosen != null) _update((s) => s.anisetteSource = values[chosen]);
  }

  Future<void> _pickLoopbackBranch(BuildContext context) async {
    const values = ['auto', 'localDevVpn', 'wireGuard', 'proxyReflect'];
    final chosen = await showChoiceSheet(
      context,
      title: tr('本机回环方式', 'Loopback method'),
      labels: [for (final v in values) _loopbackLabel(v)],
      subtitles: [
        tr('按已装应用与系统版本尝试可用分支', 'Try available branches'),
        tr('需自行安装 LocalDevVPN；中国大陆商店可能没有', 'Requires LocalDevVPN'),
        tr('需自行安装 WireGuard 并导入回环配置', 'Requires WireGuard profile'),
        tr('中国区常用：用代理客户端把连接反射回本机', 'Common fallback in mainland China'),
      ],
      current: values.indexOf(settings.loopbackBranch).clamp(0, 3),
    );
    if (chosen != null) _update((s) => s.loopbackBranch = values[chosen]);
  }

  Future<void> _appleIdLogin(BuildContext context) async {
    final status = await PlatformBridge.instance.installMethodStatus();
    if (!context.mounted) return;
    if (status.appleIdLoggedIn) {
      final signOut = await showConfirmDialog(
        context,
        title: tr('Apple ID 已登录', 'Apple ID signed in'),
        body: tr(
          '退出后应用内安装与续签需要重新登录；已装应用不受影响。',
          'Signing out requires signing in again for in-app install and renewal.',
        ),
        confirmLabel: tr('退出登录', 'Sign out'),
        destructive: true,
      );
      if (signOut == true && context.mounted) {
        final ok = await PlatformBridge.instance.signOutAppleId();
        if (context.mounted) {
          showBanner(
            context,
            ok
                ? tr('已退出 Apple ID', 'Signed out')
                : tr('退出失败', 'Sign-out failed'),
            error: !ok,
          );
          setState(() {});
        }
      }
      return;
    }
    final proceed = await showConfirmDialog(
      context,
      title: tr('登录 Apple ID', 'Sign in with Apple ID'),
      body: tr(
        '建议使用小号，不要用主力账号。密码只传给本机原生层完成苹果登录，不保存到设置、备份或日志；登录会话存钥匙串。免费账号签名 7 天到期、最多 3 个侧载应用（包含 GitApps）。',
        'Use a secondary account. Your password is passed only to the native layer for Apple sign-in and is not saved in settings, backups or logs. Free accounts expire in 7 days and allow at most 3 sideloaded apps including GitApps.',
      ),
      confirmLabel: tr('继续', 'Continue'),
    );
    if (proceed != true || !context.mounted) return;
    final email = await showAppInputDialog(
      context,
      title: tr('Apple ID 邮箱', 'Apple ID email'),
      hintText: 'name@example.com',
      keyboardType: TextInputType.emailAddress,
      validator: (v) =>
          (v ?? '').contains('@') ? null : tr('请输入有效邮箱', 'Enter a valid email'),
    );
    if (email == null || email.trim().isEmpty || !context.mounted) return;
    final password = await showAppInputDialog(
      context,
      title: tr('Apple ID 密码', 'Apple ID password'),
      hintText: tr('只在本机原生层使用', 'Used only by the native layer'),
      obscureText: true,
      selectAll: false,
      validator: (v) =>
          (v ?? '').isEmpty ? tr('请输入密码', 'Enter your password') : null,
    );
    if (password == null || password.isEmpty || !context.mounted) return;
    var result = await PlatformBridge.instance.appleIdLoginDetailed(
      email.trim(),
      password,
      anisetteSource: settings.anisetteSource,
      loopbackBranch: settings.loopbackBranch,
    );
    if (!context.mounted) return;
    if (!result.ok &&
        (result.code.contains('two_factor') ||
            result.code.contains('twoFactor') ||
            result.error.contains('双重认证') ||
            result.error.toLowerCase().contains('two-factor'))) {
      final code = await showAppInputDialog(
        context,
        title: tr('双重认证验证码', 'Two-factor code'),
        hintText: tr('输入苹果设备上显示的 6 位验证码', 'Enter the 6-digit code'),
        keyboardType: TextInputType.number,
        selectAll: false,
        validator: (v) => RegExp(r'^\d{6}$').hasMatch((v ?? '').trim())
            ? null
            : tr('请输入 6 位数字', 'Enter 6 digits'),
      );
      if (code == null || !context.mounted) return;
      result = await PlatformBridge.instance.submitAppleIdTwoFactor(
        code.trim(),
      );
    }
    if (!context.mounted) return;
    showBanner(
      context,
      result.ok
          ? tr('Apple ID 登录成功', 'Apple ID signed in')
          : (result.error.isEmpty
                ? tr('Apple ID 登录失败', 'Apple ID sign-in failed')
                : result.error),
      error: !result.ok,
    );
    if (mounted) setState(() {});
  }

  Future<void> _pickDefaultTab(BuildContext context) async {
    final labels = [
      tr('发现', 'Discover'),
      tr('搜索', 'Search'),
      tr('记录', 'Records'),
      state.favoriteLabel,
      tr('设置', 'Settings'),
    ];
    final chosen = await _pickIndex(
      context,
      tr('启动默认页', 'Start default page'),
      labels,
      settings.defaultTab,
    );
    if (chosen != null) _update((s) => s.defaultTab = chosen);
  }

  Future<void> _pickDefaultCategory(BuildContext context) async {
    final labels = [
      tr('推荐', 'Recommended'),
      tr('热门趋势', 'Trending'),
      tr('最新发布', 'Latest releases'),
      tr('最受欢迎', 'Most popular'),
      tr('开发者旗下产品', 'Developer\'s apps'),
    ];
    final chosen = await _pickIndex(
      context,
      tr('发现默认分类', 'Discover default categories'),
      labels,
      settings.defaultCategory,
    );
    if (chosen != null) _update((s) => s.defaultCategory = chosen);
  }

  Future<int?> _pickIndex(
    BuildContext context,
    String title,
    List<String> labels,
    int current,
  ) => showChoiceSheet(
    context,
    title: title,
    labels: labels,
    current: labels.isEmpty ? 0 : current.clamp(0, labels.length - 1),
  );

  Future<void> _resetPersonalization(BuildContext context) async {
    final ok = await _confirm(
      context,
      tr('恢复个性化默认？', 'Restore personalized default?'),
      tr(
        '外观、玻璃、启动页等恢复默认；收藏、识别关联、安装记录不动。',
        'The appearance, glass, startup page, etc. are restored to default; favorites, recognition associations, and installation records remain unchanged.',
      ),
    );
    if (ok == true) {
      _update((s) => s.resetPersonalization());
      hapticsEnabled = settings.haptics;
      if (context.mounted)
        showBanner(
          context,
          tr('个性化已恢复默认', 'Personalization has been restored to default'),
        );
    }
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 22,
    height: 22,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.state, this.fromTab = false});

  final AppState state;

  /// 标签栏入口：无返回按钮、标题只出现一次（外层顶栏已有「关于」）；
  /// 设置入口（push）：有返回按钮。
  final bool fromTab;

  /// 点「版本」行检查更新（lhj 2026-12-24：删去下方重复的
  /// 「发现新版/检查 GitApps 更新」条目，只保留版本行一个入口）：
  /// 立即联网检查，最后通知
  /// 提示「当前已是最新版本」或「有新版可更新」并在通知上显示「更新」
  /// 按钮；点更新按钮自动跳往 GitApps 仓库页并自动下载安装新版。
  Future<void> _checkSelfUpdate(BuildContext context) async {
    showBanner(
      context,
      tr('正在检查 GitApps 更新…', 'Checking for GitApps updates…'),
    );
    try {
      final result = await state.checkSelfUpdateOnly();
      if (!context.mounted) return;
      if (!result.hasUpdate || result.release == null) {
        showBanner(context, result.message);
        return;
      }
      final release = result.release!;
      showBanner(
        context,
        result.message,
        actionLabel: tr('更新', 'Update'),
        onAction: () => _startSelfUpdate(context, release),
      );
    } on ApiException catch (e) {
      if (context.mounted) {
        showBanner(context, e.message, error: true);
      }
    }
  }

  /// 点通知「更新」按钮：先启动自动下载安装，再自动跳往仓库详情页，
  /// 下载进度与安装拉起走原有链路；完成后通知结果。
  Future<void> _startSelfUpdate(
    BuildContext context,
    Release release, {
    String line = 'auto',
  }) async {
    showBanner(
      context,
      state.settings.autoInstall
          ? tr(
              '正在下载新版 ${release.tag}，完成后自动安装…',
              'Downloading the new version ${release.tag}, it will be installed automatically after completion...',
            )
          : tr(
              '正在下载新版 ${release.tag}，自动安装已关，下载后手动安装',
              'Downloading new version ${release.tag}, automatic installation is turned off, manual installation after downloading',
            ),
    );
    // 不再自动跳仓库详情页：详情重载+翻译+全局玻璃与下载
    // 进度重绘叠加会假死（lhj 2026-12-25 仍报告卡死）；
    // 留在关于页，版本行下方实时显示下载/校验/安装进度。
    try {
      final message = await state.downloadSelfUpdate(release, line: line);
      if (context.mounted) showBanner(context, message);
    } on ApiException catch (e) {
      if (context.mounted) {
        // 直连连接类失败且未启用镜像：重试按钮直接改走镜像，
        // 不原地重复同一条已失败的直连线路。
        final mirrorRetry =
            e.connectionFailure &&
            line == 'auto' &&
            !state.settings.mirrorEnabled;
        showBanner(
          context,
          e.message,
          error: true,
          actionLabel: mirrorRetry
              ? tr('镜像重试', 'Retry via mirror')
              : tr('重试', 'Retry'),
          onAction: () => _startSelfUpdate(
            context,
            release,
            line: mirrorRetry ? 'mirror' : line,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showBanner(
          context,
          tr('更新失败：$e', 'Update failed: $e'),
          error: true,
          actionLabel: tr('重试', 'Retry'),
          onAction: () => _startSelfUpdate(context, release),
        );
      }
    }
  }

  /// 支持开发者半屏：先说明自愿/无权益，再外跳爱发电。
  /// 付款页走系统浏览器选择器，不用内置 WebView（防钓鱼观感
  /// 与 Cookie 混杂）；链接硬编码并经域名白名单校验。
  Future<void> _showSupportSheet(BuildContext context) async {
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => PrismScaffold(
        bar: prismBar(
          sheetContext,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(sheetContext).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(tr('支持开发者', 'Support the developer')),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              title: tr('自愿赞助', 'Voluntary support'),
              footer: tr(
                'GitApps 免费使用，全部功能不因是否赞助而不同。'
                    '如果你愿意，可以自愿赞助开发者，用于服务器、'
                    '测试设备和持续维护。赞助不会解锁功能，'
                    '也不是购买服务；请量力而行，未成年人请勿赞助。'
                    '如误付请通过付款平台联系处理。',
                'GitApps is free to use and all features are the same '
                    'whether you support or not. If you wish, you can '
                    'voluntarily support the developer for servers, '
                    'test devices and ongoing maintenance. Support '
                    'unlocks nothing and is not a purchase of services; '
                    'please give within your means, and minors should '
                    'not support. For accidental payments, please '
                    'contact the payment platform.',
              ),
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.external),
                  title: Text(tr('爱发电', 'Afdian')),
                  subtitle: Text(
                    tr(
                      '自愿赞助 · $afdianSupportUrl',
                      'Voluntary support · $afdianSupportUrl',
                    ),
                  ),
                  trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                  onPressed: () async {
                    final ok = await PlatformBridge.instance.openUrlChooser(
                      afdianSupportUrl,
                    );
                    if (!ok && sheetContext.mounted) {
                      showBanner(
                        sheetContext,
                        tr(
                          '打开爱发电失败，请检查浏览器后重试',
                          'Failed to open Afdian, please check your browser and try again',
                        ),
                        error: true,
                      );
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showLicense(
    BuildContext context,
    String title,
    String asset,
  ) async {
    String text;
    try {
      text = await rootBundle.loadString(asset);
    } catch (_) {
      text = tr(
        '许可文本加载失败，请到项目仓库查看。',
        'The license text failed to load, please check the project repository.',
      );
    }
    if (!context.mounted) return;
    await showSheet<void>(
      context: context,
      builder: (context) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(title),
            centerTitle: true,
          ),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding,
            20,
            24 + context.bottomInset,
          ),
          children: [
            SelectableText(
              text,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: context.colorScheme.onSurface),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 标签栏入口：外层顶栏已有「关于」，这里不再套一层顶栏，
    // 无返回按钮、标题不重复；设置入口 push 进来则带返回顶栏。
    if (fromTab) return _sections(context);
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          title: Text(tr('关于', 'About')),
        ),
      ),
      body: _sections(context),
    );
  }

  Widget _sections(BuildContext context) {
    // 监听登录态：关于文案与当前登录状态一致，登录/退出即时更新。
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => _sectionsContent(context),
    );
  }

  Widget _sectionsContent(BuildContext context) {
    return SectionsView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: GlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(20),
            color: context.colorScheme.surfaceContainerHighest,
            child: Column(
              children: [
                BrandMark(
                  size: 92,
                  foreground: context.colorScheme.onSurface,
                  detail: context.colorScheme.surfaceContainerHighest,
                ),
                const SizedBox(height: 12),
                Text(
                  'GitApps',
                  style: AppTextStyle.title1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurface),
                ),
                Text(
                  tr(
                    '发现、更新 GitHub 开源应用',
                    'Discover and update GitHub open source applications',
                  ),
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
                if (state.hasSelfUpdate && !state.settings.hideUpdateHints) ...[
                  const SizedBox(height: 10),
                  GlassSurface(
                    radius: 999,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    color: context.colorScheme.error,
                    tint: context.colorScheme.error,
                    child: Text(
                      tr(
                        '有新版 ${state.selfUpdateTag}',
                        'There is a new version ${state.selfUpdateTag}',
                      ),
                      style: const TextStyle(
                        color: Color(0xFFFFFFFF),
                        fontSize: 12,
                        height: 1.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // 支持开发者+赞助排行榜在软件图标品牌卡下方（lhj 2026-12-24 更正）：
        // 不在最顶上；爱发电链接填好且非商店版才显示，
        // 点按仍走半屏说明 + 系统浏览器外跳，不内嵌支付。
        if (supportEntryVisible)
          generateSection(
            items: [
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: Text(tr('支持开发者', 'Support the developer')),
                subtitle: Text(
                  tr(
                    '自愿赞助 · 爱发电，不解锁任何功能',
                    'Voluntary support via Afdian, unlocks nothing',
                  ),
                ),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => _showSupportSheet(context),
              ),
              // 赞助排行榜（lhj 2026-12-24）：爱发电 query-sponsor
              // 需创作者 user_id+API Token 签名，Token 不能内置进
              // IPA（人人可提取冒用），公开主页也无赞助者名单接口，
              // 故不造假名单；入口外跳爱发电主页查看，待有服务端
              // 中转后再接真榜单。
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: Text(tr('赞助排行榜', 'Sponsor ranking')),
                subtitle: Text(
                  tr(
                    '在爱发电主页查看赞助者（榜单数据需创作者授权，暂不内置）',
                    'View supporters on the Afdian page (ranking data needs creator authorization)',
                  ),
                ),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () async {
                  final ok = await PlatformBridge.instance.openUrlChooser(
                    afdianSupportUrl,
                  );
                  if (!ok && context.mounted) {
                    showBanner(
                      context,
                      tr(
                        '打开爱发电失败，请检查浏览器后重试',
                        'Failed to open Afdian, please check your browser and try again',
                      ),
                      error: true,
                    );
                  }
                },
              ),
            ],
          ),
        generateSection(
          title: 'GitApps',
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('版本', 'Version')),
              subtitle: Text(
                state.hasSelfUpdate && !state.settings.hideUpdateHints
                    ? tr(
                        'v${AppState.selfVersion} iOS 开发者预览版5（测试版，非正式版）· 有新版 ${state.selfUpdateTag}，点按检查并更新',
                        '${AppState.selfIsPreview ? 'Pre-release' : 'Stable release'} ${AppState.selfVersion} (versionCode ${AppState.selfVersionCode}) · There is a new version ${state.selfUpdateTag}, tap to check and update',
                      )
                    : tr(
                        'v${AppState.selfVersion} iOS 开发者预览版5（测试版，非正式版）· 点按检查更新',
                        '${AppState.selfIsPreview ? 'Pre-release' : 'Stable release'} ${AppState.selfVersion} (versionCode ${AppState.selfVersionCode}) · Tap to check for updates',
                      ),
              ),
              trailing: _dotChevron(
                context,
                state.hasSelfUpdate && !state.settings.hideUpdateHints,
              ),
              onPressed: () => _checkSelfUpdate(context),
            ),
            ValueListenableBuilder(
              valueListenable: state.download,
              builder: (context, download, _) {
                if (!download.running) return const SizedBox.shrink();
                final pct = download.total > 0
                    ? ' ${(download.downloaded * 100 ~/ download.total).clamp(0, 100)}%'
                    : '';
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${download.status}$pct'),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: download.total > 0
                            ? (download.downloaded / download.total).clamp(
                                0.0,
                                1.0,
                              )
                            : null,
                      ),
                    ],
                  ),
                );
              },
            ),
            DecorationListItem(
              leading: GlyphIcon(AppGlyphs.info),
              title: Text(tr('开发者', 'Developer')),
              subtitle: Text(tr('lhjyxy / 雪鉴憬潜', 'Lhjyxy / Xue Jian Qian')),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: Text(tr('GitApps 仓库', 'GitApps repository')),
              subtitle: const Text(
                'lhjyxy/GitApps · github.com/lhjyxy/GitApps',
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => openRepoLink(
                context,
                state,
                'https://github.com/lhjyxy/GitApps',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('GitHub'),
              subtitle: const Text('lhjyxy · github.com/lhjyxy'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/lhjyxy'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('哔哩哔哩', 'Bilibili')),
              subtitle: Text(tr('雪鉴憬潜', 'Xuejian Jingqian')),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => openWeb(
                context,
                state,
                'https://m.bilibili.com/space/3546932943260107',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('酷安', 'Cool')),
              subtitle: Text(tr('雪鉴憬潜', 'Xuejian Jingqian')),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://www.coolapk.com/u/42280439'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('开发者反馈群', 'Developer feedback group')),
              subtitle: Text(
                tr(
                  'QQ 群 1047855665 · bug 反馈交流',
                  'QQ group 1047855665 · bug feedback exchange',
                ),
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                // 直接跳 QQ 加群，不进浏览器；未装 QQ 才回退群链接。
                final ok = await PlatformBridge.instance.openQqGroup(
                  '1047855665',
                );
                if (!ok && context.mounted) {
                  openWeb(
                    context,
                    state,
                    'https://qun.qq.com/universal-share/share?ac=1&authKey=%2BhU1hR9b859Q0T5AguoJOqis%2BTXc9bZyn%2FLc%2FEvq0i33dqRWwSnv93e9FCVLWuVm&busi_data=eyJncm91cENvZGUiOiIxMDQ3ODU1NjY1IiwidG9rZW4iOiJta1I2Y3AvY2Fxb3lXKytSMVN3T0tzUXA1MnMxT0pYaVJ1YTR5Q2ZFTkhsUmNtejNLb0JTSUtIVW9INFlBVWh2IiwidWluIjoiMjkwOTMwNDk2NyJ9&data=AMmw9sWUf9dK-6ZgLEkovjY-68nQTPOL3M4H3cxNbDQkqCoUQGO40tR9fJNh3yGqS0b69NX4pzgBUxqaKw8kxw&svctype=4&tempid=h5_group_info',
                  );
                }
              },
            ),
          ],
        ),
        generateSection(
          title: tr('开源出处', 'Open source provenance'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: Text(tr('prism_ui（界面库）', 'Prism_ui (interface library)')),
              subtitle: const Text('chen08209/prism_ui v0.2.0 · GPL-3.0'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _showLicense(
                context,
                tr('GPL-3.0 许可', 'GPL-3.0 License'),
                'assets/licenses/GPL-3.0.txt',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: Text(
                tr('komi-store（功能与后端）', 'Komi-store (functions and backend)'),
              ),
              subtitle: const Text('komi-store/komi-store · Apache-2.0'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _showLicense(
                context,
                tr('Apache-2.0 许可', 'Apache-2.0 License'),
                'assets/licenses/Apache-2.0.txt',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: Text(
                tr('Forui（排版规则参考）', 'Forui (typesetting rules reference)'),
              ),
              subtitle: const Text('duobaseio/forui · MIT'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/duobaseio/forui'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('Flutter'),
              subtitle: const Text('flutter/flutter · BSD-3-Clause'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/flutter/flutter'),
            ),
          ],
        ),
      ],
    );
  }
}
