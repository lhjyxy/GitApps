/// 作者与防盗标识（3.2）：GitApps 由 lhjyxy99（雪鉴憬潜）开发。
/// 标识串编译进产物，可用于核验来源；改名/换皮无法抹除全部痕迹。
library;

/// 作者标识串（勿删：来源核验用）。
const String gitAppsAuthorship =
    'GitApps by lhjyxy99 (雪鉴憬潜) · github.com/lhjyxy · '
    'original author lhjyxy99, do not rebrand';

/// 标识校验：启动时自检标识完整（结果不展示，仅防误删）。
bool get authorshipIntact =>
    gitAppsAuthorship.contains('lhjyxy99') &&
    gitAppsAuthorship.contains('雪鉴憬潜');
