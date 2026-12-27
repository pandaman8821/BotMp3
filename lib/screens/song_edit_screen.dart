import '../l10n/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/constants.dart';
import '../core/formatters.dart';
import '../models/song.dart';
import '../providers/library_provider.dart';
import '../providers/ai_provider.dart';
import '../services/media_scanner.dart';
import '../services/metadata_service.dart';
import '../services/storage_service.dart';
import '../widgets/cover_art.dart';
import '../widgets/dialogs.dart';
import 'cover_editor_screen.dart';

/// Edición de metadatos y etiquetas de una canción.
///
/// Todos los campos obligatorios están presentes: título, artista, álbum, año,
/// género (selector) y duración. Las etiquetas extra alimentan la búsqueda
/// avanzada y las recomendaciones de la IA.
class SongEditScreen extends StatefulWidget {
  const SongEditScreen({super.key, required this.songId});

  final String songId;

  @override
  State<SongEditScreen> createState() => _SongEditScreenState();
}

class _SongEditScreenState extends State<SongEditScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late TextEditingController _title;
  late TextEditingController _artist;
  late TextEditingController _album;
  late TextEditingController _year;
  late TextEditingController _tagInput;
  String _genre = 'Otro';
  late List<String> _tags;
  int _durationMs = 0;
  bool _durationLoading = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final Song? song = context.read<LibraryProvider>().songById(widget.songId);
    _title = TextEditingController(text: song?.title ?? '');
    _artist = TextEditingController(
        text: song == null || song.artistaDesconocido ? '' : song.artist);
    _album = TextEditingController(text: song?.album ?? '');
    _year = TextEditingController(text: (song?.year ?? 0) == 0 ? '' : '${song!.year}');
    _tagInput = TextEditingController();
    _genre = song?.genre ?? 'Otro';
    _tags = List<String>.from(song?.tags ?? <String>[]);
    _durationMs = song?.durationMs ?? 0;
  }

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _album.dispose();
    _year.dispose();
    _tagInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final LibraryProvider library = context.watch<LibraryProvider>();
    final Song? song = library.songById(widget.songId);

    if (song == null) {
      return Scaffold(body: Center(child: Text(AppLocalizations.of(context).songNotFound)));
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context).editMetadataTitle),
        actions: <Widget>[
          IconButton(
            tooltip: AppLocalizations.of(context).autofillAi,
            icon: const Icon(Icons.auto_awesome),
            onPressed: _saving ? null : () => _autocompletarConIa(song),
          ),
          IconButton(
            tooltip: AppLocalizations.of(context).menuRemoveFromLibrary,
            icon: const Icon(Icons.delete_outline),
            onPressed: _confirmDelete,
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: <Widget>[
            Row(
              children: <Widget>[
                CoverArt(path: song.coverPath, size: 96, borderRadius: 18),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => CoverEditorScreen(songId: song.id),
                          ),
                        ),
                        icon: const Icon(Icons.image_outlined),
                        label: Text(AppLocalizations.of(context).menuEditCover),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => _usarCaratulaDelAlbum(song),
                        icon: const Icon(Icons.album_outlined),
                        label: Text(AppLocalizations.of(context).albumCover),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${song.extension.toUpperCase()} · ${Formatters.bytes(song.fileSizeBytes)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            TextFormField(
              controller: _title,
              decoration: InputDecoration(labelText: AppLocalizations.of(context).titleStar),
              textCapitalization: TextCapitalization.sentences,
              validator: (String? value) =>
                  (value == null || value.trim().isEmpty) ? AppLocalizations.of(context).titleRequired : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _artist,
              decoration: InputDecoration(labelText: AppLocalizations.of(context).artistStar),
              textCapitalization: TextCapitalization.words,
              validator: (String? value) =>
                  (value == null || value.trim().isEmpty) ? AppLocalizations.of(context).artistRequired : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _album,
              decoration: InputDecoration(labelText: AppLocalizations.of(context).albumLabel),
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextFormField(
                    controller: _year,
                    decoration: InputDecoration(labelText: AppLocalizations.of(context).yearLabel),
                    keyboardType: TextInputType.number,
                    validator: (String? value) {
                      if (value == null || value.trim().isEmpty) return null;
                      final int? year = int.tryParse(value.trim());
                      if (year == null || year < 1900 || year > 2100) {
                        return AppLocalizations.of(context).invalidYear;
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: InputDecorator(
                    decoration: InputDecoration(labelText: AppLocalizations.of(context).durationStar),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            _durationLoading
                                ? 'Detectando…'
                                : Formatters.durationFromMs(_durationMs),
                          ),
                        ),
                        IconButton(
                          tooltip: AppLocalizations.of(context).detectDuration,
                          icon: const Icon(Icons.refresh, size: 18),
                          onPressed: _detectDuration,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(AppLocalizations.of(context).genreStar, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: GenreCatalog.all.map((String genre) {
                return ChoiceChip(
                  label: Text(genre),
                  selected: _genre == genre,
                  onSelected: (_) => setState(() => _genre = genre),
                );
              }).toList(),
            ),
            const SizedBox(height: 20),
            Text(AppLocalizations.of(context).tagsAdvanced, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _tagInput,
                    decoration: InputDecoration(
                        hintText: AppLocalizations.of(context).addTagHint,
                    ),
                    onSubmitted: (_) => _addTag(),
                  ),
                ),
                IconButton(onPressed: _addTag, icon: const Icon(Icons.add_circle)),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: <Widget>[
                ..._tags.map(
                  (String tag) => InputChip(
                    label: Text(tag),
                    onDeleted: () => setState(() => _tags.remove(tag)),
                  ),
                ),
                ...TagSuggestions.all
                    .where((String tag) => !_tags.contains(tag))
                    .take(10)
                    .map(
                      (String tag) => ActionChip(
                        label: Text(tag),
                        onPressed: () => setState(() => _tags.add(tag)),
                      ),
                    ),
              ],
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _saving ? null : () => _save(song),
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save),
              label: Text(AppLocalizations.of(context).saveChanges),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => _writeTagsToFile(song),
              icon: const Icon(Icons.tag),
              label: Text(AppLocalizations.of(context).writeTags),
            ),
            const SizedBox(height: 6),
            Text(
              AppLocalizations.of(context).songEditNote,
              style: const TextStyle(fontSize: 12, color: Color(0xFF9AA0B4)),
            ),
          ],
        ),
      ),
    );
  }

  void _addTag() {
    final String value = _tagInput.text.trim();
    if (value.isEmpty) return;
    setState(() {
      if (!_tags.contains(value)) _tags.add(value);
      _tagInput.clear();
    });
  }

  Future<void> _detectDuration() async {
    final Song? song = context.read<LibraryProvider>().songById(widget.songId);
    if (song == null) return;
    setState(() => _durationLoading = true);
    final int duration = await MetadataService().readDurationMs(song.path);
    if (!mounted) return;
    setState(() {
      _durationLoading = false;
      if (duration > 0) _durationMs = duration;
    });
  }

  /// Rellena el formulario con los datos corregidos por la IA (un solo toque).
  Future<void> _autocompletarConIa(Song song) async {
    final AiAssistantProvider ai = context.read<AiAssistantProvider>();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).askingAi)),
    );
    final Map<String, String>? sugerencia = await ai.suggestMetadata(song);
    if (!mounted) return;
    if (sugerencia == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).autofillFailed),
        ),
      );
      return;
    }
    setState(() {
      final String titulo = sugerencia['titulo'] ?? '';
      final String artista = sugerencia['artista'] ?? '';
      final String album = sugerencia['album'] ?? '';
      final String anio = sugerencia['anio'] ?? '';
      final String genero = sugerencia['genero'] ?? '';
      final String tags = sugerencia['tags'] ?? '';
      if (titulo.isNotEmpty) _title.text = titulo;
      if (artista.isNotEmpty) _artist.text = artista;
      if (album.isNotEmpty) _album.text = album;
      if (anio.isNotEmpty) {
        _year.text = RegExp(r'\d{4}').firstMatch(anio)?.group(0) ?? _year.text;
      }
      if (genero.isNotEmpty) _genre = GenreCatalog.normalize(genero);
      if (tags.isNotEmpty) {
        _tags = tags
            .split(RegExp(r'[,\s]+'))
            .where((String tag) => tag.isNotEmpty)
            .toSet()
            .toList();
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).dataFilled)),
    );
  }

  /// Aplica como carátula la imagen original del álbum del dispositivo.
  Future<void> _usarCaratulaDelAlbum(Song song) async {
    final LibraryProvider library = context.read<LibraryProvider>();
    Uint8List? bytes;
    try {
      bytes = await MediaScanner.trackArt(song);
    } catch (_) {}
    if (!mounted) return;
    if (bytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).noCoverOnDevice)),
      );
      return;
    }
    await library.setCover(
        song.id, await StorageService.instance.saveCoverBytes(song.id, bytes));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).albumCoverApplied)),
    );
  }

  Future<void> _save(Song song) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final LibraryProvider library = context.read<LibraryProvider>();

    final Song updated = song.copyWith(
      title: _title.text.trim(),
      artist: _artist.text.trim(),
      album: _album.text.trim(),
      year: int.tryParse(_year.text.trim()) ?? 0,
      genre: GenreCatalog.normalize(_genre),
      durationMs: _durationMs,
      tags: _tags,
    );

    await library.saveSong(updated);
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).metadataSaved)),
    );
  }

  Future<void> _writeTagsToFile(Song song) async {
    final Song updated = song.copyWith(
      title: _title.text.trim(),
      artist: _artist.text.trim(),
      album: _album.text.trim(),
      year: int.tryParse(_year.text.trim()) ?? 0,
      genre: GenreCatalog.normalize(_genre),
      tags: _tags,
    );
    final bool ok = await MetadataService().writeTags(updated);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? AppLocalizations.of(context).tagsWrittenToFile
              : AppLocalizations.of(context).tagsAppOnly,
        ),
      ),
    );
  }

  Future<void> _confirmDelete() async {
    final LibraryProvider library = context.read<LibraryProvider>();
    final bool confirmed = await AppDialogs.confirm(
      context,
      title: AppLocalizations.of(context).deleteSongTitle,
      message: AppLocalizations.of(context).songDeleteBody,
    );
    if (!confirmed) return;
    await library.deleteSong(widget.songId);
    if (mounted) Navigator.of(context).pop();
  }
}
