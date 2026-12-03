import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// A service the AI chat reader can talk to. Each has its own stored API key
/// and one fixed model: the provider's mid-priced general model.
enum LlmProvider {
  /// OpenAI's Chat Completions API.
  openai(
    key: 'openai',
    label: 'OpenAI',
    model: 'gpt-6.2-sol',
    apiKeyPreference: 'openai_api_key',
    endpoint: 'https://api.openai.com/v1/chat/completions',
  ),

  /// Anthropic's Messages API.
  anthropic(
    key: 'anthropic',
    label: 'Anthropic',
    model: 'claude-sonnet-5-5',
    apiKeyPreference: 'anthropic_api_key',
    endpoint: 'https://api.anthropic.com/v1/messages',
  );

  const LlmProvider({
    required this.key,
    required this.label,
    required this.model,
    required this.apiKeyPreference,
    required this.endpoint,
  });

  /// The value stored in preferences for this provider.
  final String key;

  /// The provider's name. A brand name, so it is not localised.
  final String label;

  /// The model requests are sent to.
  final String model;

  /// The preference the API key is stored under. OpenAI's is the key the
  /// reader has always used, so a key saved by an older version still works.
  final String apiKeyPreference;

  /// Where chat requests are sent.
  final String endpoint;

  /// The provider for a stored [key]. Anything unknown, including nothing
  /// stored yet, is OpenAI, which was the only provider before there was a
  /// choice.
  static LlmProvider fromKey(String? key) {
    for (final LlmProvider provider in values) {
      if (provider.key == key) {
        return provider;
      }
    }
    return LlmProvider.openai;
  }
}

/// Why a chat request produced no reply.
enum LlmFailure {
  /// The service rejected the API key.
  unauthorized,

  /// The service is rate limiting, out of quota or overloaded.
  busy,

  /// The model or a safety filter declined to answer.
  refused,

  /// The request went through but the reply had no text.
  empty,

  /// Nothing arrived from the service for too long.
  timeout,

  /// The connection failed or ended before the reply was complete.
  network,

  /// Any other error. [LlmException.message] has the service's explanation
  /// if it gave one.
  other,
}

/// A failed chat request.
class LlmException implements Exception {
  /// Describe a failure, with the service's own message if it sent one.
  const LlmException(this.failure, [this.message]);

  /// What kind of failure this is.
  final LlmFailure failure;

  /// The explanation the service gave, if any.
  final String? message;

  @override
  String toString() => 'LlmException(${failure.name}, $message)';
}

/// Sends a chat history to an [LlmProvider] and streams back the reply text.
class LlmChat {
  LlmChat._();

  /// The upper bound on a reply. Both models think before they answer and
  /// the thinking counts towards the bound, so it is far above the length of
  /// a chat reply.
  static const int maxOutputTokens = 16000;

  /// The Anthropic API version the request and stream shapes here follow.
  static const String anthropicVersion = '2026-10-21';

  /// The beta that lets Anthropic retry a declined request on another of
  /// its models within the same call.
  static const String anthropicFallbackBeta = 'server-side-fallback-2026-07-01';

  /// Make a stored history acceptable to both services: no empty messages,
  /// a user message first, and no two messages in a row from the same side.
  static List<Map<String, String>> normaliseMessages(
    List<Map<String, String>> messages,
  ) {
    final List<Map<String, String>> result = [];
    for (final Map<String, String> message in messages) {
      final String role = message['role'] == 'assistant' ? 'assistant' : 'user';
      final String content = (message['content'] ?? '').trim();
      if (content.isEmpty) {
        continue;
      }
      if (result.isEmpty && role == 'assistant') {
        continue;
      }
      if (result.isNotEmpty && result.last['role'] == role) {
        result.last['content'] = '${result.last['content']}\n\n$content';
        continue;
      }
      result.add({'role': role, 'content': content});
    }
    return result;
  }

  /// The request headers. [extras] adds what the service can do without and
  /// what a retry after a rejected request leaves out.
  static Map<String, String> headers({
    required LlmProvider provider,
    required String apiKey,
    bool extras = true,
  }) {
    switch (provider) {
      case LlmProvider.openai:
        return {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        };
      case LlmProvider.anthropic:
        return {
          'Content-Type': 'application/json',
          'x-api-key': apiKey,
          'anthropic-version': anthropicVersion,
          if (extras) 'anthropic-beta': anthropicFallbackBeta,
        };
    }
  }

  /// The request body. Neither request sets a sampling parameter: both
  /// models reject or ignore them.
  static Map<String, Object?> body({
    required LlmProvider provider,
    required List<Map<String, String>> messages,
    bool extras = true,
  }) {
    switch (provider) {
      case LlmProvider.openai:
        return {
          'model': provider.model,
          'messages': messages,
          'stream': true,
          'max_completion_tokens': maxOutputTokens,
          if (extras) 'reasoning_effort': 'low',
        };
      case LlmProvider.anthropic:
        return {
          'model': provider.model,
          'max_tokens': maxOutputTokens,
          'stream': true,
          'output_config': {'effort': 'low'},
          if (extras) 'fallbacks': 'default',
          'messages': messages,
        };
    }
  }

