// Checks the AI chat reader's client against a fake service on localhost:
// the requests it sends to each provider, and how it reads their streams and
// errors. Pure Dart (the project has no flutter_test dev dependency): run
// with `dart run test/llm_client_test.dart` from yuuna/. Exits non-zero on
// failure. No API key or network access is needed.
// ignore_for_file: avoid_dynamic_calls, avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:yuuna/src/utils/misc/llm_client.dart';

int failures = 0;
void expectEq(Object? actual, Object? expected, String name) {
  final a = jsonEncode(actual);
  final e = jsonEncode(expected);
  if (a != e) {
    failures++;
    print('FAIL $name\n  got:      $a\n  expected: $e');
  } else {
    print('ok   $name');
  }
}

/// One request the fake service received.
class Received {
  Received(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final Map<String, String> headers;
  final Map<String, dynamic> body;
}

typedef Responder = Future<void> Function(HttpResponse response);

/// Responses the fake service has left open.
final List<HttpResponse> held = [];

/// A service that answers each request with the next scripted response.
class FakeService {
  late HttpServer server;
  final List<Received> received = [];
  final List<Responder> script = [];

  Uri get uri => Uri.parse('http://127.0.0.1:${server.port}/v1/chat');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final String text = await utf8.decodeStream(request);
      final Map<String, String> headers = {};
      request.headers.forEach((name, values) {
        headers[name] = values.join(',');
      });
      received.add(
        Received(
          request.method,
          request.uri.path,
          headers,
          jsonDecode(text) as Map<String, dynamic>,
        ),
      );
      final Responder responder = script.removeAt(0);
      try {
        await responder(request.response);
      } on Object {
        // The client went away.
      }
    });
  }

  /// Whether the client has dropped every connection it had open. The
  /// server only notices a client that left when it next writes to it.
  Future<bool> sawClientLeave() async {
    for (int i = 0; i < 60; i++) {
      for (final HttpResponse response in held) {
        try {
          response.add(utf8.encode(': still there?\n'));
          await response.flush();
        } on Object {
          // Gone, which is what this is waiting for.
        }
      }
      if (server.connectionsInfo().total == 0) {
        held.clear();
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    print('connections: ${server.connectionsInfo().total}');
    return false;
  }

  Future<void> stop() => server.close(force: true);
}

Responder sse(List<String> chunks, {bool close = true}) {
  return (response) async {
    response.statusCode = 200;
    response.headers.contentType = ContentType('text', 'event-stream');
    response.bufferOutput = false;
    for (final String chunk in chunks) {
      response.add(utf8.encode(chunk));
      await response.flush();
    }
    if (close) {
      await response.close();
    } else {
      held.add(response);
    }
  };
}

Responder sseBytes(List<List<int>> chunks) {
  return (response) async {
    response.statusCode = 200;
    response.headers.contentType = ContentType('text', 'event-stream');
    response.bufferOutput = false;
    for (final List<int> chunk in chunks) {
      response.add(chunk);
      await response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await response.close();
  };
}

Responder error(int status, Map<String, dynamic> body) {
  return (response) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  };
}

String anthropicEvent(Map<String, dynamic> data) =>
    'event: ${data['type']}\ndata: ${jsonEncode(data)}\n\n';

String openAiChunk(Map<String, dynamic> data) =>
    'data: ${jsonEncode(data)}\n\n';

List<String> anthropicReply(List<String> pieces, {String stop = 'end_turn'}) {
  return [
    anthropicEvent({
      'type': 'message_start',
      'message': {'id': 'msg_1', 'type': 'message', 'role': 'assistant'},
    }),
    // A reply can open with a thinking block that carries no text.
    anthropicEvent({
      'type': 'content_block_start',
      'index': 0,
      'content_block': {'type': 'thinking', 'thinking': ''},
    }),
    anthropicEvent({
      'type': 'content_block_delta',
      'index': 0,
      'delta': {'type': 'thinking_delta', 'thinking': 'not for the reader'},
    }),
    anthropicEvent({
      'type': 'content_block_delta',
      'index': 0,
      'delta': {'type': 'signature_delta', 'signature': 'abc'},
    }),
    anthropicEvent({'type': 'content_block_stop', 'index': 0}),
    anthropicEvent({'type': 'ping'}),
    anthropicEvent({
      'type': 'content_block_start',
      'index': 1,
      'content_block': {'type': 'text', 'text': ''},
    }),
    for (final String piece in pieces)
      anthropicEvent({
        'type': 'content_block_delta',
        'index': 1,
        'delta': {'type': 'text_delta', 'text': piece},
      }),
    anthropicEvent({'type': 'content_block_stop', 'index': 1}),
    anthropicEvent({
      'type': 'message_delta',
      'delta': {'stop_reason': stop},
      'usage': {'output_tokens': 12},
    }),
    anthropicEvent({'type': 'message_stop'}),
  ];
}

List<String> openAiReply(List<String> pieces, {String finish = 'stop'}) {
  return [
    openAiChunk({
      'object': 'chat.completion.chunk',
      'choices': [
        {
          'index': 0,
          'delta': {'role': 'assistant', 'content': ''},
          'finish_reason': null,
        },
      ],
    }),
    for (final String piece in pieces)
      openAiChunk({
        'object': 'chat.completion.chunk',
        'choices': [
          {
            'index': 0,
            'delta': {'content': piece},
            'finish_reason': null,
          },
        ],
      }),
    openAiChunk({
      'object': 'chat.completion.chunk',
      'choices': [
        {'index': 0, 'delta': <String, dynamic>{}, 'finish_reason': finish},
      ],
    }),
    // The usage chunk has no choices.
    openAiChunk({
      'object': 'chat.completion.chunk',
      'choices': <dynamic>[],
      'usage': {'total_tokens': 20},
    }),
    'data: [DONE]\n\n',
  ];
}

const List<Map<String, String>> history = [
  {'role': 'user', 'content': 'こんにちは'},
];

/// Run one request and report the pieces that arrived and how it ended.
Future<Map<String, dynamic>> run(
  FakeService service,
  LlmProvider provider, {
  Duration idleTimeout = const Duration(seconds: 5),
}) async {
  final List<String> pieces = [];
  String outcome = 'done';
  String? message;
  try {
    await for (final String piece in LlmChat.stream(
      provider: provider,
      apiKey: 'test-key',
      messages: history,
      endpoint: service.uri,
      idleTimeout: idleTimeout,
    )) {
      pieces.add(piece);
    }
  } on LlmException catch (e) {
    outcome = e.failure.name;
    message = e.message;
  }
  return {'pieces': pieces, 'outcome': outcome, 'message': message};
}

Future<void> main() async {
  // History clean-up.
  expectEq(
    LlmChat.normaliseMessages([
      {'role': 'assistant', 'content': 'orphan reply'},
      {'role': 'user', 'content': ' one '},
      {'role': 'user', 'content': 'two'},
      {'role': 'assistant', 'content': ''},
      {'role': 'assistant', 'content': 'three'},
      {'role': 'user', 'content': 'four'},
    ]),
    [
      {'role': 'user', 'content': 'one\n\ntwo'},
      {'role': 'assistant', 'content': 'three'},
      {'role': 'user', 'content': 'four'},
    ],
    'history: user first, no empties, roles alternate',
  );

  expectEq(LlmProvider.fromKey(null).key, 'openai', 'no stored provider');
  expectEq(
      LlmProvider.fromKey('anthropic').key, 'anthropic', 'stored provider');
  expectEq(LlmProvider.fromKey('gone').key, 'openai', 'unknown provider');
  expectEq(
    LlmProvider.openai.apiKeyPreference,
    'openai_api_key',
    'OpenAI key stays under the old preference',
  );

  final FakeService service = FakeService();
  await service.start();

  // Anthropic: request shape and a normal reply.
  service.script.add(sse(anthropicReply(['こん', 'にちは', '!'])));
  expectEq(
    await run(service, LlmProvider.anthropic),
    {
      'pieces': ['こん', 'にちは', '!'],
      'outcome': 'done',
      'message': null,
    },
    'anthropic: text deltas only, thinking skipped',
  );
  Received request = service.received.removeLast();
  expectEq(request.method, 'POST', 'anthropic: method');
  expectEq(request.headers['x-api-key'], 'test-key', 'anthropic: key header');
  expectEq(
    request.headers['anthropic-version'],
    '2026-10-21',
    'anthropic: version header',
  );
  expectEq(
    request.headers['anthropic-beta'],
    'server-side-fallback-2026-07-01',
    'anthropic: fallback beta header',
  );
  expectEq(
    request.headers['content-type'],
    'application/json',
    'anthropic: content type',
  );
  expectEq(
    request.headers.containsKey('authorization'),
    false,
    'anthropic: no bearer header',
  );
  expectEq(
    request.body,
    {
      'model': 'claude-sonnet-5-5',
      'max_tokens': 16000,
      'stream': true,
      'output_config': {'effort': 'low'},
      'fallbacks': 'default',
      'messages': history,
    },
    'anthropic: body',
  );

  // OpenAI: request shape and a normal reply.
  service.script.add(sse(openAiReply(['Hel', 'lo'])));
  expectEq(
    await run(service, LlmProvider.openai),
    {
      'pieces': ['Hel', 'lo'],
      'outcome': 'done',
      'message': null,
    },
    'openai: content deltas',
  );
  request = service.received.removeLast();
  expectEq(
    request.headers['authorization'],
    'Bearer test-key',
    'openai: bearer header',
  );
  expectEq(
    request.headers.containsKey('x-api-key'),
    false,
    'openai: no anthropic header',
  );
  expectEq(
    request.body,
    {
      'model': 'gpt-6.2-sol',
      'messages': history,
      'stream': true,
      'max_completion_tokens': 16000,
      'reasoning_effort': 'low',
    },
    'openai: body',
  );

  // A 400 is retried once without the optional fields.
  for (final LlmProvider provider in LlmProvider.values) {
    service.script
      ..add(
        error(400, {
          'type': 'error',
          'error': {
            'type': 'invalid_request_error',
            'message': 'Unexpected value(s) for the `anthropic-beta` header.',
          },
        }),
      )
      ..add(
        sse(
          provider == LlmProvider.anthropic
              ? anthropicReply(['ok'])
              : openAiReply(['ok']),
        ),
      );
    expectEq(
      (await run(service, provider))['pieces'],
      ['ok'],
      '${provider.key}: 400 retried without optional fields',
    );
    final Received retry = service.received.removeLast();
    service.received.removeLast();
    expectEq(
      [
        retry.headers.containsKey('anthropic-beta'),
        retry.body.containsKey('fallbacks'),
        retry.body.containsKey('reasoning_effort'),
        retry.body['model'],
      ],
      [false, false, false, provider.model],
      '${provider.key}: retry has no optional fields',
    );

    // A second 400 is the answer.
    service.script
      ..add(error(400, {'error': 'first'}))
      ..add(
        error(400, {
          'error': {'type': 'invalid_request_error', 'message': 'bad request'},
        }),
      );
    expectEq(
      await run(service, provider),
      {'pieces': <String>[], 'outcome': 'other', 'message': 'bad request'},
      '${provider.key}: second 400 fails with the message',
    );
    service.received.clear();
  }

  // Error responses.
  service.script.add(
    error(401, {
      'type': 'error',
      'error': {'type': 'authentication_error', 'message': 'invalid x-api-key'},
    }),
  );
  expectEq(
    (await run(service, LlmProvider.anthropic))['outcome'],
    'unauthorized',
    'anthropic: 401',
  );
  service.script.add(
    error(401, {
      'error': {'message': 'Incorrect API key', 'code': 'invalid_api_key'},
    }),
  );
  expectEq(
    (await run(service, LlmProvider.openai))['outcome'],
    'unauthorized',
    'openai: 401',
  );
  service.script.add(
    error(429, {
      'error': {'message': 'quota', 'type': 'insufficient_quota'},
    }),
  );
  expectEq(
    (await run(service, LlmProvider.openai))['outcome'],
    'busy',
    'openai: 429',
  );
  service.script.add(
    error(529, {
      'type': 'error',
      'error': {'type': 'overloaded_error', 'message': 'Overloaded'},
    }),
  );
  expectEq(
    (await run(service, LlmProvider.anthropic))['outcome'],
    'busy',
    'anthropic: 529',
  );
  service.script.add((response) async {
    response.statusCode = 502;
    response.write('<html>Bad gateway</html>');
    await response.close();
  });
  expectEq(
    await run(service, LlmProvider.anthropic),
    {'pieces': <String>[], 'outcome': 'other', 'message': 'HTTP 502'},
    'error page that is not JSON',
  );

  // A decline is a 200 that stops with "refusal", possibly after some text.
  service.script.add(sse(anthropicReply(['partial'], stop: 'refusal')));
  expectEq(
    await run(service, LlmProvider.anthropic),
    {
      'pieces': ['partial'],
      'outcome': 'refused',
      'message': null,
    },
    'anthropic: refusal fails the request',
  );
  service.script.add(sse(anthropicReply([], stop: 'refusal')));
  expectEq(
    (await run(service, LlmProvider.anthropic))['outcome'],
    'refused',
    'anthropic: refusal before any text',
  );
  service.script.add(
    sse([
      openAiChunk({
        'choices': [
          {
            'index': 0,
            'delta': {'refusal': 'I cannot help with that'},
            'finish_reason': null,
          },
        ],
      }),
      openAiChunk({
        'choices': [
          {'index': 0, 'delta': <String, dynamic>{}, 'finish_reason': 'stop'},
        ],
      }),
      'data: [DONE]\n\n',
    ]),
  );
  expectEq(
    (await run(service, LlmProvider.openai))['outcome'],
    'refused',
    'openai: refusal',
  );
  service.script.add(sse(openAiReply([], finish: 'content_filter')));
  expectEq(
    (await run(service, LlmProvider.openai))['outcome'],
    'refused',
    'openai: content filter with no text',
  );

  // The token limit was spent before any text: an empty reply, not a saved
  // blank message.
  service.script.add(sse(openAiReply([], finish: 'length')));
  expectEq(
    (await run(service, LlmProvider.openai))['outcome'],
    'empty',
    'openai: no text',
  );
  service.script.add(sse(anthropicReply([], stop: 'max_tokens')));
  expectEq(
    (await run(service, LlmProvider.anthropic))['outcome'],
    'empty',
    'anthropic: no text',
  );
  service.script
      .add(sse(anthropicReply(['cut', ' short'], stop: 'max_tokens')));
  expectEq(
    await run(service, LlmProvider.anthropic),
    {
      'pieces': ['cut', ' short'],
      'outcome': 'done',
      'message': null,
    },
    'anthropic: a reply that hit the limit is kept',
  );

  // Errors inside the stream.
  service.script.add(
    sse([
      ...anthropicReply(['some']).take(8),
      anthropicEvent({
        'type': 'error',
        'error': {'type': 'overloaded_error', 'message': 'Overloaded'},
      }),
    ]),
  );
  expectEq(
    await run(service, LlmProvider.anthropic),
    {
      'pieces': ['some'],
      'outcome': 'busy',
      'message': 'Overloaded',
    },
    'anthropic: error event mid-stream',
  );
  service.script.add(
    sse([
      ...openAiReply(['some']).take(2),
      openAiChunk({
        'error': {'message': 'server had an error', 'type': 'server_error'},
      }),
    ]),
  );
  expectEq(
    await run(service, LlmProvider.openai),
    {
      'pieces': ['some'],
      'outcome': 'other',
      'message': 'server had an error',
    },
    'openai: error chunk mid-stream',
  );

  // The connection ends before the service says the reply is complete.
  service.script.add(sse(anthropicReply(['half']).take(8).toList()));
  expectEq(
    (await run(service, LlmProvider.anthropic))['outcome'],
    'network',
    'anthropic: stream cut off',
  );
  service.script.add(sse(openAiReply(['half']).take(2).toList()));
  expectEq(
    (await run(service, LlmProvider.openai))['outcome'],
    'network',
    'openai: stream cut off',
  );

  // A character split across two network chunks, and CRLF line endings.
  final List<int> bytes = utf8.encode(
    openAiReply(['日本語', 'の文']).join().replaceAll('\n', '\r\n'),
  );
  final int split = bytes.indexOf(0xE6) + 1;
  service.script.add(
    sseBytes([bytes.sublist(0, split), bytes.sublist(split)]),
  );
  expectEq(
    (await run(service, LlmProvider.openai))['pieces'],
    ['日本語', 'の文'],
    'character split across chunks, CRLF lines',
  );

  // Nothing arrives after the headers.
  service.script.add(
    sse(anthropicReply(['slow']).take(8).toList(), close: false),
  );
  final Stopwatch watch = Stopwatch()..start();
  expectEq(
    await run(
      service,
      LlmProvider.anthropic,
      idleTimeout: const Duration(milliseconds: 400),
    ),
    {
      'pieces': ['slow'],
      'outcome': 'timeout',
      'message': null,
    },
    'silence ends in a timeout',
  );
  expectEq(
    watch.elapsedMilliseconds >= 400 && watch.elapsedMilliseconds < 3000,
    true,
    'timeout fires on time',
  );
  expectEq(
      await service.sawClientLeave(), true, 'timeout closed the connection');

  // The service never answers at all.
  service.script.add((response) async {
    response.bufferOutput = false;
    held.add(response);
  });
  expectEq(
    (await run(
      service,
      LlmProvider.openai,
      idleTimeout: const Duration(milliseconds: 400),
    ))['outcome'],
    'timeout',
    'no response headers ends in a timeout',
  );
  expectEq(await service.sawClientLeave(), true, 'and closes the connection');

  // Nothing is listening.
  final ServerSocket probe =
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final int deadPort = probe.port;
  await probe.close();
  String refusedOutcome = 'done';
  try {
    await LlmChat.stream(
      provider: LlmProvider.openai,
      apiKey: 'test-key',
      messages: history,
      endpoint: Uri.parse('http://127.0.0.1:$deadPort/'),
    ).drain<void>();
  } on LlmException catch (e) {
    refusedOutcome = e.failure.name;
  }
  expectEq(refusedOutcome, 'network', 'connection refused');

  // Cancelling closes the connection and nothing more is delivered.
  service.script.add(
    sse(anthropicReply(['first']).take(8).toList(), close: false),
  );
  final List<String> seen = [];
  final Completer<void> gotFirst = Completer<void>();
  final StreamSubscription<String> subscription = LlmChat.stream(
    provider: LlmProvider.anthropic,
    apiKey: 'test-key',
    messages: history,
    endpoint: service.uri,
    idleTimeout: const Duration(milliseconds: 600),
  ).listen(
    (piece) {
      seen.add(piece);
      if (!gotFirst.isCompleted) {
        gotFirst.complete();
      }
    },
    onError: (Object e) => seen.add('error: $e'),
    onDone: () => seen.add('done'),
  );
  await gotFirst.future;
  await subscription.cancel();
  expectEq(
      await service.sawClientLeave(), true, 'cancel closed the connection');
  // Long enough for the idle timer to have fired had it been left running.
  await Future<void>.delayed(const Duration(milliseconds: 900));
  expectEq(seen, ['first'], 'cancel: connection closed, nothing after');

  await service.stop();

  print(failures == 0 ? '\nAll passed.' : '\n$failures FAILED');
  exit(failures == 0 ? 0 : 1);
}
