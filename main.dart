import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audio_session/audio_session.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(VolnaApp(prefs: prefs));
}

const bg = Color(0xFF090B14);
const panel = Color(0xFF15192A);
const accent = Color(0xFF7667FF);

class VolnaApp extends StatelessWidget {
  final SharedPreferences prefs;
  const VolnaApp({super.key, required this.prefs});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'ВОЛНА',
    theme: ThemeData.dark(useMaterial3: true).copyWith(
      scaffoldBackgroundColor: bg,
      colorScheme: const ColorScheme.dark(primary: accent, surface: panel),
    ),
    home: HomePage(prefs: prefs),
  );
}

class Track {
  final String id, title, artist, album, url, artwork;
  final bool previewOnly;
  Track({required this.id, required this.title, required this.artist, required this.album,
    required this.url, this.artwork = '', this.previewOnly = false});
}

class HomePage extends StatefulWidget {
  final SharedPreferences prefs;
  const HomePage({super.key, required this.prefs});
  @override State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final player = AudioPlayer();
  final tracks = <Track>[];
  final downloaded = <Track>[];
  final liked = <String>{};
  final likedArtists = <String>{};
  final likedAlbums = <String>{};
  int tab = 0, selected = 0;
  Color waveColor = const Color(0xFF8A65FF);
  final searchController = TextEditingController();
  List<Track> results = [];
  bool searching = false, loading = false;
  String? searchError;
  StreamSubscription<int?>? _indexSub;

  @override
  void initState() {
    super.initState();
    liked.addAll(widget.prefs.getStringList('liked_tracks') ?? const []);
    likedArtists.addAll(widget.prefs.getStringList('liked_artists') ?? const []);
    likedAlbums.addAll(widget.prefs.getStringList('liked_albums') ?? const []);
    downloaded.addAll((widget.prefs.getStringList('downloaded_tracks') ?? const []).map((s) {
      final m = jsonDecode(s) as Map<String, dynamic>;
      return Track(id: m['id'], title: m['title'], artist: m['artist'], album: m['album'],
        url: m['url'], artwork: m['artwork'] ?? '', previewOnly: true);
    }));
    final cv = widget.prefs.getInt('wave_color');
    if (cv != null) waveColor = Color(cv);
    // Карточка плеера следует за очередью (следующий трек, перемотка назад).
    _indexSub = player.currentIndexStream.listen((i) {
      if (mounted && i != null && i < tracks.length) setState(() => selected = i);
    });
    _configureAudio();
  }

