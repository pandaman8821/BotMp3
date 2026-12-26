part of 'ai_client.dart';

/// Anthropic Claude vía Messages API.
class ClaudeClient extends AiClient {
  ClaudeClient({required super.apiKey, required super.model, super.httpClient});

  @override
  AiProvider get provider => AiProvider.claude;

  /// Desde la generación 4.6 el modelo piensa solo y se regula con `effort`.
  /// Los anteriores (Haiku 4.5…) rechazan ese parámetro.
  static bool admiteEsfuerzo(String model) {
    final RegExpMatch? m =
        RegExp(r'^claude-[a-z]+-(\d+)(?:-(\d{1,2}))?(?!\d)').firstMatch(model);
    if (m == null) return false;
    final int mayor = int.parse(m.group(1)!);
    final int menor = int.parse(m.group(2) ?? '0');
    return mayor >= 5 || (mayor == 4 && menor >= 6);
  }

  @override
  Future<String> complete(
    List<AiMessage> messages, {
    String? systemPrompt,
    bool json = false,
    double temperature = 0.7,
    int maxTokens = 1800,
  }) async {
    final List<Map<String, String>> payload = <Map<String, String>>[];
    for (final AiMessage message in messages) {
      payload.add(<String, String>{
        'role': message.role == 'assistant' ? 'assistant' : 'user',
        'content': json && message == messages.last
            ? '${message.content}\n\nResponde ÚNICAMENTE con JSON válido, sin markdown.'
            : message.content,
      });
    }

    final bool razona = admiteEsfuerzo(model);
    // `temperature` no se envía: los modelos actuales responden 400 si llega.
    final Map<String, dynamic> body = <String, dynamic>{
      'model': model,
      'max_tokens': razona ? maxTokens + margenRazonamiento : maxTokens,
      if (razona) 'output_config': <String, String>{'effort': 'low'},
      if (systemPrompt != null && systemPrompt.trim().isNotEmpty) 'system': systemPrompt,
      'messages': payload,
    };

    final Map<String, dynamic> response = await postJson(
      Uri.parse('https://api.anthropic.com/v1/messages'),
      body,
      headers: <String, String>{
        'x-api-key': apiKey,
        'anthropic-version': '2023-06-01',
      },
    );

    // Un rechazo llega con HTTP 200: no debe mostrarse como respuesta normal.
    if (response['stop_reason'] == 'refusal') {
      final dynamic detalles = response['stop_details'];
      final String motivo =
          detalles is Map ? (detalles['category'] ?? 'refusal').toString() : 'refusal';
      throw AiRequestException(UiStrings.loc.aiErrRejected('Claude', motivo));
    }

    final List<dynamic>? blocks = response['content'] as List<dynamic>?;
    final String text = (blocks ?? <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .where((Map<String, dynamic> block) => block['type'] == 'text')
        .map((Map<String, dynamic> block) => (block['text'] ?? '').toString())
        .join('\n')
        .trim();

    if (text.isEmpty) {
      throw AiRequestException(UiStrings.loc.aiErrEmpty('Claude'));
    }
    return text;
  }
}
