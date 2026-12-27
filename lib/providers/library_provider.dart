import '../core/ui_strings.dart';
import '../services/media_importer.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/constants.dart';
import '../models/playlist.dart';
import '../models/song.dart';
import '../services/ai/ai_bridge.dart';
import '../core/formatters.dart';
import '../core/text_utils.dart';
import '../services/library_service.dart';
import '../services/library_database.dart';
import '../services/settings_service.dart';
import '../services/storage_service.dart';
import '../services/media_scanner.dart';
import '../services/cover_finder.dart';
import '../services/logos_web.dart';

/// Estado de la biblioteca: canciones, listas, filtros y búsqueda global.
class LibraryProvider extends ChangeNotifier {
  LibraryProvider({LibraryService? service}) : _service = service ?? LibraryService() {
    AiBridge.library = this;
  }

  final LibraryService _service;

  bool _loading = true;
  String? _importMessage;
  double _importProgress = 0;
  String _sqliteEstado = 'SQLite: iniciando';
  bool _sqliteListo = false;
  bool _scanning = false;
  String? _scanMessage;

  // Filtros de la búsqueda avanzada.
  String _query = '';
  Set<String>? _candidatosSqlite;
  int _generacionBusqueda = 0;
  String? _genreFilter;
  String? _artistFilter;
  int? _yearFrom;
  int? _yearTo;
  final Set<String> _tagFilters = <String>{};
  bool _favoritesOnly = false;

  LibraryService get service => _service;
  List<Song> get songs => _service.songs;
  List<Playlist> get playlists => _service.playlists;
  bool get isLoading => _loading;
  String? get importMessage => _importMessage;
  double get importProgress => _importProgress;
  bool get isScanning => _scanning;
  String? get scanMessage => _scanMessage;

  /// Estado del indice SQLite (para Diagnostico).
  String get sqliteEstado => _sqliteEstado;
  bool get sqliteListo => _sqliteListo;

  String get query => _query;
  String? get genreFilter => _genreFilter;
  String? get artistFilter => _artistFilter;
  int? get yearFrom => _yearFrom;
  int? get yearTo => _yearTo;
  Set<String> get tagFilters => _tagFilters;
  bool get favoritesOnly => _favoritesOnly;

  bool get hasActiveFilters =>
      (_genreFilter != null && _genreFilter!.isNotEmpty) ||
      (_artistFilter != null && _artistFilter!.isNotEmpty) ||
      _yearFrom != null ||
      _yearTo != null ||
      _tagFilters.isNotEmpty ||
      _favoritesOnly;

  // ------------------------------------------------------------------ ciclo

  Future<void>? _loadFuture;

  Future<void> init() async {
    _loadFuture ??= _load();
    await _loadFuture;
    await _prepararIndice();
  }

  Future<void> _prepararIndice() async {
    // Si el build es "sin SQLite" (--dart-define=BOTMP3_SQLITE=0) no se activa.
    if (!const bool.fromEnvironment('BOTMP3_SQLITE', defaultValue: true)) {
      _sqliteEstado = 'SQLite: desactivado en esta version';
      return;
    }
    final bool ok = await LibraryDatabase.iniciar();
    if (!ok) {
      _sqliteEstado = LibraryDatabase.estado;
      return;
    }
    await LibraryDatabase.sincronizar(_service.songs, _service.playlists);
    _sqliteEstado = LibraryDatabase.estado;
    _sqliteListo = LibraryDatabase.disponible;
    notifyListeners();
  }

  Future<void> _load() async {
    await _service.load();
    // Historial de reproducciones para el ranking por periodo.
    await _service.cargarHistorial();
    _loading = false;
    notifyListeners();
  }

  // ------------------------------------------------------- almacenamiento

  /// Bytes que ocupa la caché de la app.
  Future<int> cacheBytes() => StorageService.instance.cacheSize();

