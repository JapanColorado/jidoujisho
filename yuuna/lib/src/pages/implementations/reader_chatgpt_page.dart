import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_gpt_tokenizer/flutter_gpt_tokenizer.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:progress_indicators/progress_indicators.dart';
import 'package:remove_emoji/remove_emoji.dart';
import 'package:spaces/spaces.dart';
import 'package:yuuna/creator.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// A page for [ReaderChatgptSource] which allows the user to chat with the
/// AI language model of the [LlmProvider] they have chosen.
class ReaderChatgptPage extends BaseSourcePage {
  /// Create an instance of this tab page.
  const ReaderChatgptPage({
    super.item,
    super.key,
  });

  @override
  BaseSourcePageState createState() => _ReaderChatgptPageState();
}

/// A base class for providing all tabs in the main menu. In large part, this
/// was implemented to define shortcuts for common lengthy methods across UI
/// code.
class _ReaderChatgptPageState extends BaseSourcePageState<ReaderChatgptPage> {
  ReaderChatgptSource get source => ReaderChatgptSource.instance;

  final ScrollController _scrollController =
      ReaderMediaType.instance.scrollController;
  final TextEditingController _controller = TextEditingController();

  Orientation? _lastOrientation;
  bool _isLoading = false;

  final ValueNotifier<String> _progressNotifier = ValueNotifier<String>('');

  /// Refresh the page and respond to history changes.
  void refresh() {
    setState(() {});
  }

