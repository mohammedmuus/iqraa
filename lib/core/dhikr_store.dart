import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'cache.dart';
import 'session.dart';

/// Dhikr counts kept on the phone, so counting works without internet or an account. When signed in, whole day
/// totals go to the server, which keeps the higher number, so repeated or late uploads never double count.
class DhikrStore extends ChangeNotifier {
  DhikrStore(this.api, this.cache, this.session);

  static const _countsKey = 'dhikr_counts';
  static const _dirtyKey = 'dhikr_dirty';
  static const _goalKey = 'dhikr_goal';
  static const _usageKey = 'dhikr_usage';
  static const _roundsKey = 'dhikr_rounds';
  static const limit = 100000;

  final Api api;
  final PublicCache cache;
  final Session session;

  List<Map<String, dynamic>> adhkar = const [];

  /// Sahih duas for Ramadan, sent only while staff show the Ramadan tab.
  List<Map<String, dynamic>> ramadanDuas = const [];
  Map<String, Map<String, int>> _days = {};

  /// Every count the reader has made on this phone, per dhikr, kept for good so their favourites can be suggested.
  Map<String, int> _usage = {};
  Map<String, dynamic>? profile;

  /// The reader's own daily goal for every dhikr, or null to use each dhikr's suggested goal.
  int? goal;

  /// Where the current round of each dhikr started, as a share of today's total. A finished goal starts a new round
  /// from zero on the counter while the day's total, and so the rankings, keep everything counted.
  Map<String, int> _rounds = {};
  String _roundDay = '';
  bool _dirty = false;
  Timer? _syncSoon;

  static String day([DateTime? when]) {
    final d = when ?? DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  int today(String slug) => _days[day()]?[slug] ?? 0;

  /// The count of the current round, which is what the counter shows.
  int round(String slug) {
    _freshRounds();
    return (today(slug) - (_rounds[slug] ?? 0)).clamp(0, limit);
  }

  /// Starts a new round of this dhikr from zero. Nothing counted today is lost.
  Future<void> newRound(String slug) async {
    _freshRounds();
    _rounds[slug] = today(slug);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_roundsKey, jsonEncode({'day': _roundDay, 'starts': _rounds}));
  }

  void _freshRounds() {
    final now = day();
    if (_roundDay != now) {
      _roundDay = now;
      _rounds = {};
    }
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final saved = prefs.getString(_countsKey);
      if (saved != null) {
        _days = {
          for (final entry in (jsonDecode(saved) as Map).entries)
            entry.key.toString(): {for (final c in (entry.value as Map).entries) c.key.toString(): (c.value as num).toInt()},
        };
      }
    } on Object {
      _days = {};
    }
    try {
      final saved = prefs.getString(_usageKey);
      _usage = saved == null ? {} : {for (final entry in (jsonDecode(saved) as Map).entries) entry.key.toString(): (entry.value as num).toInt()};
    } on Object {
      _usage = {};
    }
    // Readers who counted before usage was kept start from the days still on the phone.
    if (_usage.isEmpty) {
      for (final counts in _days.values) {
        counts.forEach((slug, count) => _usage[slug] = (_usage[slug] ?? 0) + count);
      }
    }
    try {
      final saved = prefs.getString(_roundsKey);
      final rounds = saved == null ? null : jsonDecode(saved) as Map;
      if (rounds != null && rounds['day'] == day()) {
        _roundDay = day();
        _rounds = {for (final entry in (rounds['starts'] as Map).entries) entry.key.toString(): (entry.value as num).toInt()};
      }
    } on Object {
      _rounds = {};
    }
    _dirty = prefs.getBool(_dirtyKey) ?? false;
    goal = prefs.getInt(_goalKey);
    notifyListeners();
  }

  int goalFor(Map<String, dynamic> dhikr) => goal ?? (dhikr['daily_goal'] as num?)?.toInt() ?? 33;

  Future<void> setGoal(int? value) async {
    goal = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    value == null ? await prefs.remove(_goalKey) : await prefs.setInt(_goalKey, value);
  }

  Future<void> loadAdhkar() async {
    final data = await cache.load('dhikr');
    adhkar = [for (final row in (data['adhkar'] as List? ?? const [])) Map<String, dynamic>.from(row as Map)];
    ramadanDuas = [for (final row in (data['ramadan_duas'] as List? ?? const [])) Map<String, dynamic>.from(row as Map)];
    notifyListeners();
  }

  /// The adhkar this reader counts most, busiest first.
  List<String> mostUsed({int take = 3}) {
    final used = _usage.entries.where((entry) => entry.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value));
    return [for (final entry in used.take(take)) entry.key];
  }

  void add(String slug, [int by = 1]) {
    final key = day();
    final counts = _days.putIfAbsent(key, () => {});
    counts[slug] = ((counts[slug] ?? 0) + by).clamp(0, limit);
    _usage[slug] = ((_usage[slug] ?? 0) + by).clamp(0, 1 << 31);
    _dirty = true;
    notifyListeners();
    unawaited(_save());
    _syncSoon?.cancel();
    _syncSoon = Timer(const Duration(seconds: 4), () => unawaited(sync()));
  }

  /// Sends the last week's totals and takes the server's figures back for days counted on another phone.
  Future<void> sync() async {
    if (!session.signedIn) {
      return;
    }
    try {
      if (_dirty) {
        final entries = [
          for (final MapEntry(key: date, value: counts) in _days.entries)
            for (final MapEntry(key: slug, value: count) in counts.entries)
              if (count > 0) {'dhikr': slug, 'day': date, 'count': count},
        ];
        if (entries.isNotEmpty) {
          final data = Map<String, dynamic>.from(await api.post('dhikr/counts', body: {'entries': entries}, auth: true) as Map);
          _takeProfile(Map<String, dynamic>.from(data['profile'] as Map));
        }
        _dirty = false;
        await _save();
      } else {
        _takeProfile(Map<String, dynamic>.from(await api.get('dhikr/me', auth: true) as Map));
      }
    } on ApiException {
      return;
    }
  }

  Future<Map<String, dynamic>> updateProfile(Map<String, dynamic> changes) async {
    final data = Map<String, dynamic>.from(await api.patch('dhikr/me', body: changes, auth: true) as Map);
    _takeProfile(data);
    return data;
  }

  void _takeProfile(Map<String, dynamic> data) {
    profile = data;
    final server = data['today'];
    if (server is Map) {
      final counts = _days.putIfAbsent(day(), () => {});
      server.forEach((slug, value) {
        final count = (value as num).toInt();
        if (count > (counts[slug.toString()] ?? 0)) {
          counts[slug.toString()] = count;
        }
      });
    }
    notifyListeners();
  }

  void forgetAccount() {
    profile = null;
    notifyListeners();
  }

  Future<void> _save() async {
    // Only the last eight days are kept; the server accepts a week back.
    final oldest = day(DateTime.now().subtract(const Duration(days: 8)));
    _days.removeWhere((date, _) => date.compareTo(oldest) < 0);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_countsKey, jsonEncode(_days));
    await prefs.setString(_usageKey, jsonEncode(_usage));
    await prefs.setBool(_dirtyKey, _dirty);
  }
}
