import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'db.dart';
import 'main.dart' show art, grad, purple;
import 'player.dart';

String fmtDur(int ms) {
  if (ms < 60000) return '${ms ~/ 1000} giây';
  final m = ms ~/ 60000;
  return m < 60 ? '$m phút' : '${m ~/ 60} giờ ${m % 60} phút';
}

class StatsPage extends StatefulWidget {
  const StatsPage({super.key});
  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  int mode = 0; // 0 ngày, 1 tuần, 2 tháng
  late final Future<Map<String, int>> f;

  @override
  void initState() {
    super.initState();
    f = context.read<Player>().flushStats().then((_) async {
      final r = await Db.d.query('daily_stats');
      return {for (final e in r) e['day'] as String: e['ms'] as int};
    });
  }

  static DateTime _d(DateTime x, [int add = 0]) => DateTime(x.year, x.month, x.day + add);

  int _sum(Map<String, int> d, DateTime a, DateTime b) {
    var t = 0;
    for (var x = a; !x.isAfter(b); x = _d(x, 1)) {
      t += d[dayKey(x)] ?? 0;
    }
    return t;
  }

  int _month(Map<String, int> d, DateTime m) {
    final pre = '${m.year}-${m.month.toString().padLeft(2, '0')}';
    return d.entries.where((e) => e.key.startsWith(pre)).fold(0, (a, e) => a + e.value);
  }

  List<MapEntry<String, int>> _buckets(Map<String, int> d, DateTime today) {
    final out = <MapEntry<String, int>>[];
    if (mode == 0) {
      for (var i = 6; i >= 0; i--) {
        final x = _d(today, -i);
        out.add(MapEntry('${x.day}/${x.month}', d[dayKey(x)] ?? 0));
      }
    } else if (mode == 1) {
      final ws = _d(today, -(today.weekday - 1));
      for (var i = 7; i >= 0; i--) {
        final s = _d(ws, -7 * i);
        out.add(MapEntry('${s.day}/${s.month}', _sum(d, s, _d(s, 6))));
      }
    } else {
      for (var i = 5; i >= 0; i--) {
        final m = DateTime(today.year, today.month - i);
        out.add(MapEntry('${m.month}/${m.year % 100}', _month(d, m)));
      }
    }
    return out;
  }

  Widget _card(BuildContext c, String t, int ms) => Container(
        width: 160,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: purple.withOpacity(.15), borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t, style: Theme.of(c).textTheme.bodySmall),
          const SizedBox(height: 4),
          Text(fmtDur(ms), style: Theme.of(c).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        ]),
      );

  Widget _chart(List<MapEntry<String, int>> b) {
    final mx = b.fold<int>(1, (a, e) => e.value > a ? e.value : a);
    String barLabel(int ms) {
      if (ms == 0) return '';
      if (ms < 60000) return '<1p';
      return '${(ms / 60000).round()}p';
    }

    return SizedBox(
      height: 185,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < b.length; i++)
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              FittedBox(fit: BoxFit.scaleDown, child: Text(barLabel(b[i].value), style: const TextStyle(fontSize: 10))),
              const SizedBox(height: 2),
              Container(
                height: 4 + 110 * b[i].value / mx,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  gradient: i == b.length - 1 ? grad : null,
                  color: i == b.length - 1 ? null : purple.withOpacity(.4),
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              const SizedBox(height: 4),
              FittedBox(fit: BoxFit.scaleDown, child: Text(b[i].key, style: const TextStyle(fontSize: 10))),
            ]),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Thống kê nghe nhạc')),
        body: FutureBuilder<Map<String, int>>(
          future: f,
          builder: (c, snap) {
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            final d = snap.data!;
            final now = DateTime.now(), today = _d(now);
            final weekStart = _d(today, -(today.weekday - 1));
            return ListView(padding: const EdgeInsets.all(16), children: [
              Wrap(spacing: 12, runSpacing: 12, children: [
                _card(c, 'Hôm nay', d[dayKey(today)] ?? 0),
                _card(c, 'Tuần này', _sum(d, weekStart, today)),
                _card(c, 'Tháng này', _month(d, today)),
                _card(c, 'Tổng cộng', d.values.fold(0, (a, b) => a + b)),
              ]),
              const SizedBox(height: 20),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Ngày')),
                  ButtonSegment(value: 1, label: Text('Tuần')),
                  ButtonSegment(value: 2, label: Text('Tháng')),
                ],
                selected: {mode},
                onSelectionChanged: (s) => setState(() => mode = s.first),
              ),
              const SizedBox(height: 8),
              Text(mode == 0 ? '7 ngày gần nhất (phút)' : mode == 1 ? '8 tuần gần nhất (phút)' : '6 tháng gần nhất (phút)',
                  style: Theme.of(c).textTheme.bodySmall),
              const SizedBox(height: 8),
              _chart(_buckets(d, today)),
              const SizedBox(height: 20),
              Text('Nghe nhiều nhất', style: Theme.of(c).textTheme.titleMedium),
              FutureBuilder<List<Song>>(
                future: Db.songs(where: 'plays>0', order: 'plays DESC', limit: 5),
                builder: (_, s) => Column(children: [
                  for (final x in s.data ?? <Song>[])
                    ListTile(contentPadding: EdgeInsets.zero, leading: art(x, 44), title: Text(x.title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(x.artist, maxLines: 1), trailing: Text('${x.plays} lượt')),
                ]),
              ),
            ]);
          },
        ),
      );
}
