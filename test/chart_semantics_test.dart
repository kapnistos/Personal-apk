import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_blocks.dart';
import 'package:hub/core/format.dart';

void main() {
  test('a chart from the chat is read out as its kind, title and points', () {
    const c = AgentChart(
      'bar',
      ['Oct', 'Nov', 'Dec'],
      [
        AgentSeries('Spending', [120, 90, null]),
      ],
    );
    expect(
      chartDescription(c, 'EUR', title: 'Last three months'),
      startsWith('Bar chart, Last three months. Spending: Oct'),
    );
    expect(chartDescription(c, 'EUR'), isNot(contains('Dec')), reason: 'a missing point is left out');
    const line = AgentChart(
      'line',
      ['Mon', 'Tue'],
      [
        AgentSeries('', [3, 5]),
      ],
    );
    expect(chartDescription(line, ''), startsWith('Line chart. Mon 3'));
  });

  test('hidden amounts stay hidden when read out', () {
    hideMoneyAmounts = true;
    addTearDown(() => hideMoneyAmounts = false);
    const c = AgentChart(
      'bar',
      ['Oct'],
      [
        AgentSeries('Spending', [120]),
      ],
    );
    expect(chartDescription(c, 'EUR'), isNot(contains('120')));
  });
}
