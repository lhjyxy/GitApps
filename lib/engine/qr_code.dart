// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 最小 QR 编码器（自绘零依赖）：字节模式、纠错等级 M、
/// 版本 1~6 自动选最小可用版（字节容量 14~106，够装
/// 带 user_code 预填的授权 URL）。无二维码库依赖、不增大
/// 包体；编码失败（超长）返回 null，调用方回退授权码/
/// 按钮路径。纯逻辑可单测（结构/格式位/数据回读校验）。
library;

import 'dart:convert';
import 'dart:typed_data';

/// QR 矩阵：size×size，true=深色模块（不含静区，绘制时加）。
class QrMatrix {
  const QrMatrix(this.version, this.size, this.modules);
  final int version;
  final int size;
  final List<List<bool>> modules;
  bool isDark(int x, int y) => modules[y][x];
}

// 版本表（EC M）：总码字、每块纠错码字、数据块分组
// (块数, 每块数据码字)、对齐图案中心、余数位。
const _totalCodewords = [26, 44, 70, 100, 134, 172];
const _ecPerBlockM = [10, 16, 26, 18, 24, 16];
const _blocksM = <List<(int, int)>>[
  [(1, 16)],
  [(1, 28)],
  [(1, 44)],
  [(2, 32)],
  [(2, 43)],
  [(4, 27)],
];
const _alignmentCenters = <List<int>>[
  [],
  [6, 18],
  [6, 22],
  [6, 26],
  [6, 30],
  [6, 34],
];
const _remainderBits = [0, 7, 7, 7, 7, 7];

int _dataCapacity(int version) =>
    _blocksM[version - 1].fold(0, (sum, g) => sum + g.$1 * g.$2);

/// 字节模式最大载荷（版本 6-M 为 106 字节）。
int get qrMaxByteLength => _dataCapacity(6) - 2;

/// 编码文本为 QR 矩阵；超长/空返回 null（调用方回退）。
QrMatrix? encodeQrCode(String text) {
  final data = utf8.encode(text);
  if (data.isEmpty || data.length > qrMaxByteLength) return null;
  var version = 1;
  while (version < 6 && data.length > _dataCapacity(version) - 2) {
    version++;
  }
  final dataCodewords = _makeDataCodewords(data, version);
  final allCodewords = _addEccAndInterleave(dataCodewords, version);
  return _drawMatrix(allCodewords, version);
}

List<int> _makeDataCodewords(Uint8List data, int version) {
  final capacityBits = _dataCapacity(version) * 8;
  final bits = <int>[];
  void append(int value, int length) {
    for (var i = length - 1; i >= 0; i--) {
      bits.add((value >>> i) & 1);
    }
  }

  append(0x4, 4); // 字节模式 0100
  append(data.length, 8); // 版本 1~9 字节模式长度 8 位
  for (final b in data) {
    append(b, 8);
  }
  // 终止符 + 补齐到字节 + 交替填充字节 EC 11。
  final terminator = capacityBits - bits.length;
  append(0, terminator < 4 ? terminator : 4);
  while (bits.length % 8 != 0) {
    bits.add(0);
  }
  for (var pad = 0xEC; bits.length < capacityBits; pad ^= 0xEC ^ 0x11) {
    append(pad, 8);
  }
  return [
    for (var i = 0; i < bits.length; i += 8)
      bits.sublist(i, i + 8).fold(0, (acc, bit) => (acc << 1) | bit),
  ];
}

// GF(256) 运算（本原多项式 x^8+x^4+x^3+x^2+1，0x11D）。
final _gfExp = () {
  final table = List<int>.filled(512, 0);
  var x = 1;
  for (var i = 0; i < 255; i++) {
    table[i] = x;
    x <<= 1;
    if (x & 0x100 != 0) x ^= 0x11D;
  }
  for (var i = 255; i < 512; i++) {
    table[i] = table[i - 255];
  }
  return table;
}();
final _gfLog = () {
  final table = List<int>.filled(256, 0);
  for (var i = 0; i < 255; i++) {
    table[_gfExp[i]] = i;
  }
  return table;
}();

int _gfMul(int a, int b) =>
    (a == 0 || b == 0) ? 0 : _gfExp[_gfLog[a] + _gfLog[b]];

List<int> _reedSolomonDivisor(int degree) {
  var result = List<int>.filled(degree - 1, 0) + [1];
  var root = 1;
  for (var i = 0; i < degree; i++) {
    for (var j = 0; j < result.length; j++) {
      result[j] = _gfMul(result[j], root);
      if (j + 1 < result.length) result[j] ^= result[j + 1];
    }
    root = _gfMul(root, 0x02);
  }
  return result;
}

