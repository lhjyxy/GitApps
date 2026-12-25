#!/bin/bash
# 每版轻检查（零构建成本，串行，便宜的先失败）。在 app 根目录跑。
# 工具没装就明确报「未装未验」，绝不假装通过。装法见 README-接入说明.md。
set -u
cd "$(dirname "$0")/../.." || exit 1
FAIL=0; SKIP=0
run() {
  local name="$1"; shift
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "SKIP(未装未验): $name —— $1 不在 PATH"; SKIP=1; return
  fi
  echo "== $name =="
  if "$@"; then echo "PASS: $name"; else echo "FAIL: $name"; FAIL=1; fi
}
run "Gitleaks 密钥扫工作区" gitleaks dir -c .gitleaks.toml --redact --exit-code 1 .
run "Semgrep lhj 定版规则" semgrep scan --config tools/verify/semgrep --error --metrics=off --jobs 1 --exclude build --exclude .gradle .
run "OSV 依赖漏洞" osv-scanner scan source --lockfile pubspec.lock --format table
run "lychee 文档死链" lychee --no-progress README.md
echo "== 汇总 FAIL=$FAIL SKIP=$SKIP（SKIP=有检查未装未验，交付说明必须如实写）=="
[ "$FAIL" = 0 ] && [ "$SKIP" = 0 ]
