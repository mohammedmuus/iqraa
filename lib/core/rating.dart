import 'package:in_app_review/in_app_review.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Asks for a store rating once the reader has finished a few chapters, and then not again for months.
/// The store decides whether its rating card actually shows.
class RatingPrompt {
  RatingPrompt._();

  static const _readsKey = 'rating_reads';
  static const _askedKey = 'rating_asked_at';
  static const _readsBeforeAsking = 5;
  static const _daysBetween = 120;

  static Future<void> chapterFinished() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final reads = (prefs.getInt(_readsKey) ?? 0) + 1;
      await prefs.setInt(_readsKey, reads);
      if (reads < _readsBeforeAsking) {
        return;
      }
      final asked = DateTime.tryParse(prefs.getString(_askedKey) ?? '');
      if (asked != null && DateTime.now().difference(asked).inDays < _daysBetween) {
        return;
      }
      final review = InAppReview.instance;
      if (!await review.isAvailable()) {
        return;
      }
      await prefs.setString(_askedKey, DateTime.now().toIso8601String());
      await review.requestReview();
    } on Object {
      return;
    }
  }
}
