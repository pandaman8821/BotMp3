import 'ui_strings.dart';
import 'package:flutter/material.dart';

/// Catálogo de géneros disponibles en el selector obligatorio de cada canción.
class GenreCatalog {
  const GenreCatalog._();

  static const List<String> all = <String>[
    'Rock',
    'Pop',
    'Hip-Hop',
    'Electronic',
    'Reggaetón',
    'K-pop',
    'Latin',
    'Cumbia',
    'Salsa',
    'Bachata',
    'Merengue',
    'Reggae',
    'Metal',
    'Punk',
    'Indie',
    'R&B',
    'Soul',
    'Jazz',
    'Blues',
    'Clásica',
    'Folk',
    'Folklore',
    'Trap',
    'Rap',
    'Country',
    'Funk',
    'Disco',
    'House',
    'Techno',
    'Lo-fi',
    'Instrumental',
    'Bolero',
    'Balada',
    'Vallenato',
    'Cuarteto',
    'Chicha',
    'Podcast',
    'Otro',
  ];

  static String normalize(String? genre) {
    if (genre == null || genre.trim().isEmpty) return 'Otro';
    final String needle = genre.trim().toLowerCase();
    for (final String option in all) {
      if (option.toLowerCase() == needle) return option;
    }
    return genre.trim();
  }
}

/// Formatos de audio soportados por el reproductor local.
class AudioFormats {
  const AudioFormats._();

  /// Modelos descargados de la API de cada proveedor (sustituyen a la lista fija).
  static final Map<String, List<String>> cacheModelos = <String, List<String>>{};

  static const List<String> supported = <String>[
    'mp3',
    'mp2',
    'amr',
    'awb',
    'mka',
    'mp4',
    '3gp',
    'ac3',
    'eac3',
    'dts',
    'm4a',
    'm4b',
    'aac',
    'ogg',
    'oga',
    'opus',
    'flac',
    'wav',
    'aif',
    'aiff',
  ];

  static bool isSupported(String path) {
    final int dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return false;
    return supported.contains(path.substring(dot + 1).toLowerCase());
  }

  static String extensionOf(String path) {
    final int dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
  }
}

/// Proveedores de IA soportados por el agente musical.
enum AiProvider { gemini, openai, deepseek, claude }

extension AiProviderInfo on AiProvider {
  String get id => name;

  /// Nombre comercial que se muestra en la interfaz.
  String get label {
    switch (this) {
      case AiProvider.openai:
        return 'OpenAI';
      case AiProvider.deepseek:
        return 'DeepSeek';
      case AiProvider.gemini:
        return 'Google Gemini';
      case AiProvider.claude:
        return 'Anthropic Claude';
    }
  }

  /// Modelos que ofrece el selector: el catálogo real descargado de la API si
  /// ya se tiene; si no, los [recomendados].
  List<String> get models {
    final List<String>? enCache = AudioFormats.cacheModelos[name];
    if (enCache != null && enCache.isNotEmpty) return enCache;
    return recomendados;
  }

  /// Lista fija revisada el 2026-12-26 en la documentación oficial de cada
  /// proveedor. El primero es el que se usa por defecto.
  List<String> get recomendados {
    switch (this) {
      case AiProvider.openai:
        return const <String>['gpt-6-luna', 'gpt-6.1-terra', 'gpt-6.2-sol'];
      case AiProvider.deepseek:
        return const <String>['deepseek-flash', 'deepseek-v4-pro'];
      case AiProvider.gemini:
        // Todos entran en el plan gratuito de Google.
        return const <String>[
          'gemini-3.8-flash',
          'gemini-3.6-flash',
          'gemini-3.5-flash-lite',
          'gemini-3.1-flash-lite',
        ];
      case AiProvider.claude:
        return const <String>[
          'claude-sonnet-5-6',
          'claude-haiku-5-5',
          'claude-opus-5-6',
        ];
    }
  }

  /// El primer recomendado que siga existiendo en el catálogo descargado.
  String get defaultModel {
    final List<String> disponibles = models;
    return recomendados.firstWhere(
      disponibles.contains,
      orElse: () => disponibles.first,
    );
  }

