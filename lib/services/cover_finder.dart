import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/text_utils.dart';

/// Un resultado de la búsqueda en internet.
typedef CaratulaCandidata = ({String titulo, String artista, String url});

/// Busca carátulas en internet cuando el archivo no trae ninguna.
///
/// Fuentes gratuitas y sin clave: iTunes Search (Apple) y Deezer.
/// Solo se envían título y artista; no se envía nada más.
class CoverFinder {
  const CoverFinder._();

  static const Map<String, String> _cabeceras = <String, String>{
    'User-Agent': 'BotMp3/1.9 (offline music player)',
    'Accept': 'application/json',
  };

  /// Busca la carátula de una canción.
  ///
  /// Con [estricto] solo vale si coinciden el título Y el artista (búsqueda
  /// automática). Sin él se prefiere la coincidencia exacta y, si no hay, la
  /// primera del mismo artista: es lo que se propone en el editor, donde el
  /// usuario la ve antes de guardarla.
  ///
  /// `respondio` es false si algún servicio no contestó (sin internet o límite
  /// de peticiones): entonces «no encontrada» no es definitivo.
  static Future<({Uint8List? bytes, String fuente, bool respondio})> buscar(
    String title,
    String artist, {
    bool estricto = false,
  }) async {
    final String consulta = '$artist ${tituloBase(title, artist)}'.trim();
    if (consulta.isEmpty) return (bytes: null, fuente: '', respondio: true);

    bool respondio = true;
    for (final (String fuente, Future<List<CaratulaCandidata>?> Function(String) pedir)
        in <(String, Future<List<CaratulaCandidata>?> Function(String))>[
      ('iTunes', _itunes),
      ('Deezer', _deezer),
    ]) {
      final List<CaratulaCandidata>? candidatas = await pedir(consulta);
      if (candidatas == null) {
        respondio = false;
        continue;
      }
      for (final CaratulaCandidata c
          in ordenar(candidatas, title, artist, estricto: estricto)) {
        final Uint8List? bytes = await _descargar(c.url);
        if (bytes != null) return (bytes: bytes, fuente: fuente, respondio: true);
        respondio = false;
      }
    }
    return (bytes: null, fuente: '', respondio: respondio);
  }

  static final RegExp _web =
      RegExp(r'^\W*(https?:|www\.)|\.(com|net|org|info|ru)\W*$', caseSensitive: false);

  /// Título y artista con los que buscar. Si el «artista» es la web de la
  /// descarga, se saca del título («Big O - Que Lindo Es»); si ahí tampoco
  /// está, queda vacío.
  static ({String titulo, String artista}) datosDeBusqueda(String title, String artist) {
    if (!_web.hasMatch(artist.trim())) return (titulo: title, artista: artist);
    final String t = title.trim().replaceFirst(RegExp(r'^\d{1,3}\s*[.\-_)]\s*'), '');
    final int guion = t.indexOf(' - ');
    if (guion <= 0) return (titulo: t, artista: '');
    return (titulo: t.substring(guion + 3).trim(), artista: t.substring(0, guion).trim());
  }

  /// Candidatas que valen para la canción, las mejores primero.
  @visibleForTesting
  static List<CaratulaCandidata> ordenar(
    List<CaratulaCandidata> candidatas,
    String title,
    String artist, {
    required bool estricto,
  }) {
    final bool sinArtista = artist.trim().isEmpty;
    final List<CaratulaCandidata> delArtista = candidatas
        .where((CaratulaCandidata c) => sinArtista || coincideArtista(artist, c.artista))
        .toList();
    final List<CaratulaCandidata> exactas = delArtista
        .where((CaratulaCandidata c) =>
            coincideTitulo(tituloBase(title, artist), tituloBase(c.titulo, c.artista)))
        .toList();
    if (estricto) {
      if (sinArtista) return <CaratulaCandidata>[];
      // Hay archivos con el título y el artista cambiados de sitio («EL
      // SISTEMA - Lapiz Conciente»): vale si coinciden los dos al revés.
      return <CaratulaCandidata>[
        ...exactas,
        ...candidatas.where((CaratulaCandidata c) =>
            !exactas.contains(c) &&
            coincideArtista(title, c.artista) &&
            coincideTitulo(tituloBase(artist, title), tituloBase(c.titulo, c.artista))),
      ];
    }
    return <CaratulaCandidata>[
      ...exactas,
      ...delArtista.where((CaratulaCandidata c) => !exactas.contains(c)),
    ];
  }

  /// Respuesta JSON del servicio, o null si no contestó bien.
  static Future<Map<dynamic, dynamic>?> _pedir(Uri uri) async {
    try {
      final http.Response r =
          await http.get(uri, headers: _cabeceras).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return null;
      final dynamic datos = jsonDecode(utf8.decode(r.bodyBytes));
      return datos is Map ? datos : null;
    } catch (_) {
      return null;
    }
  }

