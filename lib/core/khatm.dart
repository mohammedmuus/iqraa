import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'quran.dart';

/// A plan to read the whole Quran in a number of days, as equal shares of the 604 mushaf pages.
/// Kept on the phone only.
class KhatmPlan {
  const KhatmPlan({required this.days, required this.start, required this.done});

  final int days;
  final DateTime start;

  /// Days read so far, counted from 0.
  final Set<int> done;

  static const _key = 'khatm_plan';
  static const choices = [30, 20, 15, 10, 7];

  static Future<KhatmPlan?> load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      if (saved == null) {
        return null;
      }
      final data = jsonDecode(saved) as Map;
      final start = DateTime.parse(data['start'].toString());
      return KhatmPlan(
        days: (data['days'] as num).toInt().clamp(1, mushafPages),
        start: DateTime(start.year, start.month, start.day),
        done: {for (final day in (data['done'] as List? ?? const [])) (day as num).toInt()},
      );
    } on Object {
      return null;
    }
  }

  static Future<KhatmPlan> begin(int days) async {
    final now = DateTime.now();
    final plan = KhatmPlan(days: days.clamp(1, mushafPages), start: DateTime(now.year, now.month, now.day), done: const {});
    await plan._save();
    return plan;
  }

  static Future<void> clear() async => (await SharedPreferences.getInstance()).remove(_key);

  Future<void> _save() async {
    final start = '${this.start.year}-${this.start.month.toString().padLeft(2, '0')}-${this.start.day.toString().padLeft(2, '0')}';
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode({'days': days, 'start': start, 'done': done.toList()..sort()}));
  }

  Future<KhatmPlan> mark(int day, bool read) async {
    final plan = KhatmPlan(days: days, start: start, done: read ? {...done, day} : ({...done}..remove(day)));
    await plan._save();
    return plan;
  }

  /// Today's day of the plan, from 0, kept inside the plan once it runs past the end.
  int get today {
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day).difference(start).inDays;
    return days.clamp(0, this.days - 1);
  }

  /// First and last mushaf page of a day's share.
  (int, int) pages(int day) => (day * mushafPages ~/ days + 1, (day + 1) * mushafPages ~/ days);

  double get progress => done.length / days;

  bool get finished => done.length >= days;
}
