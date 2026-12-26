import 'dart:convert';

import 'package:botmp3/core/constants.dart';
import 'package:botmp3/models/ai_models.dart';
import 'package:botmp3/services/ai/ai_client.dart';
import 'package:botmp3/services/ai/model_catalog_service.dart';
import 'package:botmp3/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _respuestaChat = '{"choices":[{"message":{"content":"ok"}}]}';
const String _respuestaClaude =
    '{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"ok"}]}';
const String _respuestaGemini =
    '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(AudioFormats.cacheModelos.clear);

  /// Captura la petición que saldría hacia el proveedor (sin red).
  Future<http.Request> peticion(
    AiProvider provider,
    String model, {
    bool json = false,
    required String respuesta,
  }) async {
    late http.Request enviada;
    final AiClient cliente = createAiClient(
      provider: provider,
      apiKey: 'clave-falsa',
      model: model,
      httpClient: MockClient((http.Request r) async {
        enviada = r;
        return http.Response(respuesta, 200);
      }),
    );
    expect(
      await cliente.complete(
        const <AiMessage>[AiMessage(role: 'user', content: 'Hola JSON')],
        json: json,
        maxTokens: 1000,
      ),
      'ok',
    );
    return enviada;
  }

  Map<String, dynamic> cuerpo(http.Request r) =>
      jsonDecode(r.body) as Map<String, dynamic>;

  group('peticiones', () {
    test('Claude actual: esfuerzo bajo, margen y sin temperature', () async {
      final Map<String, dynamic> b = cuerpo(await peticion(
          AiProvider.claude, 'claude-sonnet-5-6',
          respuesta: _respuestaClaude));
      expect(b.containsKey('temperature'), isFalse);
      expect(b['output_config'], <String, dynamic>{'effort': 'low'});
      expect(b['max_tokens'], 1000 + margenRazonamiento);
    });

    test('Claude anterior a 4.6 no recibe effort', () async {
      for (final String m in <String>['claude-haiku-4-5', 'claude-opus-4-20250514']) {
        final Map<String, dynamic> b =
            cuerpo(await peticion(AiProvider.claude, m, respuesta: _respuestaClaude));
        expect(b.containsKey('output_config'), isFalse, reason: m);
        expect(b['max_tokens'], 1000);
      }
    });

    test('Claude: un rechazo es un error, no una respuesta', () async {
      final AiClient cliente = createAiClient(
        provider: AiProvider.claude,
        apiKey: 'x',
        model: 'claude-sonnet-5-6',
        httpClient: MockClient((_) async => http.Response(
            '{"stop_reason":"refusal","content":[{"type":"text","text":"a medias"}]}', 200)),
      );
      expect(
        cliente.complete(const <AiMessage>[AiMessage(role: 'user', content: 'x')]),
        throwsA(isA<AiRequestException>()),
      );
    });

    test('OpenAI que razona: max_completion_tokens y sin temperature', () async {
      final Map<String, dynamic> b = cuerpo(await peticion(
          AiProvider.openai, 'gpt-6-luna',
          json: true, respuesta: _respuestaChat));
      expect(b.containsKey('max_tokens'), isFalse);
      expect(b.containsKey('temperature'), isFalse);
      expect(b['reasoning_effort'], 'low');
      expect(b['max_completion_tokens'], 1000 + margenRazonamiento);
      expect(b['response_format'], <String, dynamic>{'type': 'json_object'});
    });

    test('OpenAI GPT-4 conserva temperature y no recibe effort', () async {
      final Map<String, dynamic> b = cuerpo(await peticion(
          AiProvider.openai, 'gpt-4-turbo',
          respuesta: _respuestaChat));
      expect(b['temperature'], 0.7);
      expect(b.containsKey('reasoning_effort'), isFalse);
    });

    test('DeepSeek: piensa en el chat y no en las tareas JSON', () async {
      final Map<String, dynamic> chat = cuerpo(await peticion(
          AiProvider.deepseek, 'deepseek-flash',
          respuesta: _respuestaChat));
      expect(chat['thinking'], <String, dynamic>{'type': 'enabled'});
      expect(chat['max_tokens'], 1000 + margenRazonamiento);
      final Map<String, dynamic> tarea = cuerpo(await peticion(
          AiProvider.deepseek, 'deepseek-flash',
          json: true, respuesta: _respuestaChat));
      expect(tarea['thinking'], <String, dynamic>{'type': 'disabled'});
      expect(tarea.containsKey('reasoning_effort'), isFalse);
      expect(tarea['max_tokens'], 1000);
    });

    test('Gemini 3: thinkingLevel, sin temperature y clave fuera de la URL', () async {
      final http.Request r = await peticion(AiProvider.gemini, 'gemini-3.8-flash',
          respuesta: _respuestaGemini);
      final Map<String, dynamic> g =
          cuerpo(r)['generationConfig'] as Map<String, dynamic>;
      expect(g['thinkingConfig'], <String, dynamic>{'thinkingLevel': 'LOW'});
      expect(g.containsKey('temperature'), isFalse);
      expect(r.url.toString().contains('clave-falsa'), isFalse);
      expect(r.headers['x-goog-api-key'], 'clave-falsa');
    });

    test('Gemini 2.5 sigue con thinkingBudget', () async {
      final Map<String, dynamic> g = cuerpo(await peticion(
          AiProvider.gemini, 'gemini-2.5-flash-lite',
          respuesta: _respuestaGemini))['generationConfig'] as Map<String, dynamic>;
      expect(g['thinkingConfig'], <String, dynamic>{'thinkingBudget': 0});
    });
  });

  group('catálogo', () {
    final ModelCatalogService s = ModelCatalogService.instance;

    test('los sustitutos y los recomendados están vigentes', () {
      for (final AiProvider p in AiProvider.values) {
        for (final String m in p.recomendados) {
          expect(modelosRetirados.containsKey(m), isFalse, reason: m);
          expect(p.hintFor(m), isNotNull, reason: m);
          expect(s.limpiar(p, <String>[m]), <String>[m]);
        }
      }
      final Set<String> vigentes = <String>{
        for (final AiProvider p in AiProvider.values) ...p.recomendados,
      };
      expect(vigentes.containsAll(modelosRetirados.values), isTrue);
    });

    test('OpenAI: fuera retirados, pro, codex y copias con fecha', () {
      final List<String> r = s.ordenar(
        AiProvider.openai,
        s.limpiar(AiProvider.openai, <String>[
          'gpt-4o', 'gpt-5.5-pro', 'gpt-5.3-codex', 'gpt-6-luna-2026-09-01',
          'gpt-6.3-astra', 'gpt-6.2-sol', 'gpt-6-luna', 'gpt-image-2.6', 'babbage-002',
        ]),
      );
      expect(r, <String>['gpt-6-luna', 'gpt-6.2-sol', 'gpt-6.3-astra']);
    });

    test('el modelo por defecto es el recomendado aunque el catálogo traiga más', () {
      AudioFormats.cacheModelos['gemini'] = s.ordenar(AiProvider.gemini,
          <String>['gemini-helium', 'gemini-flash-latest', 'gemini-3.8-flash']);
      expect(AiProvider.gemini.defaultModel, 'gemini-3.8-flash');
      AudioFormats.cacheModelos['gemini'] = <String>['gemini-9-flash'];
      expect(AiProvider.gemini.defaultModel, 'gemini-9-flash');
    });

    test('solo Google se marca como gratis', () {
      expect(esModeloGratis(AiProvider.gemini, 'gemini-3.8-flash'), isTrue);
      expect(esModeloGratis(AiProvider.gemini, 'gemini-4-carbon'), isFalse);
      expect(esModeloGratis(AiProvider.claude, 'claude-haiku-5-5'), isFalse);
      expect(esModeloGratis(AiProvider.openai, 'gpt-5.4-mini'), isFalse);
    });

    test('un modelo retirado guardado pasa solo al nuevo', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'ai_model_claude': 'claude-sonnet-4-20250514',
        'ai_model_gemini': 'gemini-2.5-flash',
        'catalogo_modelos_v1': '{"claude":["claude-3-7-sonnet-20250219","claude-opus-5-6"]}',
      });
      final SettingsService ajustes = await SettingsService.instance();
      expect(ajustes.modelFor(AiProvider.claude), 'claude-sonnet-5-6');
      expect(ajustes.modelFor(AiProvider.gemini), 'gemini-3.5-flash-lite');
      await s.cargar();
      expect(AiProvider.claude.models, <String>['claude-opus-5-6']);
    });
  });
}
