import 'package:botmp3/models/song.dart';
import 'package:botmp3/providers/library_provider.dart';
import 'package:botmp3/services/library_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Biblioteca falsa: busca por título, sin disco ni SQLite.
class _BibliotecaFalsa extends LibraryService {
  _BibliotecaFalsa(this.todas);

  final List<Song> todas;

  @override
  List<Song> search(
    String query, {
    String? genre,
    String? artist,
    int? yearFrom,
    int? yearTo,
    List<String> tags = const <String>[],
    bool favoritesOnly = false,
    int limit = 200,
    Set<String>? candidatos,
  }) {
    final String q = query.trim().toLowerCase();
    return todas
        .where((Song s) => q.isEmpty || s.title.toLowerCase().contains(q))
        .where((Song s) => genre == null || s.genre == genre)
        .take(limit)
        .toList();
  }
}

Song _cancion(int i, String titulo, String genero) => Song(
      id: 's$i',
      path: '/musica/$i.mp3',
      title: titulo,
      artist: 'Artista',
      album: '',
      year: 0,
      genre: genero,
      durationMs: 180000,
    );

void main() {
  final List<Song> todas = <Song>[
    _cancion(1, 'Rock del mar', 'Rock'),
    _cancion(2, 'Balada triste', 'Pop'),
    _cancion(3, 'Rock nocturno', 'Rock'),
    _cancion(4, 'Cumbia alegre', 'Cumbia'),
  ];

  test('Lo buscado solo filtra el buscador, no Canciones', () {
    final LibraryProvider biblioteca = LibraryProvider(service: _BibliotecaFalsa(todas));
    biblioteca.setQuery('rock');
    expect(biblioteca.searchResults.map((Song s) => s.id), <String>['s1', 's3']);
    // Canciones, álbumes, artistas y carpetas siguen viendo toda la biblioteca.
    expect(biblioteca.visibleSongs.length, 4);
  });

  test('Canciones muestra la biblioteca entera aunque pase de 200', () {
    final List<Song> grande = <Song>[
      for (int i = 0; i < 350; i++) _cancion(i, 'Tema $i', 'Pop'),
    ];
    final LibraryProvider biblioteca = LibraryProvider(service: _BibliotecaFalsa(grande));
    expect(biblioteca.visibleSongs.length, 350);
  });

  test('Los filtros elegidos (género) sí se aplican en las dos', () {
    final LibraryProvider biblioteca = LibraryProvider(service: _BibliotecaFalsa(todas));
    biblioteca.setGenreFilter('Rock');
    biblioteca.setQuery('nocturno');
    expect(biblioteca.searchResults.map((Song s) => s.id), <String>['s3']);
    expect(biblioteca.visibleSongs.map((Song s) => s.id), <String>['s1', 's3']);
  });
}
