# 安装向导语言文件（vendored，24 种）

CI 的 Inno Setup 发行包不带 `ChineseSimplified.isl`，`gitapps.iss` 走
`compiler:Languages\...` 时 ISCC 报 `Couldn't open compiler:Languages\ChineseSimplified.isl`
（CI #16）。故 24 种向导语言全部 vendored 于本目录，`gitapps.iss` 一律用相对路径
`lang\*.isl`，不再依赖编译器自带语言包。条款 `LicenseFile` 相对路径不变。

## 来源与许可

- 官方 17 种：jrsoftware/issrc（Inno Setup 官方仓库）`Files/Default.isl` 与
  `Files/Languages/*.isl`，文件头均为 `Inno Setup version 6.5.0+` 基线；
  许可见 `LICENSE-InnoSetup.txt`（issrc `license.txt` 原文，保留版权声明）。
  其中 `ChineseSimplified.isl` 原已在本仓库 `installer/` 下（kira-96 译文，
  MIT，见 `../ChineseSimplified-LICENSE.txt`），本次复制入本目录统一引用；
  `installer/ChineseSimplified.isl` 原件保留未删。
- 非官方 7 种（此前已 vendored，本次未动）：jrsoftware/issrc Unofficial 译文。

## 逐语言清单

| # | iss Name | 文件 | LanguageID | 基线 | 来源 |
|---|---|---|---|---|---|
| 1 | chinesesimplified | ChineseSimplified.isl | $0804 | 6.5.0+ | 官方（kira-96，MIT） |
| 2 | chinesetraditional | ChineseTraditional.isl | $0404 | 6.5.0+ | 官方 |
| 3 | english | Default.isl | $0409 | 6.5.0+ | 官方 |
| 4 | japanese | Japanese.isl | $0411 | 6.5.0+ | 官方 |
| 5 | korean | Korean.isl | $0412 | 6.5.0+ | 官方 |
| 6 | german | German.isl | $0407 | 6.5.0+ | 官方 |
| 7 | french | French.isl | $040C | 6.5.0+ | 官方 |
| 8 | spanish | Spanish.isl | $0c0a | 6.5.0+ | 官方 |
| 9 | portuguese | BrazilianPortuguese.isl | $0416 | 6.5.0+ | 官方 |
| 10 | russian | Russian.isl | $0419 | 6.5.0+ | 官方 |
| 11 | arabic | Arabic.isl | $0401 | 6.5.0+ | 官方 |
| 12 | hindi | Hindi.isl | $0439 | 5.5.3+ | 非官方（旧版译文） |
| 13 | indonesian | Indonesian.isl | $0421 | 6.5.0+ | 非官方 |
| 14 | vietnamese | Vietnamese.isl | $042A | 6.5.0+ | 非官方 |
| 15 | thai | Thai.isl | $041E | 6.5.0+ | 官方 |
| 16 | italian | Italian.isl | $0410 | 6.5.0+ | 官方 |
| 17 | dutch | Dutch.isl | $0413 | 6.5.0+ | 官方 |
| 18 | polish | Polish.isl | $0415 | 6.5.0+ | 官方 |
| 19 | turkish | Turkish.isl | $041f | 6.5.0+ | 官方 |
| 20 | ukrainian | Ukrainian.isl | $0422 | 6.5.0+ | 官方 |
| 21 | farsi | Farsi.isl | $0429 | 6.5.0+ | 非官方 |
| 22 | urdu | Urdu.isl | $0420 | 6.1.0+ | 非官方（旧版译文） |
| 23 | bengali | Bengali.isl | $0445 | 5.5.3+ | 非官方（旧版译文） |
| 24 | malaysian | Malaysian.isl | $043E | 5.1.0+ | 非官方（旧版译文） |

官方 17 + 非官方 7 = 24，与软件内 24 种界面语言一致。
旧版非官方译文（印地/乌尔都/孟加拉/马来）基线较旧，是否缺新版消息
以 CI ISCC 实际编译结果为准；更新对应 isl 时同步改本表基线。