  /// Pista corta sobre un modelo concreto (se muestra bajo el selector).
  String? hintFor(String model) {
    switch (model) {
      case 'deepseek-flash':
        return UiStrings.loc.aiHintRecommended;
      case 'deepseek-v4-pro':
        return UiStrings.loc.aiHintDsPro;
      case 'gpt-6-luna':
        return UiStrings.loc.aiHintVeryFast;
      case 'gpt-6.1-terra':
        return UiStrings.loc.aiHintBalanced;
      case 'gpt-6.2-sol':
      case 'claude-opus-5-6':
      case 'gemini-4-carbon':
      case 'gemini-4-neon':
      case 'gemini-3.1-pro-preview':
        return UiStrings.loc.aiHintO1;
      case 'gemini-3.8-flash':
        return UiStrings.loc.aiHintGeminiNew;
      case 'gemini-3.6-flash':
        return UiStrings.loc.aiHintGoogleFree;
      case 'gemini-3.5-flash-lite':
      case 'gemini-3.1-flash-lite':
        return UiStrings.loc.aiHintGeminiLite;
      case 'claude-haiku-5-5':
        return UiStrings.loc.aiHintClaudeFast;
      case 'claude-sonnet-5-6':
        return UiStrings.loc.aiHintClaudeBalanced;
      case 'claude-fable-5-2':
        return UiStrings.loc.aiHintClaudeOpus;
    }
    return null;
  }

  /// Dónde obtener la API key (se muestra en Ajustes).
  String get keysUrl {
    switch (this) {
      case AiProvider.openai:
        return 'https://platform.openai.com/api-keys';
      case AiProvider.deepseek:
        return 'https://platform.deepseek.com/api_keys';
      case AiProvider.gemini:
        return 'https://aistudio.google.com/app/apikey';
      case AiProvider.claude:
        return 'https://console.anthropic.com/settings/keys';
    }
  }

  String get hint {
    switch (this) {
      case AiProvider.openai:
        return 'sk-...';
      case AiProvider.deepseek:
        return 'sk-...';
      case AiProvider.gemini:
        return 'AIza...';
      case AiProvider.claude:
        return 'sk-ant-...';
    }
  }

  IconData get icon {
    switch (this) {
      case AiProvider.openai:
        return Icons.auto_awesome;
      case AiProvider.deepseek:
        return Icons.psychology;
      case AiProvider.gemini:
        return Icons.diamond_outlined;
      case AiProvider.claude:
        return Icons.bolt;
    }
  }
}

/// Etiquetas rápidas sugeridas al editar una canción (búsqueda avanzada).
class TagSuggestions {
  const TagSuggestions._();

  static const List<String> all = <String>[
    'favorita',
    'fiesta',
    'trabajo',
    'estudio',
    'entrenamiento',
    'relajante',
    'triste',
    'alegre',
    'romántica',
    'verano',
    'invierno',
    'navidad',
    'viaje',
    'noche',
    'mañana',
    'chill',
    'energía',
    'clásico',
    'nuevo',
    'bolivia',
    'latino',
    'en vivo',
  ];
}

/// Novedades de cada compilación (se muestran en «Acerca de»).
class AppChangelog {
  const AppChangelog._();

  static const Map<int, String> novedades = <int, String>{
    14: '«Acerca de» muestra la versión real del APK y sus novedades, con las últimas correcciones.',
    13: 'Controles del bloqueo corregidos y pantalla de Diagnóstico de reproducción.',
    12: 'Pestaña IA arreglada (Tendencias como chip en las acciones).',
    11: 'Ranking de lo más escuchado y tendencias con aviso diario.',
    10: 'Siguiente y anterior en la pantalla de bloqueo.',
    9: 'Modelos de IA al día (deepseek-flash / deepseek-v4-pro).',
    8: 'Notificación de reproducción con controles en el bloqueo.',
    7: 'Transición visible en todas las pestañas.',
    6: 'Tocar una canción la reproduce al instante.',
    5: 'Efecto cristal (Liquid Glass) en barras y paneles.',
    4: 'Icono nuevo y gestión de espacio en caché.',
  };