  /// Libera espacio sin perder nada:
  ///  1. mueve a almacenamiento permanente las canciones guardadas en la caché;
  ///  2. borra la caché regenerable (carátulas temporales, restos del selector).
  /// Devuelve los bytes liberados.
  Future<int> freeSpace() async {
    if (_scanning) return 0;
    _scanning = true;
    _scanMessage = UiStrings.loc.scanFreeingSpace;
    notifyListeners();
    try {
      await init();
      final StorageService storage = StorageService.instance;
      final String cacheRoot = (await storage.cacheRoot()).path;
      final String importedRoot = (await storage.importedDirectory()).path;

      // Índice de la música real del dispositivo (por título+artista y por archivo).
      final List<ScannedTrack> enDispositivo = await MediaScanner.queryAudio();
      final Map<String, List<ScannedTrack>> porCancion = <String, List<ScannedTrack>>{};
      final Map<String, ScannedTrack> porArchivo = <String, ScannedTrack>{};
      for (final ScannedTrack track in enDispositivo) {
        porCancion
            .putIfAbsent(_claveDispositivo(track.title, track.artist), () => <ScannedTrack>[])
            .add(track);
        if (track.path != null && track.path!.isNotEmpty) {
          porArchivo[_nombreArchivo(track.path!)] = track;
        }
      }

      final Map<String, String> reapuntadas = <String, String>{};
      int liberado = 0;
      int recuperadas = 0;

      for (final Song song in List<Song>.from(_service.songs)) {
        final bool enCache = song.path.startsWith(cacheRoot);
        final bool enImportadas = song.path.startsWith(importedRoot);
        if (!enCache && !enImportadas) continue;

        final File file = File(song.path);
        if (!file.existsSync()) continue;

        // 1) Si la canción también está en la música del dispositivo, se usa el
        //    archivo ORIGINAL y se borra nuestra copia (aquí está el ahorro real).
        final ScannedTrack? original = _buscarEnDispositivo(song, porCancion, porArchivo);
        if (original != null) {
          reapuntadas[song.id] = original.source;
          try {
            liberado += await file.length();
            recuperadas++;
            await file.delete();
          } catch (_) {}
          continue;
        }

        // 2) Si no está en el dispositivo, al menos sale de la caché.
        if (enCache) {
          final String estable = await storage
              .moveImportedFile(song.path, file.uri.pathSegments.last);
          if (estable != song.path) {
            reapuntadas[song.id] = estable;
          }
        }
      }

      if (reapuntadas.isNotEmpty) await _service.updatePaths(reapuntadas);

      // 3) Caché regenerable (nunca se toca lo que está en uso) + carátulas huérfanas.
      final Set<String> enUso = _service.songs.map((Song song) => song.path).toSet();
      liberado += await storage.clearRegenerableCache(protectedPaths: enUso);
      liberado += await _purgeOrphanCovers();

      _scanMessage = liberado > 0
          ? UiStrings.loc.freedSpace(Formatters.bytes(liberado)) +
              (recuperadas > 0 ? UiStrings.loc.copiesReplaced(recuperadas) : '')
          : UiStrings.loc.scanNothingToFree;
      return liberado;
    } catch (error) {
      debugPrint('No se pudo liberar espacio: $error');
      _scanMessage = UiStrings.loc.scanFreeFailed;
      return 0;
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  /// Clave para reconocer la misma canción entre la biblioteca y el dispositivo.
  static String _claveDispositivo(String title, String artist) =>
      '${title.toLowerCase().trim()}|${artist.toLowerCase().trim()}';

  static String _nombreArchivo(String path) {
    final String name = path.split(RegExp(r'[\\/]')).last;
    final int dot = name.lastIndexOf('.');
    return (dot > 0 ? name.substring(0, dot) : name).toLowerCase().trim();
  }

  /// Busca la canción original en la música del dispositivo.
  ScannedTrack? _buscarEnDispositivo(
    Song song,
    Map<String, List<ScannedTrack>> porCancion,
    Map<String, ScannedTrack> porArchivo,
  ) {
    final List<ScannedTrack>? candidatos =
        porCancion[_claveDispositivo(song.title, song.artist)];
    if (candidatos != null && candidatos.isNotEmpty) {
      if (candidatos.length == 1 || song.durationMs <= 0) return candidatos.first;
      for (final ScannedTrack track in candidatos) {
        if ((track.durationMs - song.durationMs).abs() <= 3000) return track;
      }
      return candidatos.first;
    }
    // Respaldo: mismo nombre de archivo (habitual al importar con el selector).
    return porArchivo[_nombreArchivo(song.path)];
  }

  /// Borra las carátulas que ya no pertenecen a ninguna canción.
  Future<int> _purgeOrphanCovers() async {
    int freed = 0;
    try {
      final Directory covers = await StorageService.instance.coversDirectory();
      final Set<String> used = _service.songs
          .map((Song song) => song.coverPath)
          .whereType<String>()
          .toSet();
      for (final FileSystemEntity entity in covers.listSync()) {
        if (entity is! File || used.contains(entity.path)) continue;
        try {
          final int size = await entity.length();
          await entity.delete();
          freed += size;
        } catch (_) {}
      }
    } catch (_) {}
    return freed;
  }

  // ------------------------------------------------------------ escaneo

  /// Escanea la música del dispositivo (MediaStore) y añade automáticamente
  /// las canciones nuevas. Devuelve cuántas se añadieron.
  Future<int> autoScan({bool force = false}) async {
    if (_scanning) return 0;
    _scanning = true;
    _scanMessage = UiStrings.loc.scanSearching;
    notifyListeners();
    try {
      await init();

        // Compatibilidad Android 13+: sin READ_MEDIA_AUDIO, MediaStore devuelve
        // cero pistas y parece que el telefono no tiene musica. Lo pedimos aqui,
        // al escanear, y avisamos con claridad si el usuario lo deniega.
        final bool permisoAudio = await MediaImporter.ensureAudioPermission();
        if (!permisoAudio) {
          _scanMessage = UiStrings.loc.scanNoPermission;
          return 0;
        }
        final bool incluirAudios =
          SettingsService.actual?.importMediaAudio ?? true;
      final List<ScannedTrack> tracks =
          await MediaScanner.queryAudio(includeNonMusic: incluirAudios);
      if (tracks.isEmpty) {
        _scanMessage = UiStrings.loc.scanNotFound;
        return 0;
      }
      final List<Song> found = tracks
          .map((ScannedTrack track) => track.toSong())
          .toList(growable: false);

      // No se duplican canciones que ya están en la biblioteca
      // (aunque apunten a una copia importada).
      final Set<String> conocidas = <String>{
        for (final Song song in _service.songs)
          _claveDispositivo(song.title, song.artist),
      };
      final List<Song> nuevas = found
          .where((Song song) =>
              !conocidas.contains(_claveDispositivo(song.title, song.artist)))
          .toList(growable: false);
      final List<Song> added = await _service.importScannedTracks(nuevas);
      _scanMessage = added.isEmpty
          ? UiStrings.loc.scanUpToDate(found.length)
          : UiStrings.loc.newSongsOf(added.length, found.length);
      if (added.isNotEmpty) {
        unawaited(buscarCaratulasFaltantes());
      }
      return added.length;
    } catch (error) {
      debugPrint('Error al escanear la biblioteca: $error');
      _scanMessage = UiStrings.loc.scanFailed;
      return 0;
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  bool _buscandoCaratulas = false;

  /// La carátula falta, o es de las antiguas: imagen del álbum guardada en la
  /// caché, que Android puede vaciar y que se repetía en toda una carpeta.
  static bool _necesitaCaratula(Song s) {
    final String? c = s.coverPath;
    return c == null || c.isEmpty || esCaratulaAntigua(c) || !File(c).existsSync();
  }

  /// Además de las de la caché, las que guardó la 1.9.141 de prueba (se
  /// reconocen por la hora del nombre): aún podían ser una foto de la carpeta.
  @visibleForTesting
  static bool esCaratulaAntigua(String ruta) {
    if (ruta.contains('/cache/albumart/')) return true;
    final String? hora = RegExp(r'cover_.*_(\d{13})\.jpg$').firstMatch(ruta)?.group(1);
    if (hora == null) return false;
    final int ms = int.parse(hora);
    return ms >= 1798340400000 && ms < 1798343057421;
  }

  /// ¿Sigue haciendo falta? El usuario puede haber puesto la suya mientras se
  /// buscaba: esa nunca se pisa.
  bool _sigueFaltando(String id) {
    final Song? s = _service.songById(id);
    return s != null && _necesitaCaratula(s);
  }

  /// Busca sola las carátulas que faltan: primero en el propio teléfono y, si
  /// está activado, en internet (iTunes/Deezer) exigiendo título y artista.
  /// Las que son el logo de una web de descargas se cambian solo si aparece la
  /// de verdad. En internet va de a [maximo] por vez. Devuelve cuántas puso.
  Future<int> buscarCaratulasFaltantes({int maximo = 120}) async {
    if (_buscandoCaratulas) return 0;
    _buscandoCaratulas = true;
    int puestas = 0;
    try {
      final SettingsService ajustes = await SettingsService.instance();
      puestas = await _caratulasDelTelefono(ajustes);
      if (puestas > 0) _scanMessage = UiStrings.loc.scanCovers(puestas);
      if (ajustes.autoCovers) puestas += await _caratulasDeInternet(ajustes, maximo);
    } catch (error) {
      debugPrint('No se pudieron buscar carátulas: $error');
    } finally {
      _buscandoCaratulas = false;
    }
    return puestas;
  }

  Future<int> _caratulasDelTelefono(SettingsService ajustes) async {
    final Set<String> sinImagen = ajustes.caratulasSinImagen;
    final List<Song> faltan = _service.songs
        .where((Song s) =>
            _necesitaCaratula(s) &&
            (!sinImagen.contains(s.id) || (s.coverPath ?? '').isNotEmpty))
        .toList(growable: false);
    if (faltan.isEmpty) return 0;

    int puestas = 0;
    final Map<String, String?> cambios = <String, String?>{};
    Future<void> aplicar() async {
      if (cambios.isEmpty) return;
      await _service.setCoversBulk(cambios);
      cambios.clear();
      notifyListeners();
    }

    for (final Song song in faltan) {
      final Uint8List? bytes;
      try {
        bytes = await MediaScanner.trackArt(song);
      } catch (_) {
        continue; // No se pudo leer: se reintenta en otra ocasión.
      }
      if (!_sigueFaltando(song.id)) continue;
      if (bytes != null) {
        cambios[song.id] = await StorageService.instance.saveCoverBytes(song.id, bytes);
        puestas++;
      } else {
        sinImagen.add(song.id);
        // La que tenía era de la carpeta, no suya: se quita.
        if ((song.coverPath ?? '').isNotEmpty) cambios[song.id] = null;
      }
      if (cambios.length >= 25) await aplicar();
    }
    await aplicar();
    await ajustes.setCaratulasSinImagen(sinImagen);
    return puestas;
  }

  static String _archivoDe(String ruta) => ruta.split(RegExp(r'[\\/]')).last;

  /// Canciones cuya carátula es el logo de una web. Cada archivo se mira una
  /// sola vez.
  Future<Set<String>> _archivosConLogo(SettingsService ajustes) async {
    final Set<String> enUso = <String>{
      for (final Song s in _service.songs)
        if ((s.coverPath ?? '').isNotEmpty) s.coverPath!,
    };
    final Set<String> nombres = enUso.map(_archivoDe).toSet();
    // Se olvidan los archivos que ya no usa nadie.
    final Set<String> revisadas = ajustes.caratulasRevisadas.intersection(nombres);
    final Set<String> logos = ajustes.caratulasLogo.intersection(nombres);
    final List<String> nuevas = enUso
        .where((String r) => !revisadas.contains(_archivoDe(r)))
        .toList(growable: false);
    if (nuevas.isEmpty) return logos;
    logos.addAll((await LogosWeb.buscarEn(nuevas)).map(_archivoDe));
    await ajustes.setCaratulasRevisadas(revisadas..addAll(nuevas.map(_archivoDe)), logos);
    return logos;
  }

  Future<int> _caratulasDeInternet(SettingsService ajustes, int maximo) async {
    final Set<String> sinExito = ajustes.caratulasSinExito;
    final Set<String> logos = await _archivosConLogo(ajustes);
    bool mejorable(Song s) =>
        _necesitaCaratula(s) || logos.contains(_archivoDe(s.coverPath ?? ''));
    final List<Song> faltan = _service.songs
        .where((Song s) =>
            !sinExito.contains(s.id) &&
            !s.artistaDesconocido &&
            !pareceAudioDeApp(s) &&
            mejorable(s))
        .toList()
      // Primero las recién añadidas, que son las que se ven arriba.
      ..sort((Song a, Song b) => b.addedAt.compareTo(a.addedAt));

    int puestas = 0;
    int sinRespuesta = 0;
    for (final Song song in faltan.take(maximo)) {
      final ({String titulo, String artista}) datos =
          CoverFinder.datosDeBusqueda(song.title, song.artist);
      if (datos.artista.isEmpty) continue;
      final ({Uint8List? bytes, String fuente, bool respondio}) r =
          await CoverFinder.buscar(datos.titulo, datos.artista, estricto: true);
      if (r.bytes != null) {
        sinRespuesta = 0;
        // El usuario puede haber puesto la suya mientras se buscaba.
        final Song? ahora = _service.songById(song.id);
        if (ahora != null && mejorable(ahora)) {
          final String ruta = await StorageService.instance.saveCoverBytes(song.id, r.bytes!);
          await _service.setCoversBulk(<String, String?>{song.id: ruta});
          notifyListeners();
          puestas++;
        }
      } else if (r.respondio) {
        // Se recuerda siempre: antes, si no aparecía ninguna de la tanda, se
        // repetían las mismas 40 en cada arranque y nunca se llegaba al resto.
        sinRespuesta = 0;
        sinExito.add(song.id);
        await ajustes.setCaratulasSinExito(sinExito);
      } else if (++sinRespuesta >= 3) {
        break; // Sin internet o límite de peticiones: se sigue otro día.
      }
      // iTunes admite unas 20 búsquedas por minuto.
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    return puestas;
  }

  /// Usa el indice SQLite para acotar los candidatos de la busqueda.
  Future<void> _buscarEnIndice(String consulta) async {
    final int generacion = ++_generacionBusqueda;
    if (!_sqliteListo || consulta.trim().length < 2) {
      if (_candidatosSqlite != null) {
        _candidatosSqlite = null;
        notifyListeners();
      }
      return;
    }
    final List<String>? ids = await LibraryDatabase.buscarIds(consulta);
    if (generacion != _generacionBusqueda) return;
    _candidatosSqlite = ids?.toSet();
    notifyListeners();
  }

  Timer? _timerReindexado;

  /// Cualquier cambio de la biblioteca programa un reindexado (con retardo).
  @override
  void notifyListeners() {
    _timerReindexado?.cancel();
    _timerReindexado = Timer(const Duration(milliseconds: 1500), () {
      _reindexarSqlite(); // reindexado programado
    });
    super.notifyListeners();
  }

  /// Reconstruye el indice SQLite cuando cambia la biblioteca.
  void _reindexarSqlite() {
    if (!_sqliteListo) return;
    unawaited(LibraryDatabase.sincronizar(_service.songs, _service.playlists));
  }

  // ------------------------------------------------------------ consultas

  /// Biblioteca con los filtros activos (género, artista, años, etiquetas,
  /// favoritas), SIN el texto del buscador. Antes el texto buscado se aplicaba
  /// aquí y Canciones, Álbumes, Artistas y Carpetas seguían mostrando y
  /// reproduciendo solo lo que se había buscado, sin ningún aviso.
  ///
  /// Sin tope: antes heredaba el límite de 200 resultados del buscador, así
  /// que con bibliotecas grandes Canciones, Aleatorio, Álbumes, Artistas y
  /// Carpetas solo veían 200 canciones.
  List<Song> get visibleSongs => _filtrar('', null, limite: 1 << 30);

  /// Resultados del buscador: el texto buscado más los filtros activos.
  List<Song> get searchResults => _filtrar(_query, _candidatosSqlite, limite: 200);

  List<Song> _filtrar(String consulta, Set<String>? candidatos, {required int limite}) {
    final List<Song> lista = _service.search(
      consulta,
      limit: limite,
      genre: _genreFilter,
      artist: _artistFilter,
      yearFrom: _yearFrom,
      yearTo: _yearTo,
      tags: _tagFilters.toList(),
      favoritesOnly: _favoritesOnly,
      candidatos: candidatos,
    );
    // Los audios de apps y las notas de voz solo se muestran si el usuario
    // activa la opción (así también desaparecen los ya importados antes).
    if (SettingsService.actual?.importMediaAudio ?? true) return lista;
    return lista
        .where((Song song) => !pareceAudioDeApp(song))
        .toList(growable: false);
  }

  List<Song> songsOf(Playlist playlist) => _service.songsOf(playlist);

  Song? songById(String id) => _service.songById(id);

  List<String> get artists => _service.artists;
  List<int> get years => _service.years;
  List<String> get allTags => _service.tags;
  /// Lista por id (usada por la pantalla de detalle).
  Playlist? playlistById(String id) => _service.playlistById(id);


  /// Canciones más escuchadas (para la pantalla de inicio).
  List<Song> get mostPlayed {
    final List<Song> ordered = List<Song>.from(_service.songs)
      ..sort((Song a, Song b) => b.playCount.compareTo(a.playCount));
    return ordered.where((Song song) => song.playCount > 0).take(20).toList();
  }

  List<Song> get recentlyAdded {
    final List<Song> ordered = List<Song>.from(_service.songs)
      ..sort((Song a, Song b) => b.addedAt.compareTo(a.addedAt));
    return ordered.take(20).toList();
  }

  // ------------------------------------------------------------------ acciones

  void setQuery(String value) {
    _query = value;
    _buscarEnIndice(value);
    notifyListeners();
  }

  void setGenreFilter(String? genre) {
    _genreFilter = genre;
    notifyListeners();
  }

  void setArtistFilter(String? artist) {
    _artistFilter = artist;
    notifyListeners();
  }

  void setYearRange(int? from, int? to) {
    _yearFrom = from;
    _yearTo = to;
    notifyListeners();
  }

  void toggleTagFilter(String tag) {
    if (_tagFilters.contains(tag)) {
      _tagFilters.remove(tag);
    } else {
      _tagFilters.add(tag);
    }
    notifyListeners();
  }

  void toggleFavoritesOnly() {
    _favoritesOnly = !_favoritesOnly;
    notifyListeners();
  }

  void clearFilters() {
    _query = '';
    _genreFilter = null;
    _artistFilter = null;
    _yearFrom = null;
    _yearTo = null;
    _tagFilters.clear();
    _favoritesOnly = false;
    notifyListeners();
  }

  Future<int> importPaths(List<String> paths) async {
    _importProgress = 0;
    _importMessage = 'Importando…';
    notifyListeners();

    final List<Song> added = await _service.importPaths(
      paths,
      onProgress: (int done, int total, String current) {
        _importProgress = total == 0 ? 0 : done / total;
        _importMessage = UiStrings.loc.importingProgress(done, total);
        notifyListeners();
      },
    );

    _importMessage = added.isEmpty
        ? UiStrings.loc.scanNoNewSongs
        : '${added.length} canción(es) importada(s)';
    _importProgress = 0;
    notifyListeners();
    return added.length;
  }

  /// Rellena el género de las canciones que no lo tengan usando una heurística
  /// LOCAL (nombre del género en el título o el álbum). Sin IA, sin claves y sin
  /// conexión: funciona siempre. Devuelve cuántas se etiquetaron.
  Future<int> completarGeneros() async {
    int cambiadas = 0;
    for (final Song song in List<Song>.from(_service.songs)) {
      if (song.genre.trim().isNotEmpty) continue;
      final String pista = '${song.album} ${song.title}'.toLowerCase();
      String? genero;
      for (final String g in GenreCatalog.all) {
        if (pista.contains(g.toLowerCase())) {
          genero = g;
          break;
        }
      }
      if (genero == null) continue;
      await _service.upsertSong(song.copyWith(genre: genero));
      cambiadas++;
    }
    if (cambiadas > 0) notifyListeners();
    return cambiadas;
  }
  Future<void> saveSong(Song song) async {
    await _service.upsertSong(song);
    notifyListeners();
  }

  Future<void> deleteSong(String id) async {
    await _service.deleteSong(id);
    notifyListeners();
  }

  Future<void> toggleFavorite(String id) async {
    await _service.toggleFavorite(id);
    notifyListeners();
  }

  /// Reinicia el ranking (contadores e historial).
  Future<void> resetPlayStats() async {
    await _service.resetPlayStats();
    notifyListeners();
  }

  /// Copia de seguridad interna (semanal, o forzada desde Ajustes).
  Future<bool> autoBackup({bool forzar = false}) async {
    final bool hecha = await _service.copiaAutomatica(forzar: forzar);
    notifyListeners();
    return hecha;
  }

  Future<DateTime?> ultimaCopia() => _service.ultimaCopia();

  /// Reproducciones de una cancion: registro + contador historico.
  int playCountFor(String id) => _service.playsSince(null)[id] ?? 0;

  Future<void> registerPlay(String id) async {
    await _service.registerPlay(id);
    notifyListeners();
  }

  Future<void> setCover(String songId, String coverPath) async {
    await _service.setCover(songId, coverPath);
    notifyListeners();
  }

  Future<Playlist> createPlaylist({
    required String name,
    String description = '',
    List<String> songIds = const <String>[],
    bool isAiGenerated = false,
    String? aiPrompt,
  }) async {
    final Playlist playlist = await _service.createPlaylist(
      name: name,
      description: description,
      songIds: songIds,
      isAiGenerated: isAiGenerated,
      aiPrompt: aiPrompt,
    );
    notifyListeners();
    return playlist;
  }

  Future<void> updatePlaylist(Playlist playlist) async {
    await _service.updatePlaylist(playlist);
    notifyListeners();
  }

  Future<void> deletePlaylist(String id) async {
    await _service.deletePlaylist(id);
    notifyListeners();
  }

  Future<void> addSongsToPlaylist(String playlistId, List<String> songIds) async {
    await _service.addSongsToPlaylist(playlistId, songIds);
    notifyListeners();
  }

  Future<void> removeSongFromPlaylist(String playlistId, String songId) async {
    await _service.removeSongFromPlaylist(playlistId, songId);
    notifyListeners();
  }

  Future<void> moveSongInPlaylist(String playlistId, int from, int to) async {
    await _service.moveSongInPlaylist(playlistId, from, to);
    notifyListeners();
  }

  String exportPlaylist(Playlist playlist) => _service.exportPlaylist(playlist);

  /// Respaldo completo de la biblioteca (canciones + listas) en JSON.
  String exportLibraryJson() => _service.exportLibraryJson();

  /// Restaura un respaldo. Devuelve cuántas canciones nuevas se añadieron.
  Future<int> importLibraryJson(String json) async {
    final int added = await _service.importLibraryJson(json);
    notifyListeners();
    return added;
  }

  /// Borra toda la biblioteca local (los archivos de audio no se tocan).
  Future<void> clearLibrary() async {
    for (final Song song in List<Song>.from(_service.songs)) {
      await _service.deleteSong(song.id);
    }
    for (final Playlist playlist in List<Playlist>.from(_service.playlists)) {
      await _service.deletePlaylist(playlist.id);
    }
    notifyListeners();
  }

  Future<Playlist?> importPlaylistJson(String json) async {
    final Playlist? playlist = await _service.importPlaylist(json);
    notifyListeners();
    return playlist;
  }

  void clearImportMessage() {
    _importMessage = null;
    notifyListeners();
  }

  /// Etiqueta legible con el resumen de la biblioteca (para la pantalla IA).
  String get summaryLabel {
    final int total = _service.songs.length;
    final int genres = _service.songs.map((Song s) => s.genre).toSet().length;
    return UiStrings.loc.libraryStatsLine(total, genres, _service.playlists.length);
  }

  /// Países/idiomas no aplican: se deja el catálogo listo para la IA.
  List<Map<String, dynamic>> aiCatalog({int limit = 80}) => _service.aiCatalog(limit: limit);

  @override
  void dispose() {
    _importMessage = null;
    super.dispose();
  }
}

/// Utilidad para mantener un temporizador simple de "debounce" en búsquedas.
class Debouncer {
  Debouncer({this.milliseconds = 250});

  final int milliseconds;
  Timer? _timer;

  void run(void Function() action) {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: milliseconds), action);
  }

  void dispose() => _timer?.cancel();
}
