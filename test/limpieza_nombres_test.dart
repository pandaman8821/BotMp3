import 'package:botmp3/core/limpieza_nombres.dart';
import 'package:botmp3/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

({String titulo, String artista}) arreglar(String t, String a) =>
    arreglarNombreCancion(t, a, esDesconocido: Song.esArtistaDesconocido);

void main() {
  test('separa Artista - Título cuando el artista es desconocido', () {
    final r = arreglar('All Stars - Quisqueya (Www.FlowHot.Net)', '<unknown>');
    expect(r.artista, 'All Stars');
    expect(r.titulo, 'Quisqueya');
  });

  test('varios artistas y bloque By', () {
    final r = arreglar('2Pac, Pop Smoke - Wonderful (By K3lmyDR)', 'Artista desconocido');
    expect(r.artista, '2Pac, Pop Smoke');
    expect(r.titulo, 'Wonderful');
  });

  test('quita webs .Com y prefijos de descargadores', () {
    expect(limpiarRuidoDeNombre('Tu Cuerpo (DominicanHipHop.Com)'), 'Tu Cuerpo');
    expect(limpiarRuidoDeNombre('SaveVid.Net_Mi Cancion'), 'Mi Cancion');
    expect(limpiarRuidoDeNombre('Tema - Www.FlowHot.Net'), 'Tema');
    // Álbumes que son solo una web quedan vacíos; los normales no cambian.
    expect(limpiarRuidoDeNombre('www.buscandomusica.com'), '');
    expect(limpiarRuidoDeNombre('Mixtape 2011 (Www.FlowHot.Net)'), 'Mixtape 2011');
    expect(limpiarRuidoDeNombre('No hay truco'), 'No hay truco');
  });

  test('no toca títulos normales ni números de pista como artista', () {
    expect(arreglar('Despacito', 'Luis Fonsi').titulo, 'Despacito');
    final r = arreglar('03 - Canción bonita', '<unknown>');
    expect(r.titulo, 'Canción bonita');
    expect(Song.esArtistaDesconocido(r.artista), isTrue);
    expect(arreglar('(Stand By Me)', 'Ben E. King').titulo, '(Stand By Me)');
  });

  test('quita el artista repetido al inicio del título', () {
    final r = arreglar('Bad Bunny - Tití Me Preguntó', 'Bad Bunny');
    expect(r.titulo, 'Tití Me Preguntó');
    expect(r.artista, 'Bad Bunny');
  });

  test('reconoce audios generados que no son música', () {
    expect(pareceAudioGenerado('fish-audio-20261201-173217'), isTrue);
    expect(pareceAudioGenerado('AUD-20240101-WA0001'), isTrue);
    expect(pareceAudioGenerado('20240101_123456'), isTrue);
    expect(pareceAudioGenerado('Quisqueya'), isFalse);
    expect(pareceAudioGenerado('1999'), isFalse);
  });
}
