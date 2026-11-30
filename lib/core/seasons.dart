import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'strings.dart';

/// Ramadan and Eid greetings. Staff flip the switches in Site settings; each phone reads them from the app's
/// config when the app opens and every few hours in the background, and shows each greeting once. Phones check
/// in at their own times, so the server is never asked by every reader at once.
class Seasons {
  const Seasons._();

  /// Also listed under BGTaskSchedulerPermittedIdentifiers in ios/Runner/Info.plist and registered in AppDelegate.
  static const task = 'tz.or.iqraa.seasons';
  static const _shownKey = 'greetings_shown';
  static const _firstId = 900100;

  static const _ayat = {
    'ramadan': ('شَهْرُ رَمَضَانَ الَّذِي أُنزِلَ فِيهِ الْقُرْآنُ هُدًى لِّلنَّاسِ', 'greet_ramadan_ayah'),
    'eid_fitr': ('وَلِتُكْمِلُوا الْعِدَّةَ وَلِتُكَبِّرُوا اللَّهَ عَلَىٰ مَا هَدَاكُمْ وَلَعَلَّكُمْ تَشْكُرُونَ', 'greet_fitr_ayah'),
    'eid_adha': ('لَن يَنَالَ اللَّهَ لُحُومُهَا وَلَا دِمَاؤُهَا وَلَٰكِن يَنَالُهُ التَّقْوَىٰ مِنكُمْ', 'greet_adha_ayah'),
  };

  /// Starts the background check, about every six hours when the phone is online.
  static Future<void> start() async {
    await Workmanager().registerPeriodicTask(
      task,
      task,
      frequency: const Duration(hours: 6),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  /// Shows any greeting in [config] this phone has not shown before.
  static Future<void> check(Map<String, dynamic> config) async {
    final greetings = [for (final row in (config['greetings'] as List? ?? const [])) Map<String, dynamic>.from(row as Map)];
    if (greetings.isEmpty) {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final shown = prefs.getStringList(_shownKey) ?? <String>[];
    final language = prefs.getString('language') ?? 'en';
    for (final greeting in greetings) {
      final id = (greeting['id'] ?? '').toString();
      final kind = (greeting['kind'] ?? '').toString();
      final ayah = _ayat[kind];
      if (id.isEmpty || ayah == null || shown.contains(id)) {
        continue;
      }
      // Marked first, so a check running twice at the same moment cannot greet twice.
      shown.add(id);
      await prefs.setStringList(_shownKey, shown.length > 20 ? shown.sublist(shown.length - 20) : shown);
      await _show(_firstId + _ayat.keys.toList().indexOf(kind), language, kind, ayah);
    }
  }

  static Future<void> _show(int id, String language, String kind, (String, String) ayah) async {
    String t(String key) => Strings.of(language, key);
    final title = t('greet_${kind}_title');
    final translation = language == 'ar' ? '' : '\n${t(ayah.$2)}';
    final body = '${t('greet_${kind}_body')}\n\n${ayah.$1}$translation';
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
        iOS: DarwinInitializationSettings(requestAlertPermission: false, requestSoundPermission: false, requestBadgePermission: false),
      ),
    );
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (await android?.areNotificationsEnabled() == false) {
      return;
    }
    await plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'tz.or.iqraa.seasons',
          t('channel_seasons'),
          icon: 'ic_notification',
          styleInformation: BigTextStyleInformation(body, contentTitle: title),
        ),
        iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
      ),
    );
  }
}