List<int> _reedSolomonRemainder(List<int> data, List<int> divisor) {
  final result = List<int>.filled(divisor.length, 0, growable: true);
  for (final b in data) {
    final factor = b ^ result.removeAt(0);
    result.add(0);
    for (var i = 0; i < divisor.length; i++) {
      result[i] ^= _gfMul(divisor[i], factor);
    }
  }
  return result;
}

List<int> _addEccAndInterleave(List<int> data, int version) {
  final ecLen = _ecPerBlockM[version - 1];
  final divisor = _reedSolomonDivisor(ecLen);
  final blocks = <List<int>>[];
  var offset = 0;
  for (final (count, size) in _blocksM[version - 1]) {
    for (var i = 0; i < count; i++) {
      final blockData = data.sublist(offset, offset + size);
      offset += size;
      blocks.add(blockData + _reedSolomonRemainder(blockData, divisor));
    }
  }
  // 数据码字交错、纠错码字交错（短块尾部跳过）。
  final result = <int>[];
  final maxData = blocks.fold(
    0,
    (m, b) => b.length - ecLen > m ? b.length - ecLen : m,
  );
  for (var i = 0; i < maxData; i++) {
    for (final block in blocks) {
      if (i < block.length - ecLen) result.add(block[i]);
    }
  }
  for (var i = 0; i < ecLen; i++) {
    for (final block in blocks) {
      result.add(block[block.length - ecLen + i]);
    }
  }
  assert(result.length == _totalCodewords[version - 1]);
  return result;
}

QrMatrix _drawMatrix(List<int> codewords, int version) {
  final size = version * 4 + 17;
  // null=未定（数据区），true/false=功能图案。
  final modules = List.generate(size, (_) => List<bool?>.filled(size, null));
  void set(int x, int y, bool dark) {
    if (0 <= x && x < size && 0 <= y && y < size) modules[y][x] = dark;
  }

  // 时序图案。
  for (var i = 0; i < size; i++) {
    set(i, 6, i % 2 == 0);
    set(6, i, i % 2 == 0);
  }
  // 定位图案（含分隔符）。
  void finder(int cx, int cy) {
    for (var dy = -4; dy <= 4; dy++) {
      for (var dx = -4; dx <= 4; dx++) {
        final dist = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
        set(cx + dx, cy + dy, dist != 2 && dist != 4);
      }
    }
  }

  finder(3, 3);
  finder(size - 4, 3);
  finder(3, size - 4);
  // 对齐图案（跳过与定位图案重叠的角）。
  final centers = _alignmentCenters[version - 1];
  for (final cy in centers) {
    for (final cx in centers) {
      final overlapsFinder =
          (cx == centers.first && cy == centers.first) ||
          (cx == centers.first && cy == centers.last) ||
          (cx == centers.last && cy == centers.first);
      if (overlapsFinder) continue;
      for (var dy = -2; dy <= 2; dy++) {
        for (var dx = -2; dx <= 2; dx++) {
          final dist = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          set(cx + dx, cy + dy, dist != 1);
        }
      }
    }
  }
  // 格式信息占位（先保留位置，选掩码后填）+ 暗模块。
  for (var i = 0; i < 9; i++) {
    if (modules[8][i] == null) modules[8][i] = false;
    if (modules[i][8] == null) modules[i][8] = false;
  }
  for (var i = 0; i < 8; i++) {
    modules[8][size - 1 - i] = false;
    modules[size - 1 - i][8] = false;
  }
  modules[size - 8][8] = true; // 暗模块 (8, size-8)

  // 数据位流（码字 + 余数位）。
  final bits = <int>[
    for (final b in codewords)
      for (var i = 7; i >= 0; i--) (b >>> i) & 1,
    ...List<int>.filled(_remainderBits[version - 1], 0),
  ];

  // 选掩码：逐个试 8 种掩码，按惩罚分最低选（标准四规则）。
  QrMatrix? best;
  var bestPenalty = 1 << 62;
  for (var mask = 0; mask < 8; mask++) {
    final trial = [for (final row in modules) List<bool?>.of(row)];
    var bitIndex = 0;
    // 之字形填充：自右下、两列一组、跳过第 6 列。
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var vert = 0; vert < size; vert++) {
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          final upward = ((right + 1) & 2) == 0;
          final y = upward ? size - 1 - vert : vert;
          if (trial[y][x] == null) {
            var dark = bitIndex < bits.length && bits[bitIndex] == 1;
            bitIndex++;
            if (_maskBit(mask, x, y)) dark = !dark;
            trial[y][x] = dark;
          }
        }
      }
    }
    _drawFormatBits(trial, size, mask);
    final matrix = QrMatrix(version, size, [
      for (final row in trial) [for (final cell in row) cell ?? false],
    ]);
    final penalty = _penaltyScore(matrix);
    if (penalty < bestPenalty) {
      bestPenalty = penalty;
      best = matrix;
    }
  }
  return best!;
}