  static Future<List<CaratulaCandidata>?> _itunes(String consulta) async {
    final dynamic lista = (await _pedir(Uri.https('itunes.apple.com', '/search', <String, String>{
      'term': consulta,
      'media': 'music',
      'entity': 'song',
      'limit': '10',
    })))?['results'];
    if (lista is! List) return null;
    return <CaratulaCandidata>[
      for (final dynamic item in lista)
        if (item is Map && item['artworkUrl100'] != null)
          (
            titulo: '${item['trackName'] ?? ''}',
            artista: '${item['artistName'] ?? ''}',
            url: '${item['artworkUrl100']}'.replaceAll('100x100', '600x600'),
          ),
    ];
  }

  static Future<List<CaratulaCandidata>?> _deezer(String consulta) async {
    // Deezer avisa del límite de peticiones con un «error» y código 200.
    final dynamic lista = (await _pedir(Uri.https('api.deezer.com', '/search', <String, String>{
      'q': consulta,
      'limit': '10',
    })))?['data'];
    if (lista is! List) return null;
    return <CaratulaCandidata>[
      for (final dynamic item in lista)
        if (item is Map && item['artist'] is Map && item['album'] is Map)
          if ((item['album']['cover_big'] ?? item['album']['cover_xl']) != null)
            (
              titulo: '${item['title'] ?? ''}',
              artista: '${item['artist']['name'] ?? ''}',
              url: '${item['album']['cover_big'] ?? item['album']['cover_xl']}',
            ),
    ];
  }

  /// Texto comparable: minúsculas, sin acentos ni signos.
  static String _normal(String s) => claveAlfabetica(s)
      .replaceAll(RegExp(r"['’.]"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  /// Título sin lo que no forma parte del nombre: número de pista, «Artista - »,
  /// paréntesis, «feat. …» y coletillas como «video oficial».
  static String tituloBase(String titulo, String artista) {
    String t = titulo.trim().replaceFirst(RegExp(r'^\d{1,3}\s*[.\-_)]\s*'), '');
    final int guion = t.indexOf(' - ');
    if (guion > 0 && coincideArtista(artista, t.substring(0, guion))) {
      t = t.substring(guion + 3);
    }
    t = t
        .replaceAll(RegExp(r'\([^)]*\)?|\[[^\]]*\]?'), ' ')
        .replaceFirst(RegExp(r'\s(feat|ft|featuring)\b.*$', caseSensitive: false), '')
        .replaceAll(
          RegExp(r'\b(video|audio|videoclip)\s+(oficial|official)\b|\bofficial\s+(music\s+)?(video|audio)\b',
              caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // Si todo estaba entre paréntesis, vale el título tal cual.
    return t.isEmpty ? titulo.trim() : t;
  }

  /// ¿Es el mismo título? Tolera una letra de diferencia en títulos largos
  /// («Seniorita» y «Señorita»), pero nunca en los números («Parte 1» y «2»).
  static bool coincideTitulo(String a, String b) {
    final String x = _normal(a).replaceAll(' ', '');
    final String y = _normal(b).replaceAll(' ', '');
    if (x.isEmpty || y.isEmpty) return false;
    if (x == y) return true;
    final RegExp noDigito = RegExp(r'\D');
    if (x.replaceAll(noDigito, '') != y.replaceAll(noDigito, '')) return false;
    return x.length >= 8 && y.length >= 8 && _unaLetraDeDiferencia(x, y);
  }

  static bool _unaLetraDeDiferencia(String x, String y) {
    if ((x.length - y.length).abs() > 1) return false;
    int i = 0;
    while (i < x.length && i < y.length && x[i] == y[i]) {
      i++;
    }
    int j = 0;
    while (j < x.length - i && j < y.length - i && x[x.length - 1 - j] == y[y.length - 1 - j]) {
      j++;
    }
    return x.length - i - j <= 1 && y.length - i - j <= 1;
  }

  /// ¿Comparten algún artista? «Alex B feat. Big O» y «Big K & Big O» sí;
  /// «Big O» y «Big Sean» no.
  static bool coincideArtista(String esperado, String encontrado) {
    Set<String> nombres(String s) => <String>{
          _normal(s),
          for (final String n in s.split(RegExp(
              r'[,;&/+]|\s(?:feat|ft|featuring|con|with|and|y|x)\b\.?',
              caseSensitive: false)))
            _normal(n),
        }..remove('');
    bool igual(String a, String b) =>
        a == b ||
        (a.length >= 4 && ' $b '.contains(' $a ')) ||
        (b.length >= 4 && ' $a '.contains(' $b '));
    final Set<String> b = nombres(encontrado);
    return nombres(esperado).any((String x) => b.any((String y) => igual(x, y)));
  }

  static Future<Uint8List?> _descargar(String url) async {
    try {
      final http.Response r = await http
          .get(Uri.parse(url), headers: _cabeceras)
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200 || r.bodyBytes.length < 2048) return null;
      return r.bodyBytes;
    } catch (_) {
      return null;
    }
  }
}