import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/layout.dart';
import '../core/quran.dart';
import '../core/scope.dart';
import '../core/strings.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'reader_screen.dart';

/// The basmala as it opens the first ayah of each surah in the text, shown on its own line in the mushaf.
const _basmala = 'بِسْمِ ٱللَّهِ ٱلرَّحْمَـٰنِ ٱلرَّحِيمِ';
const _pageKey = 'mushaf_page';

/// The part of a surah that falls on one mushaf page.
/// [basmala] is true when the basmala was taken off the first ayah to stand on its own line.
typedef _Segment = ({int surah, String title, bool opens, bool basmala, List<Map<String, dynamic>> ayat});

/// Opens the mushaf at [page], else at the page the reader last had open, or at the first page.
Future<void> openMushaf(BuildContext context, {required Map<int, String> chapters, required String bookTitle, int? page}) async {
  final saved = page ?? (await SharedPreferences.getInstance()).getInt(_pageKey) ?? 1;
  if (!context.mounted) {
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MushafScreen(chapters: chapters, bookTitle: bookTitle, startPage: saved)));
}

/// The Quran page by page, as the 604 pages of the Madinah mushaf. Pages turn right to left.
class MushafScreen extends StatefulWidget {
  const MushafScreen({super.key, required this.chapters, required this.bookTitle, this.startPage = 1});

  /// Surah number to chapter id.
  final Map<int, String> chapters;
  final String bookTitle;
  final int startPage;

  @override
  State<MushafScreen> createState() => _MushafScreenState();
}

class _MushafScreenState extends State<MushafScreen> {
  late final PageController _pages = PageController(initialPage: widget.startPage.clamp(1, mushafPages) - 1);
  late int _page = widget.startPage.clamp(1, mushafPages);
  final Map<int, Future<Map<String, dynamic>>> _surahs = {};
  final Map<int, Future<List<_Segment>>> _pageData = {};

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> _surah(int number) {
    return _surahs.putIfAbsent(number, () {
      final id = widget.chapters[number];
      if (id == null) {
        return Future<Map<String, dynamic>>.error(StateError('Surah $number is missing'));
      }
      return AppScope.read(context).chapter(id);
    });
  }

  Future<List<_Segment>> _load(int page) async {
    final (first, last) = pageRange(page);
    final (firstSurah, firstAyah) = ayahAt(first);
    final (lastSurah, lastAyah) = ayahAt(last);
    final segments = <_Segment>[];
    for (var surah = firstSurah; surah <= lastSurah; surah++) {
      final from = surah == firstSurah ? firstAyah : 1;
      final to = surah == lastSurah ? lastAyah : surahAyat[surah - 1];
      final chapter = await _surah(surah);
      final ayat = <Map<String, dynamic>>[];
      var basmala = false;
      for (final row in (chapter['paragraphs'] as List? ?? const [])) {
        final ayah = Map<String, dynamic>.from(row as Map);
        final number = (ayah['number'] as num?)?.toInt() ?? 0;
        if (number < from || number > to) {
          continue;
        }
        final text = (ayah['arabic'] ?? '').toString().trim();
        if (number == 1 && surah != 1 && text.startsWith(_basmala)) {
          ayah['arabic'] = text.substring(_basmala.length).trim();
          basmala = true;
        }
        ayat.add(ayah);
      }
      segments.add((surah: surah, title: (chapter['arabic_title'] ?? '').toString(), opens: from == 1, basmala: basmala, ayat: ayat));
    }
    return segments;
  }

  Future<List<_Segment>> _segments(int page) => _pageData.putIfAbsent(page, () => _load(page));

  void _retry(int page) {
    final (first, last) = pageRange(page);
    for (var surah = ayahAt(first).$1; surah <= ayahAt(last).$1; surah++) {
      _surahs.remove(surah);
    }
    setState(() => _pageData.remove(page));
  }

  Future<void> _turned(int index) async {
    setState(() => _page = index + 1);
    await (await SharedPreferences.getInstance()).setInt(_pageKey, index + 1);
  }

  /// Opens the reader with translation at the first ayah of the page.
  void _readHere() {
    final (surah, ayah) = ayahAt(pageRange(_page).$1);
    final id = widget.chapters[surah];
    if (id != null) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(chapterId: id, bookTitle: widget.bookTitle, startAt: ayah)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = AppScope.of(context).prefs;
    final look = ReaderLook.of(prefs.theme);
    final (surah, ayah) = ayahAt(pageRange(_page).$1);
    return Scaffold(
      backgroundColor: look.page,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(Layout.page(context).left, 8, Layout.page(context).right, 4),
              child: Row(
                children: [
                  RoundButton(icon: Icons.arrow_back_rounded, label: context.t('back'), onTap: () => Navigator.of(context).maybePop()),
                  Expanded(
                    child: Text(
                      context.t('mushaf_place', {'page': _page, 'juz': juzOf(surah, ayah)}),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: look.muted),
                    ),
                  ),
                  RoundButton(icon: Icons.translate_rounded, label: context.t('read_with_translation'), onTap: _readHere),
                ],
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pages,
                reverse: true,
                itemCount: mushafPages,
                onPageChanged: _turned,
                itemBuilder: (context, index) => _MushafPage(
                  page: index + 1,
                  segments: _segments(index + 1),
                  scale: prefs.arabicScale,
                  look: look,
                  onRetry: () => _retry(index + 1),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MushafPage extends StatelessWidget {
  const _MushafPage({required this.page, required this.segments, required this.scale, required this.look, required this.onRetry});

  final int page;
  final Future<List<_Segment>> segments;
  final double scale;
  final ReaderLook look;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final size = 23 * scale;
    final style = TextStyle(fontFamily: AppTheme.arabic, fontSize: size, height: 2.0, color: look.ink);
    return FutureBuilder<List<_Segment>>(
      future: segments,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data == null) {
          return Padding(padding: Layout.page(context, top: 16), child: LoadView(error: snapshot.error, onRetry: onRetry));
        }
        return ListView(
          padding: Layout.page(context, top: 8, bottom: 20),
          children: [
            for (final segment in data) ...[
              if (segment.opens) ...[
                Container(
                  margin: const EdgeInsets.only(top: 8, bottom: 6),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(border: Border.all(color: Palette.gold, width: 1.2), borderRadius: BorderRadius.circular(14)),
                  child: ArabicText(segment.title, size: 20, align: TextAlign.center, color: look.ink),
                ),
                if (segment.basmala) ArabicText(_basmala, size: size, align: TextAlign.center, color: look.ink),
              ],
              Text.rich(
                TextSpan(
                  children: [
                    for (final ayah in segment.ayat) ...[
                      TextSpan(text: '${(ayah['arabic'] ?? '').toString().trim()} '),
                      WidgetSpan(alignment: PlaceholderAlignment.middle, child: AyahMark((ayah['number'] as num).toInt(), size: size)),
                      const TextSpan(text: ' '),
                    ],
                  ],
                ),
                textDirection: TextDirection.rtl,
                textAlign: TextAlign.justify,
                style: style,
              ),
            ],
            const SizedBox(height: 12),
            Text(AyahMark.digits(page), textAlign: TextAlign.center, style: TextStyle(fontFamily: AppTheme.arabic, fontSize: 16, color: look.muted)),
          ],
        );
      },
    );
  }
}
