import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/navigator/nav_scene.dart';
import 'package:moonfin/playback/subtitle_cues.dart';

void main() {
  test('plot lines up with dialogue in order', () {
    final cues = <SubtitleCue>[];
    // 2 hours; filler talk everywhere, key words at known minutes.
    for (var t = 0.0; t < 7200; t += 6) {
      cues.add(SubtitleCue(t, t + 3, 'Okay, come on, let us go now.'));
    }
    void at(int min, String text) => cues.add(SubtitleCue(min * 60.0 + 10, min * 60.0 + 13, text));
    at(5, 'Teddy, the ferry is landing on the island.');
    at(12, 'Rachel Solando escaped from her room.');
    at(48, 'Hurricane is coming, get inside! The storm is here.');
    at(49, 'This storm will flood the mausoleum.');
    at(80, 'Ward C is where they keep the dangerous ones.');
    at(110, 'The lighthouse. Laeddis is in the lighthouse.');
    cues.sort((a, b) => a.start.compareTo(b.start));
    final plot = [
      'Teddy Daniels arrives on the island by ferry.',
      'They investigate the escape of Rachel Solando.',
      'A hurricane hits and the storm traps them in a mausoleum.',
      'Teddy sneaks into Ward C.',
      'He reaches the lighthouse looking for Laeddis.',
    ];
    final t = NavSceneFinder.alignPlot(plot, cues, 7200);
    print(t.map((s) => (s / 60).toStringAsFixed(0)).toList());
    expect((t[2] / 60 - 48).abs() < 3, isTrue);
    expect((t[3] / 60 - 80).abs() < 3, isTrue);
  });
}