  /// Turn an error response into a failure.
  static LlmException errorFromResponse(int statusCode, String body) {
    String? type;
    String? message;
    try {
      final Object? json = jsonDecode(body);
      if (json is Map) {
        final Object? error = json['error'];
        if (error is Map) {
          final Object? errorType = error['type'] ?? error['code'];
          final Object? errorMessage = error['message'];
          type = errorType is String ? errorType : null;
          message = errorMessage is String ? errorMessage : null;
        } else if (error is String) {
          message = error;
        }
      }
    } on FormatException {
      // Not JSON, for example an error page from a proxy.
    }

    return LlmException(
      _failureFor(statusCode: statusCode, type: type),
      message ?? 'HTTP $statusCode',
    );
  }

  static LlmFailure _failureFor({int? statusCode, String? type}) {
    if (statusCode == 401 ||
        type == 'authentication_error' ||
        type == 'invalid_api_key') {
      return LlmFailure.unauthorized;
    }
    if (statusCode == 429 ||
        statusCode == 503 ||
        statusCode == 529 ||
        type == 'rate_limit_error' ||
        type == 'overloaded_error' ||
        type == 'insufficient_quota') {
      return LlmFailure.busy;
    }
    return LlmFailure.other;
  }

  /// Send [messages], each a `role` (`user` or `assistant`) and its
  /// `content`, and stream the reply as pieces of text in the order they
  /// arrive. The stream ends when the reply is complete. It fails with an
  /// [LlmException] and no further text if the request fails, the reply is
  /// declined or cut off, or nothing arrives for [idleTimeout]. Cancelling
  /// the subscription closes the connection.
  static Stream<String> stream({
    required LlmProvider provider,
    required String apiKey,
    required List<Map<String, String>> messages,
    Uri? endpoint,
    http.Client Function()? createClient,
    Duration idleTimeout = const Duration(seconds: 90),
  }) {
    late final StreamController<String> controller;
    http.Client? client;
    StreamSubscription<String>? lines;
    Timer? idle;
    bool finished = false;

    void stop() {
      finished = true;
      idle?.cancel();
      lines?.cancel();
      client?.close();
    }

    void fail(Object error, [StackTrace? stack]) {
      if (finished) {
        return;
      }
      stop();
      controller
        ..addError(
          error is LlmException
              ? error
              : LlmException(LlmFailure.network, error.toString()),
          stack,
        )
        ..close();
    }

    void arm() {
      idle?.cancel();
      idle = Timer(idleTimeout, () {
        fail(const LlmException(LlmFailure.timeout));
      });
    }

    Future<void> run({required bool extras}) async {
      final LlmStreamReader reader = LlmStreamReader(provider);
      final http.Request request =
          http.Request('POST', endpoint ?? Uri.parse(provider.endpoint))
            ..headers.addAll(
              headers(provider: provider, apiKey: apiKey, extras: extras),
            )
            ..bodyBytes = utf8.encode(
              jsonEncode(
                body(provider: provider, messages: messages, extras: extras),
              ),
            );

      arm();
      final http.StreamedResponse response = await client!.send(request);
      if (finished) {
        return;
      }

      if (response.statusCode != 200) {
        final String text = await response.stream.bytesToString();
        if (finished) {
          return;
        }
        // A service that does not accept one of the optional fields answers
        // 400. Ask again with only what the request needs.
        if (response.statusCode == 400 && extras) {
          return run(extras: false);
        }
        throw errorFromResponse(response.statusCode, text);
      }

      void complete() {
        if (finished) {
          return;
        }
        try {
          reader.finish();
        } on LlmException catch (error, stack) {
          fail(error, stack);
          return;
        }
        stop();
        controller.close();
      }

      arm();
      lines = response.stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (finished) {
            return;
          }
          arm();
          try {
            final String? text = reader.onLine(line);
            if (text != null && text.isNotEmpty) {
              controller.add(text);
            }
          } on LlmException catch (error, stack) {
            fail(error, stack);
            return;
          }
          if (reader.isDone) {
            complete();
          }
        },
        onError: fail,
        onDone: complete,
      );
    }

    controller = StreamController<String>(
      onListen: () {
        client = (createClient ?? http.Client.new)();
        run(extras: true).catchError(fail);
      },
      onCancel: stop,
    );

    return controller.stream;
  }
}

/// Reads one provider's server-sent event stream a line at a time.
abstract class LlmStreamReader {
  /// The reader for [provider]'s stream format.
  factory LlmStreamReader(LlmProvider provider) {
    switch (provider) {
      case LlmProvider.openai:
        return _OpenAiStreamReader();
      case LlmProvider.anthropic:
        return _AnthropicStreamReader();
    }
  }

