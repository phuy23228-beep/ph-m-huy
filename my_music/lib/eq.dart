import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'player.dart';

// Mỗi preset là 5 mức (tỉ lệ -1..1 của biên độ tối đa), được nội suy theo số band của thiết bị.
const _presets = <String, List<double>>{
  'Phẳng': [0, 0, 0, 0, 0],
  'Bass mạnh': [.6, .4, 0, 0, 0],
  'Pop': [-.1, .3, .5, .3, -.1],
  'Rock': [.5, .3, -.2, .3, .5],
  'Giọng hát': [-.3, -.1, .5, .4, 0],
  'Treble sáng': [-.2, 0, 0, .4, .6],
};

class EqPage extends StatefulWidget {
  const EqPage({super.key});
  @override
  State<EqPage> createState() => _EqPageState();
}

class _EqPageState extends State<EqPage> {
  late final Future<AndroidEqualizerParameters?> f = context.read<Player>().eqParams();

  void _preset(Player pl, AndroidEqualizerParameters p, List<double> fr) {
    final n = p.bands.length;
    for (var i = 0; i < n; i++) {
      final v = n == 1 ? fr[2] : fr[(i * 4 / (n - 1)).round()];
      final raw = v >= 0 ? v * p.maxDecibels : -v * p.minDecibels;
      pl.setEqGain(i, raw.clamp(p.minDecibels, p.maxDecibels).toDouble());
    }
    pl.setEqOn(true);
    pl.saveEq();
  }

  String _hz(double h) => h >= 1000 ? '${(h / 1000).toStringAsFixed(h % 1000 == 0 ? 0 : 1)}k' : '${h.round()}';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Equalizer')),
        body: Consumer<Player>(builder: (c, pl, _) {
          if (pl.eq == null) {
            return const Center(
              child: Padding(padding: EdgeInsets.all(24), child: Text('Equalizer hiện chỉ hỗ trợ trên Android.', textAlign: TextAlign.center)),
            );
          }
          return FutureBuilder<AndroidEqualizerParameters?>(
            future: f,
            builder: (c, snap) {
              if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
              final p = snap.data;
              if (p == null || p.bands.isEmpty) {
                return const Center(
                  child: Padding(padding: EdgeInsets.all(24), child: Text('Hãy phát một bài hát trước, rồi mở lại Equalizer.', textAlign: TextAlign.center)),
                );
              }
              return ListView(padding: const EdgeInsets.all(16), children: [
                SwitchListTile(title: const Text('Bật Equalizer'), value: pl.eqOn, onChanged: pl.setEqOn),
                Wrap(spacing: 8, children: [
                  for (final e in _presets.entries) ActionChip(label: Text(e.key), onPressed: () => _preset(pl, p, e.value)),
                ]),
                const SizedBox(height: 16),
                SizedBox(
                  height: 280,
                  child: Row(children: [
                    for (var i = 0; i < p.bands.length; i++)
                      Expanded(
                        child: Column(children: [
                          Text(
                            '${(i < pl.eqGains.length ? pl.eqGains[i] : 0).toStringAsFixed(0)} dB',
                            style: const TextStyle(fontSize: 11),
                          ),
                          Expanded(
                            child: RotatedBox(
                              quarterTurns: 3,
                              child: Slider(
                                value: (i < pl.eqGains.length ? pl.eqGains[i] : 0.0)
                                    .clamp(p.minDecibels, p.maxDecibels)
                                    .toDouble(),
                                min: p.minDecibels,
                                max: p.maxDecibels,
                                onChanged: pl.eqOn ? (v) => pl.setEqGain(i, v) : null,
                                onChangeEnd: (_) => pl.saveEq(),
                              ),
                            ),
                          ),
                          Text('${_hz(p.bands[i].centerFrequency)} Hz', style: const TextStyle(fontSize: 11)),
                        ]),
                      ),
                  ]),
                ),
              ]);
            },
          );
        }),
      );
}
