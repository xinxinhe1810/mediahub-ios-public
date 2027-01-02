import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/services/ui_layout.dart';

void main() {
  test('v5.18 服务端列表布局模式解析与按源/tab 查询', () {
    final l = UiLayout.fromJson({
      'lists': {
        'caoliu': {'20': 'text'},
        'demo': {'*': 'single', 'x': 'grid16x9'},
        'pic': {'a': 'grid_3_4'},
      },
      'version': 3,
    });
    expect(l.layoutFor('caoliu', '20'), 'text');
    expect(l.layoutFor('caoliu', '25'), '', reason: '未配置分类保持原布局');
    expect(l.layoutFor('demo', 'anything'), 'single', reason: '* 通配');
    expect(l.layoutFor('demo', 'x'), 'grid16x9');
    expect(l.layoutFor('pic', 'a'), 'grid3x4');
    expect(l.layoutFor('tx', 'rec'), '');
  });

  test('v5.18 布局别名归一化；非法值忽略', () {
    expect(UiLayout.normalizeListMode('text1'), 'text');
    expect(UiLayout.normalizeListMode('single_image'), 'single');
    expect(UiLayout.normalizeListMode('2col_16x9'), 'grid16x9');
    expect(UiLayout.normalizeListMode('3:4'), 'grid3x4');
    expect(UiLayout.normalizeListMode('weird'), '');
    final l = UiLayout.fromJson({
      'lists': {
        'bad': {'a': 'weird', 'b': 'grid3x4'},
      }
    });
    expect(l.layoutFor('bad', 'a'), '');
    expect(l.layoutFor('bad', 'b'), 'grid3x4');
  });

  test('v5.18 默认内置仅 caoliu 文学区为 text，其余保持原布局', () {
    expect(UiLayout.defaults.layoutFor('caoliu', '20'), 'text');
    expect(UiLayout.defaults.layoutFor('caoliu', '25'), '');
    expect(UiLayout.defaults.layoutFor('ht', 'duanju'), '');
    expect(UiLayout.defaults.layoutFor('98t', '151'), '');
  });
}
