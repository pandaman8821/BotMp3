/// Limpieza de títulos y artistas que llegan sucios desde el archivo o
/// MediaStore: «All Stars - Quisqueya (Www.FlowHot.Net)», «SaveVid.Net_…»,
/// «2Pac, Pop Smoke - W… (By K3lmyDR)». Todo son funciones puras (testeables).
library;

/// Prefijos de webs descargadoras que se pegan al nombre del archivo.
final RegExp _prefijoDescargador = RegExp(
  r'^\s*(savevid\.net|savefrom\.net|y2mate(\.com)?|ytmp3(\.cc)?|mp3juices?(\.cc)?|'
  r'flvto(\.biz)?|onlymp3(\.to)?|snaptik(\.app)?|ssyoutube(\.com)?|tubidy(\.\w+)?|'
  r'x2download(\.com)?|loader\.to|notube(\.\w+)?)\s*[-_–:.]*\s*',
  caseSensitive: false,
);

/// Paréntesis o corchetes con una web («(Www.FlowHot.Net)», «[DominicanHipHop.Com]»)
/// o con un «By …» de quien subió el archivo.
final RegExp _bloqueDeWeb = RegExp(
  r'\s*[\[(\{]\s*(?:(?:https?://)?(?:www\.)?[\w-]+(?:\.[\w-]+)*\.(?:com|net|org|info|biz|co|me|io|cc|to|tv|do|es|mx|us|club|xyz|live|site|online|top|app)\b[^\])\}]*|by\s+[^\])\}]+|descargad[oa]\s+de\s+[^\])\}]+)[\])\}]\s*',
  caseSensitive: false,
);

/// Webs sueltas (sin paréntesis) al final o al principio: «… - Www.FlowHot.Net».
final RegExp _webSuelta = RegExp(
  r'(^|\s|[-_–|])(?:https?://)?www\.[\w-]+(?:\.[\w-]+)+\b|(^|\s|[-_–|])[\w-]+\.(?:com|net)\b(?=\s*$)',
  caseSensitive: false,
);

/// Separadores aceptados entre artista y título.
final RegExp _separador = RegExp(r'\s+[-–—]\s+');

/// Quita la basura de webs y descargadores de un título o artista.
String limpiarRuidoDeNombre(String texto) {
  String salida = texto.replaceAll('_', ' ');
  salida = salida.replaceFirst(_prefijoDescargador, '');
  // Se repite por si hay varios bloques («(By X) (Www.Y.Net)»).
  for (int i = 0; i < 3; i++) {
    final String antes = salida;
    salida = salida.replaceAll(_bloqueDeWeb, ' ');
    if (salida == antes) break;
  }
  salida = salida.replaceAllMapped(_webSuelta, (Match m) => m.group(1) ?? m.group(2) ?? '');
  // Separadores o paréntesis vacíos que quedaron colgando.
  salida = salida.replaceAll(RegExp(r'[\[(\{]\s*[\])\}]'), ' ');
  salida = salida.replaceAll(RegExp(r'\s+'), ' ').trim();
  salida = salida.replaceAll(RegExp(r'^[-–—|:.\s]+|[-–—|:\s]+$'), '').trim();
  return salida;
}

/// Si [titulo] trae «Artista - Título», lo separa. Devuelve null si no hay
/// separador o si alguno de los dos lados queda vacío o es solo un número.
(String artista, String titulo)? separarArtistaTitulo(String titulo) {
  final Match? m = _separador.firstMatch(titulo);
  if (m == null) return null;
  final String artista = titulo.substring(0, m.start).trim();
  final String resto = titulo.substring(m.end).trim();
  if (artista.isEmpty || resto.isEmpty) return null;
  // «01 - Canción»: es número de pista, no artista.
  if (RegExp(r'^\d{1,3}$').hasMatch(artista)) return null;
  // Un «artista» demasiado largo casi siempre es parte del título.
  if (artista.length > 60) return null;
  return (artista, resto);
}

/// Arregla el título y el artista de una canción: limpia la basura y, si el
/// artista es desconocido, lo saca del título cuando viene como
/// «Artista - Título». [esDesconocido] decide si el artista falta.
({String titulo, String artista}) arreglarNombreCancion(
  String titulo,
  String artista, {
  required bool Function(String) esDesconocido,
}) {
  String nuevoTitulo = limpiarRuidoDeNombre(titulo);
  if (nuevoTitulo.isEmpty) nuevoTitulo = titulo.trim();
  // Número de pista delante: «03 - Canción», «03. Canción».
  nuevoTitulo = nuevoTitulo.replaceFirst(RegExp(r'^\d{1,3}\s*[-.)]\s+'), '');
  String nuevoArtista = artista;
  if (esDesconocido(artista)) {
    final (String, String)? partes = separarArtistaTitulo(nuevoTitulo);
    if (partes != null) {
      nuevoArtista = partes.$1;
      nuevoTitulo = partes.$2;
    }
  } else {
    final String limpio = limpiarRuidoDeNombre(artista);
    if (limpio.isNotEmpty) nuevoArtista = limpio;
    // «Bad Bunny - Tití Me Preguntó» con artista «Bad Bunny»: sobra el prefijo.
    final (String, String)? partes = separarArtistaTitulo(nuevoTitulo);
    if (partes != null &&
        partes.$1.toLowerCase() == nuevoArtista.toLowerCase()) {
      nuevoTitulo = partes.$2;
    }
  }
  return (titulo: nuevoTitulo, artista: nuevoArtista);
}

/// Nombres de archivo que son audios generados o grabaciones, no música:
/// «fish-audio-20261201-173217», «AUD-20240101-WA0001», «Recording_2024…»,
/// «tts-…», «voice_…» o solo una fecha y hora.
final RegExp _audioGenerado = RegExp(
  r'^(fish[-_ ]?audio|tts|elevenlabs|voice|voz|audio|record(ing)?|rec|grabaci[oó]n|nota de voz|ptt|aud)[-_ ]?\d{6,}|'
  r'^[\w-]{0,20}?[-_ ]?\d{8}[-_ ]?\d{4,6}$|'
  r'^\d{8}[-_ ]?\d{4,6}$',
  caseSensitive: false,
);

/// ¿El título parece un audio generado o una grabación (no una canción)?
bool pareceAudioGenerado(String titulo) =>
    _audioGenerado.hasMatch(titulo.trim());