  LlmStreamReader._();

  /// Whether the service has said the reply is complete.
  bool get isDone => _isDone;
  bool _isDone = false;

  bool _hasText = false;

  /// Take one line of the stream and return any reply text it carries.
  /// Throws an [LlmException] if the line reports an error.
  String? onLine(String line) {
    if (!line.startsWith('data:')) {
      return null;
    }
    String data = line.substring(5);
    if (data.startsWith(' ')) {
      data = data.substring(1);
    }
    if (data.trim().isEmpty) {
      return null;
    }

    final String? text = _onData(data);
    if (text != null && text.isNotEmpty) {
      _hasText = true;
    }
    return text;
  }

  /// Call when the stream has ended. Throws an [LlmException] if what
  /// arrived is not a complete, usable reply.
  void finish() {
    _checkRefusal();
    if (!_isDone) {
      throw const LlmException(LlmFailure.network, 'The reply was cut off');
    }
    if (!_hasText) {
      throw const LlmException(LlmFailure.empty);
    }
  }

  String? _onData(String data);

  void _checkRefusal();

  /// Decode an event, or null for anything that is not a JSON object.
  static Map<Object?, Object?>? _decode(String data) {
    try {
      final Object? json = jsonDecode(data);
      return json is Map ? json : null;
    } on FormatException {
      return null;
    }
  }

  static LlmException _streamError(Object? error) {
    String? type;
    String? message;
    if (error is Map) {
      final Object? errorType = error['type'] ?? error['code'];
      final Object? errorMessage = error['message'];
      type = errorType is String ? errorType : null;
      message = errorMessage is String ? errorMessage : null;
    } else if (error is String) {
      message = error;
    }
    return LlmException(LlmChat._failureFor(type: type), message);
  }
}

/// Chat Completions chunks: `data: {"choices":[{"delta":{"content":…}}]}`
/// lines, then `data: [DONE]`.
class _OpenAiStreamReader extends LlmStreamReader {
  _OpenAiStreamReader() : super._();

  String? _finishReason;
  bool _refused = false;

  @override
  String? _onData(String data) {
    if (data.trim() == '[DONE]') {
      _isDone = true;
      return null;
    }

    final Map<Object?, Object?>? json = LlmStreamReader._decode(data);
    if (json == null) {
      return null;
    }
    if (json['error'] != null) {
      throw LlmStreamReader._streamError(json['error']);
    }

    final Object? choices = json['choices'];
    if (choices is! List) {
      return null;
    }

    final StringBuffer text = StringBuffer();
    for (final Object? choice in choices) {
      if (choice is! Map) {
        continue;
      }
      final Object? index = choice['index'];
      if (index is int && index != 0) {
        continue;
      }
      final Object? finishReason = choice['finish_reason'];
      if (finishReason is String) {
        _finishReason = finishReason;
      }
      final Object? delta = choice['delta'];
      if (delta is! Map) {
        continue;
      }
      final Object? refusal = delta['refusal'];
      if (refusal is String && refusal.isNotEmpty) {
        _refused = true;
      }
      final Object? content = delta['content'];
      if (content is String) {
        text.write(content);
      }
    }
    return text.toString();
  }

  @override
  void _checkRefusal() {
    if (!_hasText && (_refused || _finishReason == 'content_filter')) {
      throw const LlmException(LlmFailure.refused);
    }
  }
}

/// Messages API events. Only `text_delta`s are reply text: a reply can open
/// with a thinking block, and the blocks are told apart by type, not by
/// position.
class _AnthropicStreamReader extends LlmStreamReader {
  _AnthropicStreamReader() : super._();

  String? _stopReason;

  @override
  String? _onData(String data) {
    final Map<Object?, Object?>? json = LlmStreamReader._decode(data);
    if (json == null) {
      return null;
    }

    switch (json['type']) {
      case 'content_block_delta':
        final Object? delta = json['delta'];
        if (delta is Map && delta['type'] == 'text_delta') {
          final Object? text = delta['text'];
          return text is String ? text : null;
        }
        return null;
      case 'message_delta':
        final Object? delta = json['delta'];
        final Object? stopReason = delta is Map ? delta['stop_reason'] : null;
        if (stopReason is String) {
          _stopReason = stopReason;
        }
        return null;
      case 'message_stop':
        _isDone = true;
        return null;
      case 'error':
        throw LlmStreamReader._streamError(json['error']);
      default:
        return null;
    }
  }

  /// A declined request is an ordinary successful response that stops with
  /// `refusal`. Text that arrived before it is not a reply and is dropped.
  @override
  void _checkRefusal() {
    if (_stopReason == 'refusal') {
      throw const LlmException(LlmFailure.refused);
    }
  }
}