  Future<void> _configureAudio() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  }

  @override
  void dispose() {
    _indexSub?.cancel();
    player.dispose();
    searchController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.prefs.setStringList('liked_tracks', liked.toList());
    await widget.prefs.setStringList('liked_artists', likedArtists.toList());
    await widget.prefs.setStringList('liked_albums', likedAlbums.toList());
    await widget.prefs.setStringList('downloaded_tracks', downloaded.map((t) => jsonEncode({
      'id': t.id, 'title': t.title, 'artist': t.artist, 'album': t.album,
      'url': t.url, 'artwork': t.artwork,
    })).toList());
    await widget.prefs.setInt('wave_color', waveColor.toARGB32());
  }

  void _msg(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> _search() async {
    final q = searchController.text.trim();
    if (q.isEmpty) return;
    setState(() { loading = true; searchError = null; results = []; });
    try {
      // iTunes Search API returns licensed store previews, generally about 30 seconds.
      final uri = Uri.https('itunes.apple.com', '/search', {'term': q, 'entity': 'song', 'limit': '25'});
      final response = await http.get(uri).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final items = (data['results'] as List? ?? []).whereType<Map<String, dynamic>>();
      final found = items.where((m) => m['previewUrl'] != null).map((m) => Track(
        id: '${m['trackId']}', title: '${m['trackName'] ?? 'Без названия'}',
        artist: '${m['artistName'] ?? 'Неизвестный артист'}',
        album: '${m['collectionName'] ?? 'Сингл'}',
        url: '${m['previewUrl']}', artwork: '${m['artworkUrl100'] ?? ''}', previewOnly: true,
      )).toList();
      if (mounted) setState(() => results = found);
      if (found.isEmpty) _msg('Не найдено доступных превью для этого запроса.');
    } on SocketException {
      if (mounted) setState(() => searchError = 'Нет подключения к интернету.');
    } on http.ClientException {
      if (mounted) setState(() => searchError = 'Ошибка сети. Проверьте подключение.');
    } on TimeoutException {
      if (mounted) setState(() => searchError = 'Сервер не отвечает. Попробуйте позже.');
    } catch (e) {
      if (mounted) setState(() => searchError = 'Не удалось выполнить поиск: $e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _play(Track t, {List<Track>? queue}) async {
    try {
      final list = queue ?? tracks;
      if (queue != null) {
        tracks
          ..clear()
          ..addAll(queue);
      }
      selected = tracks.indexWhere((x) => x.id == t.id);
      if (selected < 0) { tracks.add(t); selected = tracks.length - 1; }
      final start = selected;
      await player.setAudioSources(
        tracks.map((x) => AudioSource.uri(Uri.parse(x.url))).toList(),
        initialIndex: start,
      );
      if (!mounted) return;
      setState(() => selected = start);
      // play() завершается только после остановки, поэтому не ждём его.
      unawaited(player.play().catchError((Object e) => _msg('Не удалось воспроизвести трек: $e')));
    } catch (e) { _msg('Не удалось воспроизвести трек: $e'); }
  }

  Future<void> _importLocal() async {
    final pick = await FilePicker.platform.pickFiles(type: FileType.audio, allowMultiple: true);
    if (pick == null) return;
    final added = pick.files.where((f) => f.path != null).map((f) => Track(
      id: f.path!, title: f.name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
      artist: 'Локальный файл', album: 'На устройстве', url: Uri.file(f.path!).toString(),
    )).toList();
    setState(() => tracks.addAll(added));
    if (added.isNotEmpty) await _play(added.first);
  }

  Future<void> _downloadPreview(Track t) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final safe = t.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final file = File('${dir.path}/preview_$safe.m4a');
      if (!await file.exists()) {
        final response = await http.get(Uri.parse(t.url)).timeout(const Duration(seconds: 40));
        if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
        await file.writeAsBytes(response.bodyBytes, flush: true);
      }
      final local = Track(id: 'download_$safe', title: t.title, artist: t.artist,
        album: t.album, url: Uri.file(file.path).toString(), artwork: t.artwork, previewOnly: true);
      if (!downloaded.any((x) => x.id == local.id)) downloaded.add(local);
      await _save();
      if (mounted) setState(() {});
      _msg('Превью сохранено на устройстве. Это не полная песня.');
    } catch (e) { _msg('Не удалось скачать превью: $e'); }
  }

  Future<void> _likeTrack(Track t) async {
    setState(() => liked.contains(t.id) ? liked.remove(t.id) : liked.add(t.id));
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_home(), _library(), _artists(), _settings()];
    return Scaffold(
      appBar: AppBar(backgroundColor: bg,
        title: const Text('ВОЛНА', style: TextStyle(letterSpacing: 4, fontWeight: FontWeight.w900)),
        actions: [
          IconButton(tooltip: 'Поиск музыки', onPressed: () => setState(() => tab = 4), icon: const Icon(Icons.search)),
          IconButton(tooltip: 'Добавить файл', onPressed: _importLocal, icon: const Icon(Icons.add_circle_outline)),
        ]),
      body: SafeArea(child: tab == 4 ? _searchPage() : pages[tab]),
      bottomNavigationBar: NavigationBar(
        backgroundColor: panel, indicatorColor: accent.withValues(alpha: .25), selectedIndex: tab == 4 ? 0 : tab,
        onDestinationSelected: (v) => setState(() => tab = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.graphic_eq), label: 'Главная'),
          NavigationDestination(icon: Icon(Icons.favorite_border), label: 'Медиатека'),
          NavigationDestination(icon: Icon(Icons.mic_none), label: 'Артисты'),
          NavigationDestination(icon: Icon(Icons.palette_outlined), label: 'Волна'),
        ]),
    );
  }

  Widget _searchPage() => ListView(padding: const EdgeInsets.all(18), children: [
    const Text('Поиск музыки', style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold)),
    const SizedBox(height: 12),
    TextField(controller: searchController, textInputAction: TextInputAction.search, onSubmitted: (_) => _search(),
      decoration: InputDecoration(hintText: 'Название песни или артист', filled: true, fillColor: panel,
        prefixIcon: const Icon(Icons.search), suffixIcon: IconButton(onPressed: _search, icon: const Icon(Icons.arrow_forward)))),
    const SizedBox(height: 12),
    if (loading) const Center(child: CircularProgressIndicator()),
    if (searchError != null) Text(searchError!, style: const TextStyle(color: Colors.redAccent)),
    ...results.map((t) => _resultRow(t)),
    const Text('Источник: iTunes Search API. В результатах доступны только короткие предпрослушивания, не полные записи.',
      style: TextStyle(color: Colors.white38, fontSize: 12)),
  ]);

  Widget _resultRow(Track t) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: _art(t),
    title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text('${t.artist} · превью'),
    trailing: PopupMenuButton<String>(onSelected: (v) {
      if (v == 'play') _play(t, queue: results);
      if (v == 'download') _downloadPreview(t);
      if (v == 'like') _likeTrack(t);
    }, itemBuilder: (_) => const [
      PopupMenuItem(value: 'play', child: Text('Слушать превью')),
      PopupMenuItem(value: 'download', child: Text('Сохранить превью')),
      PopupMenuItem(value: 'like', child: Text('Лайк')),
    ]),
    onTap: () => _play(t, queue: results),
  );

  Widget _art(Track t) => ClipRRect(borderRadius: BorderRadius.circular(12), child: t.artwork.isEmpty
    ? Container(width: 50, height: 50, color: waveColor.withValues(alpha: .25), child: const Icon(Icons.music_note))
    : Image.network(t.artwork, width: 50, height: 50, fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(width: 50, height: 50, color: waveColor.withValues(alpha: .25), child: const Icon(Icons.music_note))));

  Widget _home() => ListView(padding: const EdgeInsets.all(18), children: [
    const Text('ТВОЯ МУЗЫКА', style: TextStyle(color: Colors.white54, letterSpacing: 2, fontSize: 11)),
    const SizedBox(height: 8), const Text('Поймай свою волну', style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold)),
    const SizedBox(height: 18), _waveCard(),
    const SizedBox(height: 18), Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      const Text('Недавно добавлено', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      TextButton(onPressed: () => setState(() => tab = 4), child: const Text('Найти музыку'))]),
    if (tracks.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('Добавь музыку с устройства или найди превью онлайн.', style: TextStyle(color: Colors.white60)))
    else ...[_playerCard(), ...tracks.asMap().entries.map((e) => _trackRow(e.value, e.key))],
  ]);

  Widget _waveCard() => Container(padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(borderRadius: BorderRadius.circular(24),
      gradient: LinearGradient(colors: [waveColor.withValues(alpha: .30), const Color(0xFF19162D), panel]),
      border: Border.all(color: waveColor.withValues(alpha: .55))),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('МОЯ ВОЛНА', style: TextStyle(letterSpacing: 2, fontWeight: FontWeight.bold)),
      const SizedBox(height: 12), SizedBox(height: 74, width: double.infinity, child: CustomPaint(painter: WavePainter(waveColor))),
      const SizedBox(height: 8), const Text('Музыка под твоё настроение', style: TextStyle(color: Colors.white70)),
    ]));

  Widget _playerCard() => Container(padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(22)),
    child: Column(children: [
      Row(children: [
        _art(tracks[selected.clamp(0, tracks.length - 1)]),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tracks[selected.clamp(0, tracks.length - 1)].title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          Text(tracks[selected.clamp(0, tracks.length - 1)].artist, style: const TextStyle(color: Colors.white60)),
        ])),
        IconButton(onPressed: () => _likeTrack(tracks[selected.clamp(0, tracks.length - 1)]),
          icon: Icon(liked.contains(tracks[selected.clamp(0, tracks.length - 1)].id) ? Icons.favorite : Icons.favorite_border,
            color: liked.contains(tracks[selected.clamp(0, tracks.length - 1)].id) ? Colors.pinkAccent : Colors.white)),
      ]),
      StreamBuilder<Duration>(stream: player.positionStream, builder: (_, snap) {
        final d = player.duration ?? Duration.zero, p = snap.data ?? Duration.zero;
        final max = d.inMilliseconds.toDouble();
        return Column(children: [
          Slider(value: max <= 0 ? 0 : p.inMilliseconds.clamp(0, d.inMilliseconds).toDouble(),
            max: max <= 0 ? 1 : max, onChanged: max <= 0 ? null : (v) => player.seek(Duration(milliseconds: v.round())), activeColor: waveColor),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(_time(p)), Text(_time(d))]),
        ]);
      }),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconButton(onPressed: tracks.length < 2 ? null : player.seekToPrevious, icon: const Icon(Icons.skip_previous_rounded, size: 34)),
        StreamBuilder<PlayerState>(stream: player.playerStateStream, builder: (_, s) {
          final isPlaying = s.data?.playing ?? false;
          return Container(decoration: BoxDecoration(color: waveColor, shape: BoxShape.circle),
            child: IconButton(onPressed: () => isPlaying ? player.pause() : player.play(),
              icon: Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 34)));
        }),
        IconButton(onPressed: tracks.length < 2 ? null : player.seekToNext, icon: const Icon(Icons.skip_next_rounded, size: 34)),
      ]),
    ]));

  String _time(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  Widget _trackRow(Track t, int i) => ListTile(contentPadding: EdgeInsets.zero, leading: _art(t),
    title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(t.artist),
    trailing: IconButton(onPressed: () => _likeTrack(t),
      icon: Icon(liked.contains(t.id) ? Icons.favorite : Icons.favorite_border,
        color: liked.contains(t.id) ? Colors.pinkAccent : Colors.white60)),
    onTap: () => _play(t));

  Widget _library() => ListView(padding: const EdgeInsets.all(18), children: [
    const Text('Медиатека', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
    _section('Понравившиеся треки', tracks.where((t) => liked.contains(t.id)).map((t) => t.title).toList()),
    Card(color: panel, child: ExpansionTile(title: const Text('Сохранённые превью'), children: [
      if (downloaded.isEmpty) const ListTile(title: Text('Пока здесь пусто', style: TextStyle(color: Colors.white38)))
      else ...downloaded.map((t) => ListTile(title: Text(t.title), subtitle: Text(t.artist),
        onTap: () => _play(t, queue: downloaded))),
    ])),
    _section('Любимые артисты', likedArtists.toList()),
    _section('Любимые альбомы', likedAlbums.toList()),
  ]);

  Widget _section(String title, List<String> items) => Card(color: panel, child: ExpansionTile(title: Text(title), children: [
    if (items.isEmpty) const ListTile(title: Text('Пока здесь пусто', style: TextStyle(color: Colors.white38)))
    else ...items.map((s) => ListTile(title: Text(s))),
  ]));

  Widget _artists() => ListView(padding: const EdgeInsets.all(18), children: [
    const Text('Артисты', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
    const SizedBox(height: 10),
    const Text('Каталог артистов и подтверждённые значки требуют подключения полноценного музыкального каталога.', style: TextStyle(color: Colors.white60)),
    const SizedBox(height: 18), const Text('Волна на двоих', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
    const Text('Для общей подборки нужны пользовательские аккаунты, согласие обоих участников и серверная синхронизация.', style: TextStyle(color: Colors.white60)),
  ]);

  Widget _settings() => ListView(padding: const EdgeInsets.all(18), children: [
    const Text('Настройка волны', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
    const SizedBox(height: 12), _waveCard(), const SizedBox(height: 18),
    const Text('Выбери цвет', style: TextStyle(fontWeight: FontWeight.bold)), const SizedBox(height: 12),
    Wrap(spacing: 12, runSpacing: 12, children: [
      for (final c in [Colors.red, Colors.deepOrange, Colors.orange, Colors.yellow, Colors.green, Colors.teal, Colors.cyan, Colors.blue, Colors.indigo, Colors.purple, Colors.pink, Colors.white])
        GestureDetector(onTap: () async { setState(() => waveColor = c); await _save(); },
          child: Container(width: 42, height: 42, decoration: BoxDecoration(color: c, shape: BoxShape.circle,
            border: Border.all(color: waveColor == c ? Colors.white : Colors.transparent, width: 3)))),
    ]),
    const SizedBox(height: 24), const Text('Тексты песен', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
    const Text('Для показа полных текстов нужен лицензированный поставщик текстов.', style: TextStyle(color: Colors.white60)),
  ]);
}

class WavePainter extends CustomPainter {
  final Color color;
  WavePainter(this.color);
  @override void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 3..strokeCap = StrokeCap.round;
    final path = Path();
    for (int i = 0; i <= 120; i++) {
      final x = size.width * i / 120;
      final y = size.height / 2 + (10 + 20 * (0.5 + 0.5 * (i % 17) / 17)) * (i.isEven ? 1 : -1) * (0.35 + 0.65 * (i % 9) / 9);
      if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
    }
    canvas.drawPath(path, p);
  }
  @override bool shouldRepaint(covariant WavePainter old) => old.color != color;
}
