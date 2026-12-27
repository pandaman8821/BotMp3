import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Reconoce los logos que las webs de descargas meten dentro de los archivos
/// en lugar de la carátula del disco.
///
/// Compara la imagen, no el nombre: muchas canciones bajadas de esas webs sí
/// traen su carátula de verdad y esas no se deben tocar.
class LogosWeb {
  const LogosWeb._();

  /// Bits (de 256) que pueden cambiar entre dos copias de la misma imagen
  /// (otro tamaño u otra compresión).
  static const int _tolerancia = 16;

  static const List<String> _conocidos = <String>[
    '9779133b153556fc66dc47fe069c06bc02bd02bd06bdce9d8c8d0c0cd800c001', // FlowHot (fuego)
    '20c5a2651249090b092378933175685140b041517321386371033da70e47823e', // BuscandoSonido (morado)
    '20cda2651249090b98c37873313569d162b1555173a3386371430ca70a47823a', // BuscandoSonido (navidad)
    '007e007e80500c0e0c2709e409660a840aa20b850f0c013e6558003f006e8072', // BuscandoSonido (blanco)
    '002500520000000c033c017e054e012e04df032f003f005e02fb116f00000000', // BuscandoSonido (azul)
    '000012023366007500ed033e015e012e009e033e086e004c2991058300000000', // BuscandoSonido (negro)
    '00000000000002080d08054c0e58015c07780618033000e0008062b57ad10000', // SinDema
    '0000002003e0060006200420042005e01d8030c03800280032b0060002000000', // MP3teca
    '28000d100d10138c0a9c1c5c195f11bc1bae1b0a06820600060004001f2b132b', // Sound Savvy
    '004001a8074c0e9e0c9e329c271827b0256031b80c28076804d8037801d80178', // Flow849 (gris)
    '01ce306030704078245c265515d72d972a17020f004100100020000000000000', // Flow849 (azul)
    '14e9000d8009011c133c033e033e017c817c815c817880b8823980b881100017', // FlowHot (H)
    '000c001a3038f838f518e988d60076d026c062706210221c180a1808180c1800', // o5wap
    '00000000000000000000033001b000e00030424908d300020000000000000000', // PlayThisSongLoud
    '028358c571d941fd098f09870a8d4b8d4cc509370c3701df01f918e17e811283', // LoMasRankiao (verde)
    '0c00280010601060302436683128b5a874a8d4a896b08090a300002080608000', // LoMasRankiao (blanco)
    '06000c801ce018200a200c800d001c801f801c000b600c400cc0068002800380', // LaLaTa
  ];

  /// Cuáles de estas imágenes son un logo. Corre en otro isolate: decodificar
  /// cientos de carátulas congelaría la interfaz.
  static Future<Set<String>> buscarEn(List<String> rutas) async =>
      (await compute(_logosEntre, rutas)).toSet();

  static List<String> _logosEntre(List<String> rutas) => <String>[
        for (final String ruta in rutas)
          if (_leer(ruta) case final Uint8List bytes when esLogo(bytes)) ruta,
      ];

  static Uint8List? _leer(String ruta) {
    try {
      return File(ruta).readAsBytesSync();
    } catch (_) {
      return null;
    }
  }

  static bool esLogo(Uint8List bytes) {
    final String? h = huella(bytes);
    return h != null && _conocidos.any((String c) => distancia(h, c) <= _tolerancia);
  }

  /// Huella de 256 bits (64 cifras hexadecimales): en una miniatura de 17×16,
  /// si cada punto es más claro que el de su derecha.
  @visibleForTesting
  static String? huella(Uint8List bytes) {
    final img.Image? original;
    try {
      original = img.decodeImage(bytes);
    } catch (_) {
      return null;
    }
    if (original == null) return null;
    final img.Image mini =
        img.copyResize(original, width: 17, height: 16, interpolation: img.Interpolation.average);
    final StringBuffer salida = StringBuffer();
    for (int y = 0; y < 16; y++) {
      for (int x = 0; x < 16; x += 4) {
        int cifra = 0;
        for (int k = 0; k < 4; k++) {
          final num a = mini.getPixel(x + k, y).luminance;
          final num b = mini.getPixel(x + k + 1, y).luminance;
          // El margen evita que el ruido de las zonas lisas cambie bits.
          cifra = cifra << 1 | (a > b + 3 ? 1 : 0);
        }
        salida.write(cifra.toRadixString(16));
      }
    }
    return salida.toString();
  }

  /// Bits distintos entre dos huellas.
  @visibleForTesting
  static int distancia(String a, String b) {
    int total = 0;
    for (int i = 0; i < a.length; i++) {
      int x = int.parse(a[i], radix: 16) ^ int.parse(b[i], radix: 16);
      while (x != 0) {
        total += x & 1;
        x >>= 1;
      }
    }
    return total;
  }
}
