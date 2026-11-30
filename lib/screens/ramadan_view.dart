import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/khatm.dart';
import '../core/layout.dart';
import '../core/quran.dart';
import '../core/scope.dart';
import '../core/strings.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'mushaf_screen.dart';
import 'reminders_screen.dart';

String _clock(DateTime time) {
  final local = time.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

/// The Ramadan tab of Dhikr: suhoor and iftar times, a khatm plan and sahih duas.
/// It only shows while staff turn Ramadan on in Site settings.
class RamadanView extends StatefulWidget {
  const RamadanView({super.key});

  @override
  State<RamadanView> createState() => _RamadanViewState();
}

class _RamadanViewState extends State<RamadanView> {
  KhatmPlan? _plan;
  bool _loaded = false;
  int _days = 30;

  @override
  void initState() {
    super.initState();
    unawaited(KhatmPlan.load().then((plan) {
      if (mounted) {
        setState(() {
          _plan = plan;
          _loaded = true;
        });
      }
    }));
  }

  Future<void> _remind(bool on) async {
    final services = AppScope.read(context);
    final reminders = services.reminders;
    final language = services.prefs.language;
    if (on && !reminders.enabled && !await reminders.turnOn(language)) {
      if (mounted) {
        showMessage(context, context.t('ramadan_allow'));
      }
      return;
    }
    await reminders.setRamadan(on, language);
  }

  Future<void> _read(int page) async {
    final services = AppScope.read(context);
    try {
      final chapters = await services.quranChapters();
      if (mounted) {
        await openMushaf(context, chapters: chapters, bookTitle: context.t('the_quran'), page: page);
      }
    } on ApiException catch (error) {
      if (mounted) {
        showMessage(context, context.describe(error));
      }
    }
  }

  Future<void> _restart() async {
    await KhatmPlan.clear();
    if (mounted) {
      setState(() => _plan = null);
    }
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.muted)),
      );

  Widget _times(BuildContext context) {
    final reminders = AppScope.of(context).reminders;
    final day = reminders.today;
    if (day == null) {
      return Panel(
        child: Column(
          children: [
            Text(context.t('ramadan_city'), textAlign: TextAlign.center),
            const SizedBox(height: 12),
            BusyButton(
              label: context.t('set_up'),
              style: BusyStyle.light,
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RemindersScreen())),
            ),
          ],
        ),
      );
    }
    Widget time(String label, DateTime at) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
            decoration: BoxDecoration(color: Palette.canvas, borderRadius: BorderRadius.circular(14)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 12, color: Palette.muted)),
                const SizedBox(height: 2),
                Text(_clock(at), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Palette.ink)),
              ],
            ),
          ),
        );
    return Panel(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.t('ramadan_times', {'city': reminders.city?.name ?? ''}), style: TextStyle(fontSize: 12.5, color: Palette.body)),
          const SizedBox(height: 10),
          Row(
            children: [
              time(context.t('suhoor_ends'), day.fajr),
              const SizedBox(width: 10),
              time(context.t('iftar_at'), day.maghrib),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: reminders.enabled && reminders.ramadan,
            title: Text(context.t('ramadan_remind')),
            onChanged: _remind,
          ),
        ],
      ),
    );
  }

  Widget _khatm(BuildContext context) {
    final plan = _plan;
    if (!_loaded) {
      return const SizedBox(height: 80);
    }
    if (plan == null) {
      return Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('khatm_note'), style: TextStyle(fontSize: 13, color: Palette.body)),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final days in KhatmPlan.choices)
                  ChoiceChip(
                    label: Text(context.t('khatm_days', {'n': days})),
                    selected: _days == days,
                    onSelected: (_) => setState(() => _days = days),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            BusyButton(
              label: context.t('khatm_start'),
              onPressed: () async {
                final started = await KhatmPlan.begin(_days);
                if (mounted) {
                  setState(() => _plan = started);
                }
              },
            ),
          ],
        ),
      );
    }
    final today = plan.today;
    final (from, to) = plan.pages(today);
    final (surah, ayah) = ayahAt(pageRange(from).$1);
    final read = plan.done.contains(today);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(context.t('khatm_day', {'day': today + 1, 'days': plan.days}), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
              Text(context.t('khatm_read_days', {'n': plan.done.length, 'days': plan.days}), style: TextStyle(fontSize: 12, color: Palette.muted)),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: plan.progress, minHeight: 5, backgroundColor: Palette.stone),
          ),
          const SizedBox(height: 10),
          Text(
            plan.finished ? context.t('khatm_finished') : context.t('khatm_share', {'from': from, 'to': to, 'juz': juzOf(surah, ayah)}),
            style: TextStyle(fontSize: 13, color: Palette.body),
          ),
          const SizedBox(height: 12),
          PairRow(
            first: BusyButton(label: context.t('khatm_open'), style: BusyStyle.light, onPressed: () => _read(from)),
            second: BusyButton(
              label: read ? context.t('khatm_done') : context.t('khatm_mark'),
              style: read ? BusyStyle.light : BusyStyle.green,
              onPressed: () async {
                final changed = await plan.mark(today, !read);
                if (mounted) {
                  setState(() => _plan = changed);
                }
              },
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(onPressed: _restart, child: Text(context.t('khatm_restart'), style: TextStyle(fontSize: 12.5, color: Palette.muted))),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final language = services.prefs.language;
    final duas = services.dhikr.ramadanDuas;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _times(context),
        _heading(context.t('khatm_title')),
        _khatm(context),
        if (duas.isNotEmpty) ...[
          _heading(context.t('ramadan_duas')),
          for (final dua in duas) ...[
            _Dua(dua: dua, language: language),
            const SizedBox(height: 8),
          ],
        ],
      ],
    );
  }
}

class _Dua extends StatelessWidget {
  const _Dua({required this.dua, required this.language});

  final Map<String, dynamic> dua;
  final String language;

  @override
  Widget build(BuildContext context) {
    String text(String key) => (dua[key] ?? '').toString().trim();
    final occasion = text('occasion_$language').isNotEmpty ? text('occasion_$language') : text('occasion_en');
    final source = text('source');
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (occasion.isNotEmpty) Text(occasion, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          ArabicText(text('arabic'), size: 22, color: Palette.ink),
          if (text('english').isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(text('english'), textAlign: TextAlign.justify, style: TextStyle(fontSize: 13, color: Palette.body)),
          ],
          if (text('swahili').isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(text('swahili'), textAlign: TextAlign.justify, style: TextStyle(fontSize: 13, color: Palette.body)),
          ],
          if (source.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(context.t('dua_source', {'source': source}), style: TextStyle(fontSize: 11.5, color: Palette.muted)),
          ],
        ],
      ),
    );
  }
}

/// A small Ramadan card for the home screen while the Ramadan tab is shown.
class RamadanCard extends StatelessWidget {
  const RamadanCard({super.key, required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final day = AppScope.of(context).reminders.today;
    final line = day == null ? context.t('ramadan_card') : context.t('ramadan_card_times', {'suhoor': _clock(day.fajr), 'iftar': _clock(day.maghrib)});
    return Material(
      color: Palette.greenSoft,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: [
              Icon(Icons.nights_stay_outlined, size: 22, color: Palette.green),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.t('ramadan_kareem'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(line, style: TextStyle(fontSize: 12.5, color: Palette.body)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: Palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}
