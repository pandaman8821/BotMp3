import 'package:botmp3/services/logos_web.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  img.Image degradado(int lado, {bool alReves = false}) {
    final img.Image i = img.Image(width: lado, height: lado);
    for (final img.Pixel p in i) {
      final int v = (p.x * 255 / lado).round();
      final int c = alReves ? 255 - v : v;
      p.setRgb(c, c, c);
    }
    return i;
  }

  test('la huella aguanta otro tamaño y otra compresión', () {
    final String a = LogosWeb.huella(img.encodePng(degradado(600, alReves: true)))!;
    final String b = LogosWeb.huella(img.encodeJpg(degradado(240, alReves: true), quality: 70))!;
    expect(a.length, 64);
    expect(LogosWeb.distancia(a, b), lessThanOrEqualTo(16));
    expect(LogosWeb.distancia(a, LogosWeb.huella(img.encodePng(degradado(600)))!), greaterThan(200));
  });

  test('una imagen lisa o dañada no es un logo', () {
    expect(LogosWeb.esLogo(img.encodePng(img.Image(width: 100, height: 100))), isFalse);
    expect(LogosWeb.esLogo(Uint8List.fromList(<int>[1, 2, 3])), isFalse);
  });
}
