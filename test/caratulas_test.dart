import 'package:botmp3/providers/library_provider.dart';
import 'package:botmp3/services/cover_finder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CaratulaCandidata c(String artista, String titulo) =>
      (titulo: titulo, artista: artista, url: '$artista/$titulo');
  List<String> elegidas(List<CaratulaCandidata> l, String t, String a, {bool estricto = true}) =>
      CoverFinder.ordenar(l, t, a, estricto: estricto)
          .map((CaratulaCandidata x) => x.titulo)
          .toList();

  test('no se pone la carátula de otra canción del mismo artista', () {
    // Respuestas reales de iTunes para estas canciones.
    expect(elegidas(<CaratulaCandidata>[c('El Batallon, T.Y.S, Big K & Big O', 'Apechao')],
        'Le Falta Flow', 'Big O'), isEmpty);
    expect(elegidas(<CaratulaCandidata>[c('Justin Timberlake', 'Rock Your Body'), c('Justin Timberlake', 'Señorita')],
        'Seniorita', 'Justin Timberlake'), <String>['Señorita']);
    expect(elegidas(<CaratulaCandidata>[c('Jan Blomqvist', 'Animal'), c('Big O', 'ANIMAL')],
        'ANIMAL', 'Big O'), <String>['ANIMAL']);
  });

  test('en el editor se proponen también las del mismo artista, la exacta primero', () {
    expect(elegidas(<CaratulaCandidata>[c('Big O', 'Otra'), c('Big O', 'Animal'), c('Ella Mai', 'Trip')],
        'Animal', 'Big O', estricto: false), <String>['Animal', 'Otra']);
  });

  test('sin artista la búsqueda automática no acepta nada', () {
    expect(elegidas(<CaratulaCandidata>[c('Big O', 'Animal')], 'Animal', ''), isEmpty);
  });

  test('título y artista cambiados de sitio', () {
    expect(elegidas(<CaratulaCandidata>[c('Lapiz Conciente', 'Planes Gigantes'), c('Lapiz Conciente', 'EL SISTEMA')],
        'Lapiz Conciente', 'EL SISTEMA'), <String>['EL SISTEMA']);
  });

  test('si el artista es la web de la descarga, se saca del título', () {
    expect(CoverFinder.datosDeBusqueda('Big O - Que Lindo Es', 'www.buscandosonido.com'),
        (titulo: 'Que Lindo Es', artista: 'Big O'));
    expect(CoverFinder.datosDeBusqueda('11.On Fire', 'Www.FlowHoT.NeT').artista, '');
    expect(CoverFinder.datosDeBusqueda('Animal', 'Big O'), (titulo: 'Animal', artista: 'Big O'));
  });

  test('tituloBase quita lo que no es el nombre', () {
    expect(CoverFinder.tituloBase('03.Big O - Cotorra Por H', 'Big O'), 'Cotorra Por H');
    expect(CoverFinder.tituloBase('Sobresaliendo (NUEVO 2026)', 'Alex B'), 'Sobresaliendo');
    expect(CoverFinder.tituloBase('Controlando feat. Big K', 'Big O'), 'Controlando');
    expect(CoverFinder.tituloBase('Realengo Video Oficial', 'Big O'), 'Realengo');
    expect(CoverFinder.tituloBase('(Intro)', 'Big O'), '(Intro)');
    expect(CoverFinder.tituloBase('24K Magic', 'Bruno Mars'), '24K Magic');
  });

  test('coincideTitulo', () {
    expect(CoverFinder.coincideTitulo('Canción Bonita', 'cancion bonita!'), isTrue);
    expect(CoverFinder.coincideTitulo('Animal', 'Animal I Have Become'), isFalse);
    expect(CoverFinder.coincideTitulo('Mi Historia 1', 'Mi Historia 2'), isFalse);
    expect(CoverFinder.coincideTitulo('Gasolina', 'Gasolinas'), isTrue);
    expect(CoverFinder.coincideTitulo('Trap', 'Trip'), isFalse);
  });

  test('coincideArtista', () {
    expect(CoverFinder.coincideArtista('Alex B Feat. Big O y Big K', 'Big O'), isTrue);
    expect(CoverFinder.coincideArtista('Romeo Santos', 'Romeo'), isTrue);
    expect(CoverFinder.coincideArtista('Big O', 'Big Sean'), isFalse);
    expect(CoverFinder.coincideArtista('Big O', ''), isFalse);
  });

  test('las carátulas de la caché se rehacen; las guardadas no se tocan', () {
    expect(LibraryProvider.esCaratulaAntigua('/data/user/0/com.botmp3.app/cache/albumart/12.jpg'), isTrue);
    expect(LibraryProvider.esCaratulaAntigua('/data/user/0/com.botmp3.app/app_flutter/covers/cover_ms_1_1790000000000.jpg'), isFalse);
    // Las de la 1.9.141 de prueba se rehacen una vez.
    expect(LibraryProvider.esCaratulaAntigua('/x/covers/cover_ms_1_1798341000000.jpg'), isTrue);
    expect(LibraryProvider.esCaratulaAntigua('/x/covers/cover_ms_1_1798440000000.jpg'), isFalse);
  });
}
