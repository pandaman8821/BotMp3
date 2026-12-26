part of 'ai_client.dart';

/// Google Gemini vía Generative Language API.
class GeminiClient extends AiClient {
  GeminiClient({required super.apiKey, required super.model, super.httpClient});

  @override
  AiProvider get provider => AiProvider.gemini;

  @override
  Future<String> complete(
    List<AiMessage> messages, {
    String? systemPrompt,
    bool json = false,
    double temperature = 0.7,
    int maxTokens = 1800,
  }) async {
    final List<Map<String, dynamic>> contents = <Map<String, dynamic>>[];
    for (final AiMessage message in messages) {
      contents.add(<String, dynamic>{
        'role': message.role == 'assistant' ? 'model' : 'user',
        'parts': <Map<String, String>>[
          <String, String>{'text': message.content},
        ],
      });
    }

    final Map<String, dynamic> body = <String, dynamic>{
      if (systemPrompt != null && systemPrompt.trim().isNotEmpty)
        'system_instruction': <String, dynamic>{
          'parts': <Map<String, String>>[
            <String, String>{'text': systemPrompt},
          ],
        },
      'contents': contents,
      'generationConfig': <String, dynamic>{
        if (json) 'responseMimeType': 'application/json',
        ..._opcionesModelo(temperature, maxTokens),
      },
    };

    final Uri uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
    );

    // La clave va en la cabecera: en la URL podía acabar a la vista dentro de
    // un mensaje de error de red.
    final Map<String, dynamic> response = await postJson(
      uri,
      body,
      headers: <String, String>{'x-goog-api-key': apiKey},
    );

    final List<dynamic>? candidates = response['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw AiRequestException(UiStrings.loc.aiErrNoReply('Gemini'));
    }
    final Map<String, dynamic> candidate = candidates.first as Map<String, dynamic>;
    final Map<String, dynamic>? content = candidate['content'] as Map<String, dynamic>?;
    final List<dynamic>? parts = content?['parts'] as List<dynamic>?;
    final String text = (parts ?? <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .where((Map<String, dynamic> part) => part['thought'] != true)
        .map((Map<String, dynamic> part) => (part['text'] ?? '').toString())
        .join('\n')
        .trim();

    if (text.isEmpty) {
      throw AiRequestException(UiStrings.loc.aiErrEmpty('Gemini'));
    }
    return text;
  }

  /// Gemini 3 en adelante se regula con `thinkingLevel` y pide no tocar la
  /// temperatura; los anteriores usan `thinkingBudget` y dan error con el otro.
  /// Lo que piensa el modelo cuenta dentro de `maxOutputTokens`.
  Map<String, dynamic> _opcionesModelo(double temperature, int maxTokens) {
    final String m = model.toLowerCase();
    final bool antiguo =
        !m.startsWith('gemini-') || RegExp(r'^gemini-[12]\.').hasMatch(m);
    if (antiguo) {
      return <String, dynamic>{
        'temperature': temperature,
        'maxOutputTokens': maxTokens,
        if (m.contains('2.5'))
          'thinkingConfig': <String, dynamic>{'thinkingBudget': 0},
      };
    }
    return <String, dynamic>{
      'maxOutputTokens': maxTokens + margenRazonamiento,
      'thinkingConfig': <String, dynamic>{
        // «MINIMAL» no lo admiten todos; los flash-lite sí.
        'thinkingLevel': m.contains('flash-lite') ? 'MINIMAL' : 'LOW',
      },
    };
  }
}
