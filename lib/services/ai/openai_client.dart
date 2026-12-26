part of 'ai_client.dart';

/// Cliente compatible con el formato OpenAI Chat Completions.
/// Lo usan tanto OpenAI como DeepSeek (mismo contrato de API).
class OpenAiCompatibleClient extends AiClient {
  OpenAiCompatibleClient({
    required super.apiKey,
    required super.model,
    required this.baseUrl,
    required this.providerKind,
    super.httpClient,
  });

  final String baseUrl;
  final AiProvider providerKind;

  @override
  AiProvider get provider => providerKind;

  /// GPT-5 en adelante y la serie «o» razonan antes de responder; GPT-4 y
  /// anteriores no.
  static bool razonaOpenAi(String model) {
    final String m = model.toLowerCase();
    if (RegExp(r'^o\d').hasMatch(m)) return true;
    final RegExpMatch? v = RegExp(r'^gpt-(\d+)').firstMatch(m);
    return v != null && int.parse(v.group(1)!) >= 5;
  }

  @override
  Future<String> complete(
    List<AiMessage> messages, {
    String? systemPrompt,
    bool json = false,
    double temperature = 0.7,
    int maxTokens = 1800,
  }) async {
    final List<Map<String, String>> payloadMessages = <Map<String, String>>[];
    if (systemPrompt != null && systemPrompt.trim().isNotEmpty) {
      payloadMessages.add(<String, String>{'role': 'system', 'content': systemPrompt});
    }
    for (final AiMessage message in messages) {
      payloadMessages.add(<String, String>{
        'role': message.role == 'assistant' ? 'assistant' : 'user',
        'content': message.content,
      });
    }

    final Map<String, dynamic> body = <String, dynamic>{
      'model': model,
      'messages': payloadMessages,
      if (json) 'response_format': <String, String>{'type': 'json_object'},
      ...(providerKind == AiProvider.deepseek
          ? _opcionesDeepSeek(json, temperature, maxTokens)
          : _opcionesOpenAi(temperature, maxTokens)),
    };

    final Map<String, dynamic> response = await postJson(
      Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/chat/completions'),
      body,
      headers: <String, String>{'Authorization': 'Bearer $apiKey'},
    );

    final List<dynamic>? choices = response['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) {
      throw AiRequestException(UiStrings.loc.aiErrNoReply(provider.label));
    }
    final Map<String, dynamic> first = choices.first as Map<String, dynamic>;
    final Map<String, dynamic>? message = first['message'] as Map<String, dynamic>?;
    final String content = (message?['content'] ?? '').toString().trim();
    if (content.isEmpty) {
      throw AiRequestException(UiStrings.loc.aiErrEmpty(provider.label));
    }
    return content;
  }

  /// Los modelos que razonan rechazan `max_tokens`, y `temperature` si no es
  /// la de serie. El límite incluye lo que gastan pensando.
  Map<String, dynamic> _opcionesOpenAi(double temperature, int maxTokens) {
    if (razonaOpenAi(model)) {
      return <String, dynamic>{
        'max_completion_tokens': maxTokens + margenRazonamiento,
        'reasoning_effort': 'low',
      };
    }
    return <String, dynamic>{
      'max_completion_tokens': maxTokens,
      'temperature': temperature,
    };
  }

  /// DeepSeek piensa por defecto. En las tareas con salida JSON (metadatos,
  /// listas, búsqueda, órdenes) se desactiva: responde antes, cuesta menos y
  /// no arriesga el formato. En conversación se deja, con esfuerzo bajo.
  Map<String, dynamic> _opcionesDeepSeek(bool json, double temperature, int maxTokens) {
    if (json) {
      return <String, dynamic>{
        'max_tokens': maxTokens,
        'temperature': temperature,
        'thinking': <String, String>{'type': 'disabled'},
      };
    }
    return <String, dynamic>{
      'max_tokens': maxTokens + margenRazonamiento,
      'thinking': <String, String>{'type': 'enabled'},
      'reasoning_effort': 'low',
    };
  }
}

/// OpenAI (familia GPT).
class OpenAiClient extends OpenAiCompatibleClient {
  OpenAiClient({required super.apiKey, required super.model, super.httpClient})
      : super(
          baseUrl: 'https://api.openai.com/v1',
          providerKind: AiProvider.openai,
        );
}

/// DeepSeek (`deepseek-flash` / `deepseek-v4-pro`).
class DeepSeekClient extends OpenAiCompatibleClient {
  DeepSeekClient({required super.apiKey, required super.model, super.httpClient})
      : super(
          baseUrl: 'https://api.deepseek.com',
          providerKind: AiProvider.deepseek,
        );
}