  static String? forCode(int code) => novedades[code];
}

/// Claves de almacenamiento local.
class StorageKeys {
  const StorageKeys._();

  static const String library = 'botmp3_library_v1.json';

    /// Copia de seguridad interna (semanal) y su marca de fecha.
    static const String backupFile = 'botmp3_backup_v1.json';
    static const String backupFecha = 'botmp3_backup_fecha_v1.json';
  static const String settings = 'botmp3_settings_v1.json';
  static const String aiChat = 'botmp3_ai_chat_v1.json';
  static const String trendsFile = 'botmp3_trends_v1.json';
  static const String playLogFile = 'botmp3_playlog_v1.json';
  static const String importedDir = 'imported';
  static const String coversDir = 'covers';
}

/// ¿Este modelo del proveedor entra en el plan gratuito?
///
/// Solo Google ofrece uno en su API. Antes también se marcaban como «Gratis»
/// modelos baratos, pero de pago, de OpenAI, DeepSeek y Claude.
bool esModeloGratis(AiProvider provider, String modelo) {
  if (provider != AiProvider.gemini) return false;
  final String m = modelo.toLowerCase();
  return m.contains('flash') || m.contains('helium') || m.contains('hydrogen');
}

/// Modelos retirados (o con fecha de cierre) → sustituto vigente.
///
/// Quien tenga guardado uno de estos pasa solo al nuevo, y el selector deja de
/// ofrecerlos. Fuente: páginas de «deprecations» de cada proveedor, 2026-12-26.
const Map<String, String> modelosRetirados = <String, String>{
  // DeepSeek
  'deepseek-chat': 'deepseek-flash',
  'deepseek-v4-flash': 'deepseek-flash',
  'deepseek-reasoner': 'deepseek-v4-pro',
  // OpenAI (GPT-4o y 4.1 cierran el 2027-01-14)
  'gpt-4o': 'gpt-6-luna',
  'gpt-4o-mini': 'gpt-6-luna',
  'gpt-4.1': 'gpt-6-luna',
  'gpt-4.1-mini': 'gpt-6-luna',
  'gpt-4.1-nano': 'gpt-6-luna',
  'gpt-5-nano': 'gpt-6-luna',
  'gpt-5.4-nano': 'gpt-6-luna',
  'gpt-5-mini': 'gpt-6.1-terra',
  'o1-mini': 'gpt-6.1-terra',
  'o3-mini': 'gpt-6.1-terra',
  'o4-mini': 'gpt-6.1-terra',
  'gpt-5': 'gpt-6.2-sol',
  'gpt-5.1': 'gpt-6.2-sol',
  'o1': 'gpt-6.2-sol',
  'o3': 'gpt-6.2-sol',
  // Gemini
  'gemini-2.0-flash-lite': 'gemini-3.1-flash-lite',
  'gemini-2.0-flash': 'gemini-3.6-flash',
  'gemini-2.5-flash': 'gemini-3.5-flash-lite',
  'gemini-2.5-pro': 'gemini-3.8-flash',
  'gemini-3.5-flash': 'gemini-3.6-flash',
  'gemini-3.7-flash': 'gemini-3.8-flash',
  // Claude
  'claude-3-haiku-20240307': 'claude-haiku-5-5',
  'claude-3-5-haiku-20241022': 'claude-haiku-5-5',
  'claude-3-5-haiku-latest': 'claude-haiku-5-5',
  'claude-3-5-sonnet-latest': 'claude-sonnet-5-6',
  'claude-3-7-sonnet-20250219': 'claude-sonnet-5-6',
  'claude-3-7-sonnet-latest': 'claude-sonnet-5-6',
  'claude-sonnet-4-20250514': 'claude-sonnet-5-6',
  'claude-3-opus-latest': 'claude-opus-5-6',
  'claude-opus-4-20250514': 'claude-opus-5-6',
};