bool _maskBit(int mask, int x, int y) => switch (mask) {
  0 => (x + y) % 2 == 0,
  1 => y % 2 == 0,
  2 => x % 3 == 0,
  3 => (x + y) % 3 == 0,
  4 => (x ~/ 3 + y ~/ 2) % 2 == 0,
  5 => (x * y) % 2 + (x * y) % 3 == 0,
  6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
  _ => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
};

/// 格式信息：EC M 指示位 00 + 掩码 3 位，BCH(15,5) + 掩码 0x5412。
void _drawFormatBits(List<List<bool?>> modules, int size, int mask) {
  final data = mask; // EC M = 0b00 << 3 | mask
  var rem = data;
  for (var i = 0; i < 10; i++) {
    rem = (rem << 1) ^ (((rem >>> 9) & 1) * 0x537);
  }
  final bits = ((data << 10) | rem) ^ 0x5412;
  bool bit(int i) => ((bits >>> i) & 1) != 0;
  // 第一份：左上沿列 8 向下（位 0~8）、再沿行 8 向左（位 9~14）。
  for (var i = 0; i <= 5; i++) {
    modules[i][8] = bit(i);
  }
  modules[7][8] = bit(6);
  modules[8][8] = bit(7);
  modules[8][7] = bit(8);
  for (var i = 9; i < 15; i++) {
    modules[8][14 - i] = bit(i);
  }
  // 第二份：右上横 + 左下竖，暗模块恒深。
  for (var i = 0; i < 8; i++) {
    modules[8][size - 1 - i] = bit(i);
  }
  for (var i = 8; i < 15; i++) {
    modules[size - 15 + i][8] = bit(i);
  }
  modules[size - 8][8] = true;
}

int _penaltyScore(QrMatrix m) {
  final size = m.size;
  var penalty = 0;
  // 规则1：同色连续 >=5。
  int runPenalty(List<bool> line) {
    var score = 0;
    var runColor = line.first;
    var runLength = 1;
    for (var i = 1; i < line.length; i++) {
      if (line[i] == runColor) {
        runLength++;
      } else {
        if (runLength >= 5) score += 3 + (runLength - 5);
        runColor = line[i];
        runLength = 1;
      }
    }
    if (runLength >= 5) score += 3 + (runLength - 5);
    return score;
  }

  for (var y = 0; y < size; y++) {
    penalty += runPenalty(m.modules[y]);
    penalty += runPenalty([for (var x = 0; x < size; x++) m.modules[x][y]]);
  }
  // 规则2：2x2 同色块。
  for (var y = 0; y < size - 1; y++) {
    for (var x = 0; x < size - 1; x++) {
      final c = m.modules[y][x];
      if (c == m.modules[y][x + 1] &&
          c == m.modules[y + 1][x] &&
          c == m.modules[y + 1][x + 1]) {
        penalty += 3;
      }
    }
  }
  // 规则3：定位图案式 1:1:3:1:1 + 四格浅色。
  const patternA = [
    true,
    false,
    true,
    true,
    true,
    false,
    true,
    false,
    false,
    false,
    false,
  ];
  const patternB = [
    false,
    false,
    false,
    false,
    true,
    false,
    true,
    true,
    true,
    false,
    true,
  ];
  bool matchesAt(List<bool> line, int start, List<bool> pattern) {
    for (var i = 0; i < pattern.length; i++) {
      if (line[start + i] != pattern[i]) return false;
    }
    return true;
  }

  for (var y = 0; y < size; y++) {
    final row = m.modules[y];
    final col = [for (var x = 0; x < size; x++) m.modules[x][y]];
    for (var i = 0; i + 11 <= size; i++) {
      if (matchesAt(row, i, patternA) || matchesAt(row, i, patternB)) {
        penalty += 40;
      }
      if (matchesAt(col, i, patternA) || matchesAt(col, i, patternB)) {
        penalty += 40;
      }
    }
  }
  // 规则4：深色比例偏离 50%。
  var dark = 0;
  for (final row in m.modules) {
    dark += row.where((c) => c).length;
  }
  final percent = dark * 100 ~/ (size * size);
  final deviation = (percent - 50).abs();
  penalty += (deviation ~/ 5) * 10;
  return penalty;
}