  @override
  void dispose() {
    source.mediaType.tabRefreshNotifier.removeListener(refresh);

    // A request still running has nowhere to show its reply. Stop it, which
    // closes the connection, and take back the message it was answering so
    // the log is not left with a question that has no answer.
    _streamSubscription?.cancel();
    _streamSubscription = null;
    final int? pendingId = _pendingUserMessageId;
    _pendingUserMessageId = null;
    if (pendingId != null) {
      appModel.removeMessage(pendingId);
    }

    _controller.dispose();
    _progressNotifier.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    source.mediaType.tabRefreshNotifier.addListener(refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusScope.of(context).unfocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    Orientation orientation = MediaQuery.of(context).orientation;
    if (orientation != _lastOrientation) {
      clearDictionaryResult();
      _lastOrientation = orientation;
    }

    if (!_isLoading && _apiKey(source.provider).isEmpty) {
      return buildNoApiKey();
    } else {
      return Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                if (appModel.messages.isEmpty)
                  buildEmpty()
                else
                  GestureDetector(
                    onTap: clearDictionaryResult,
                    child: buildMessageBuilder(),
                  ),
                Column(
                  children: [
                    const Space.extraBig(),
                    Expanded(
                      child: buildDictionary(),
                    ),
                  ],
                ),
              ],
            ),
          ),
          buildTextField(),
          SizedBox(height: getBottomInsets() * 0.85)
        ],
      );
    }
  }

  Widget buildEmpty() {
    return Center(
      child: JidoujishoPlaceholderMessage(
        icon: Icons.chat_outlined,
        message: t.no_messages,
      ),
    );
  }

  double getBottomInsets() {
    if (MediaQuery.of(context).viewInsets.bottom >
        MediaQuery.of(context).viewPadding.bottom) {
      return MediaQuery.of(context).viewInsets.bottom -
          MediaQuery.of(context).viewPadding.bottom;
    }
    return 0;
  }

  Widget buildTextField() {
    return Padding(
      padding: Spacing.of(context).insets.all.normal,
      child: TextField(
        inputFormatters: [
          LengthLimitingTextInputFormatter(300),
        ],
        controller: _controller,
        keyboardType: TextInputType.multiline,
        maxLines: null,
        readOnly: _isLoading,
        decoration: InputDecoration(
          hintText: t.enter_message,
          suffixIcon: _isLoading
              ? SizedBox(
                  height: Spacing.of(context).spaces.extraBig,
                  width: Spacing.of(context).spaces.extraBig,
                  child: Padding(
                    padding: Spacing.of(context).insets.all.semiBig,
                    child: CircularProgressIndicator(
                      valueColor: AlwaysStoppedAnimation<Color>(
                          theme.colorScheme.primary),
                    ),
                  ),
                )
              : JidoujishoIconButton(
                  icon: Icons.send,
                  tooltip: t.send,
                  onTap: () => onSubmitted(_controller.text),
                ),
        ),
        onTap: () {
          clearDictionaryResult();
          Future.delayed(const Duration(milliseconds: 300), scrollToBottom);
        },
        onSubmitted: onSubmitted,
      ),
    );
  }

  void scrollToBottom() {
    if (_scrollController.hasClients) {
      Future.doWhile(() {
        if (_scrollController.position.extentBefore == 0) {
          return Future.value(false);
        }
        return _scrollController
            .animateTo(_scrollController.position.minScrollExtent,
                duration: const Duration(milliseconds: 100),
                curve: Curves.linear)
            .then((value) => true);
      });
    }
  }

  /// The API key stored for [provider], or an empty string.
  String _apiKey(LlmProvider provider) {
    return (source.getApiKey(provider) ?? '').trim();
  }

  /// Whether the native tokenizer has failed. From then on the length of the
  /// history is estimated instead.
  bool _tokenizerFailed = false;

  /// The size of [messages] in tokens. The count is the one the reader has
  /// always used to bound the history, for either provider; it only needs to
  /// be roughly right.
  Future<int> _countTokens(List<Map<String, String>> messages) async {
    final String encoded = jsonEncode(messages);
    if (!_tokenizerFailed) {
      try {
        return await Tokenizer()
            .count(encoded, modelName: 'gpt-3.5-turbo')
            .timeout(const Duration(seconds: 5));
      } on Object catch (error) {
        debugPrint('Tokenizer unavailable, estimating instead: $error');
        _tokenizerFailed = true;
      }
    }
    return encoded.length;
  }

  /// The history to send: the last 20 messages, less the oldest ones until
  /// what is left is within 4096 tokens.
  Future<List<Map<String, String>>> getMessages() async {
    List<MessageItem> messageItems =
        appModel.messages.sublist(max(0, appModel.messages.length - 20));

    while (messageItems.length > 1 &&
        4096 < await _countTokens(getMessagesFromList(messageItems))) {
      messageItems.removeAt(0);
    }

    return LlmChat.normaliseMessages(getMessagesFromList(messageItems));
  }

  List<Map<String, String>> getMessagesFromList(List<MessageItem> items) {
    return items
        .map((item) => {
              'role': item.isBot ? 'assistant' : 'user',
              'content': item.message,
            })
        .toList();
  }

  final _buffer = StringBuffer();
  StreamSubscription<String>? _streamSubscription;

  /// The stored id of the user's message while its reply is on the way.
  int? _pendingUserMessageId;

  void onSubmitted(String input) async {
    if (_isLoading) {
      return;
    }

    String text = input.trim();
    if (text.isEmpty) {
      _controller.clear();
      return;
    }

    final LlmProvider provider = source.provider;
    final String apiKey = _apiKey(provider);
    if (apiKey.isEmpty) {
      return;
    }

    _controller.clear();
    _buffer.clear();
    _progressNotifier.value = '';

    final int userMessageId = appModel.addMessage(
      MessageItem(
        message: text,
        isBot: false,
      ),
    );
    _pendingUserMessageId = userMessageId;

    setState(() {
      _isLoading = true;
    });

    Future.delayed(const Duration(milliseconds: 100), scrollToBottom);

    final List<Map<String, String>> messages = await getMessages();
    if (!mounted || _pendingUserMessageId != userMessageId) {
      return;
    }

    _streamSubscription = LlmChat.stream(
      provider: provider,
      apiKey: apiKey,
      messages: messages,
    ).listen(
      (piece) {
        _buffer.write(piece);
        _progressNotifier.value = _buffer.toString();

        if (_scrollController.hasClients) {
          _scrollController.animateTo(
              _scrollController.position.minScrollExtent,
              duration: const Duration(milliseconds: 100),
              curve: Curves.linear);
        }
      },
      onError: (Object error, StackTrace stack) {
        _streamSubscription = null;
        _pendingUserMessageId = null;

        // Whatever arrived before the failure is not a reply. Put things
        // back as they were before the message was sent.
        appModel.removeMessage(userMessageId);
        debugPrint('$error');
        debugPrint('$stack');

        Fluttertoast.showToast(msg: getErrorMessage(error, provider));

        if (!mounted) {
          return;
        }

        setState(() {
          _isLoading = false;
        });

        _controller.text = input;
      },
      onDone: addBotMessage,
      cancelOnError: true,
    );
  }

  /// What to tell the user when a request has failed.
  String getErrorMessage(Object error, LlmProvider provider) {
    if (error is! LlmException) {
      return t.error_chatgpt_response;
    }

    switch (error.failure) {
      case LlmFailure.unauthorized:
        return t.llm_error_unauthorized(provider: provider.label);
      case LlmFailure.busy:
        return t.error_chatgpt_response;
      case LlmFailure.refused:
        return t.llm_error_refused;
      case LlmFailure.empty:
        return t.llm_error_empty;
      case LlmFailure.timeout:
        return t.llm_error_timeout;
      case LlmFailure.network:
        return t.llm_error_network;
      case LlmFailure.other:
        final String? reason = error.message;
        if (reason == null || reason.trim().isEmpty) {
          return t.error_chatgpt_response;
        }
        return t.llm_error_reason(reason: reason.trim());
    }
  }

  void addBotMessage() {
    _streamSubscription = null;
    _pendingUserMessageId = null;

    appModel.addMessage(
      MessageItem(
        message: _buffer.toString(),
        isBot: true,
      ),
    );

    if (!mounted) {
      return;
    }

    setState(() {
      _isLoading = false;
    });

    Future.delayed(const Duration(milliseconds: 300), scrollToBottom);
  }

  Widget buildNoApiKey() {
    return Center(
      child: JidoujishoPlaceholderMessage(
        icon: Icons.login,
        message: t.llm_missing_api_key(provider: source.provider.label),
      ),
    );
  }

  Widget buildMessageBuilder() {
    List<MessageItem> messages = appModel.messages.reversed.toList();
    return ListView.builder(
      padding: const EdgeInsets.only(top: 60),
      reverse: true,
      physics:
          const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      controller: _scrollController,
      itemCount: _isLoading ? messages.length + 1 : messages.length,
      itemBuilder: (context, index) {
        if (index == 0 && _isLoading) {
          return ValueListenableBuilder(
            valueListenable: _progressNotifier,
            builder: (context, value, child) {
              return buildMessage(
                isBot: true,
                isLoading: true,
                text: _progressNotifier.value,
              );
            },
          );
        }

        MessageItem item = messages[_isLoading ? index - 1 : index];

        return buildMessage(
          text: item.message,
          isBot: item.isBot,
          isLoading: false,
        );
      },
    );
  }

  JidoujishoSelectableTextController? _lastTappedController;

  @override
  void clearDictionaryResult() {
    super.clearDictionaryResult();
    _lastTappedController?.clearSelection();
    source.clearCurrentSentence();
  }

  List<InlineSpan> getTextSpans({
    required JidoujishoSelectableTextController controller,
    required String text,
  }) {
    List<InlineSpan> spans = [];

    // Offsets are counted in UTF-16 code units, which is what substring, the
    // selection and the language helpers take. The rune count used before is
    // short by one for every character outside the BMP ahead of the tap.
    int offset = 0;
    for (final int rune in text.runes) {
      String character = String.fromCharCode(rune);
      final int index = offset;
      offset += character.length;
      spans.add(
        TextSpan(
          text: character,
          style: const TextStyle(fontSize: 18),
          recognizer: TapGestureRecognizer()
            ..onTapDown = (details) {
              onTapDown(
                character: character,
                text: text,
                index: index,
                controller: controller,
                details: details,
              );
            },
        ),
      );
    }

    return spans;
  }

  void onTapDown({
    required String text,
    required String character,
    required int index,
    required TapDownDetails details,
    required JidoujishoSelectableTextController controller,
  }) {
    _lastTappedController?.clearSelection();
    _lastTappedController = controller;

    bool wholeWordCondition =
        controller.selection.start <= index && controller.selection.end > index;

    if (wholeWordCondition && currentResult != null) {
      clearDictionaryResult();
      return;
    }

    double x = details.globalPosition.dx;
    double y = details.globalPosition.dy;

    late JidoujishoPopupPosition position;
    if (MediaQuery.of(context).orientation == Orientation.portrait) {
      if (y < MediaQuery.of(context).size.height / 2) {
        position = JidoujishoPopupPosition.bottomHalf;
      } else {
        position = JidoujishoPopupPosition.topHalf;
      }
    } else {
      if (x < MediaQuery.of(context).size.width / 2) {
        position = JidoujishoPopupPosition.rightHalf;
      } else {
        position = JidoujishoPopupPosition.leftHalf;
      }
    }

    String searchTerm = appModel.targetLanguage.getSearchTermFromIndex(
      text: text,
      index: index,
    );

    if (character.trim().isNotEmpty) {
      /// If we cut off at a lone surrogate, offset the index back by 1. The
      /// selection meant to select the index before
      RegExp loneSurrogate = RegExp(
        '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:[^\uD800-\uDBFF]|^)[\uDC00-\uDFFF]',
      );
      if (index != 0 && text.substring(index).startsWith(loneSurrogate)) {
        index = index - 1;
      }

      int whitespaceOffset = searchTerm.length - searchTerm.trimLeft().length;
      int offsetIndex =
          appModel.targetLanguage.getStartingIndex(text: text, index: index) +
              whitespaceOffset;
      int length = appModel.targetLanguage.getGuessHighlightLength(
        searchTerm: searchTerm,
      );

      controller.setSelection(
        offsetIndex,
        offsetIndex + length,
      );

      searchDictionaryResult(
        searchTerm: searchTerm,
        position: position,
      ).then((shown) {
        if (!shown) {
          return;
        }

        length = appModel.targetLanguage.getFinalHighlightLength(
          result: currentResult,
          searchTerm: searchTerm,
        );

        controller.setSelection(offsetIndex, offsetIndex + length);

        JidoujishoTextSelection selection =
            appModel.targetLanguage.getSentenceFromParagraph(
          paragraph: text,
          index: index,
          startOffset: offsetIndex,
          endOffset: offsetIndex + length,
        );

        source.setCurrentSentence(
          selection: selection,
        );
      });
    } else {
      clearDictionaryResult();
    }

    FocusScope.of(context).unfocus();
  }

  Widget buildMessage({
    required String text,
    required bool isBot,
    required bool isLoading,
  }) {
    text = RemoveEmoji().clean(text);
    final JidoujishoSelectableTextController controller =
        JidoujishoSelectableTextController();

    return Padding(
      padding: EdgeInsets.only(
        top: Spacing.of(context).spaces.extraSmall,
        left: Spacing.of(context).spaces.normal,
        right: Spacing.of(context).spaces.normal,
      ),
      child: Card(
        color: isBot ? null : Colors.red.withOpacity(0.5),
        shape: const RoundedRectangleBorder(),
        child: Padding(
          padding: Spacing.of(context).insets.all.normal,
          child: isLoading && text.isEmpty
              ? JumpingDotsProgressIndicator(
                  fontSize: theme.textTheme.bodyMedium!.fontSize!,
                  color: Theme.of(context).appBarTheme.foregroundColor!,
                )
              : Row(
                  children: [
                    Expanded(
                      child: JidoujishoSelectableText.rich(
                        TextSpan(children: [
                          ...getTextSpans(
                            controller: controller,
                            text: text,
                          ),
                          if (isLoading)
                            WidgetSpan(
                              child: SizedBox(
                                width: theme.textTheme.bodyMedium!.fontSize,
                                child: JumpingDotsProgressIndicator(
                                  fontSize:
                                      theme.textTheme.bodyMedium!.fontSize!,
                                  color: Theme.of(context)
                                      .appBarTheme
                                      .foregroundColor!,
                                ),
                              ),
                            ),
                        ]),
                        selectionControls: JidoujishoTextSelectionControls(
                          searchAction: (selection) async {
                            source.setCurrentSentence(
                              selection: JidoujishoTextSelection(text: text),
                            );
                            await appModel.openRecursiveDictionarySearch(
                              searchTerm: selection,
                              killOnPop: false,
                            );
                            source.clearCurrentSentence();
                          },
                          stashAction: onStash,
                          shareAction: onShare,
                          creatorAction: (text) async {
                            await appModel.openCreator(
                              creatorFieldValues: CreatorFieldValues(
                                textValues: {
                                  SentenceField.instance: text,
                                  TermField.instance: '',
                                  ClozeBeforeField.instance: '',
                                  ClozeInsideField.instance: '',
                                  ClozeAfterField.instance: '',
                                },
                              ),
                              killOnPop: false,
                              ref: ref,
                            );
                          },
                          allowCopy: true,
                          allowSelectAll: false,
                          allowCut: true,
                          allowPaste: true,
                        ),
                        controller: controller,
                        style: const TextStyle(fontSize: 18),
                      ),
                    ),
                    buildSentencePickerButton(text),
                    buildCardCreatorButton(text),
                  ],
                ),
        ),
      ),
    );
  }

  Widget buildSentencePickerButton(String message) {
    return Padding(
      padding: Spacing.of(context).insets.onlyLeft.semiSmall,
      child: JidoujishoIconButton(
        busy: true,
        shapeBorder: const RoundedRectangleBorder(),
        backgroundColor:
            Theme.of(context).appBarTheme.foregroundColor?.withOpacity(0.1),
        size: Spacing.of(context).spaces.semiBig,
        tooltip: t.sentence_picker,
        icon: Icons.colorize,
        onTap: () async {
          appModel.openExampleSentenceDialog(
            exampleSentences: appModel.targetLanguage
                .getSentences(message)
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList(),
            onSelect: (selection) {
              appModel.openCreator(
                ref: ref,
                killOnPop: false,
                creatorFieldValues: CreatorFieldValues(
                  textValues: {
                    SentenceField.instance: selection.join(
                        appModel.targetLanguage.isSpaceDelimited ? ' ' : ''),
                    TermField.instance: '',
                    ClozeBeforeField.instance: '',
                    ClozeInsideField.instance: '',
                    ClozeAfterField.instance: '',
                  },
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget buildCardCreatorButton(String message) {
    return Padding(
      padding: Spacing.of(context).insets.onlyLeft.semiSmall,
      child: JidoujishoIconButton(
        busy: true,
        shapeBorder: const RoundedRectangleBorder(),
        backgroundColor:
            Theme.of(context).appBarTheme.foregroundColor?.withOpacity(0.1),
        size: Spacing.of(context).spaces.semiBig,
        tooltip: t.card_creator,
        icon: Icons.note_add,
        onTap: () async {
          await appModel.openCreator(
            creatorFieldValues: CreatorFieldValues(
              textValues: {
                SentenceField.instance: message,
                TermField.instance: '',
                ClozeAfterField.instance: '',
                ClozeBeforeField.instance: '',
                ClozeInsideField.instance: '',
              },
            ),
            killOnPop: false,
            ref: ref,
          );
        },
      ),
    );
  }
}
