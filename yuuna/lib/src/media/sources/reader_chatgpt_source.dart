import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_floating_search_bar/material_floating_search_bar.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/models.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// A media source for chatting with an AI language model from one of the
/// [LlmProvider]s, with dictionary lookup on its replies. It began as a
/// ChatGPT-only source: the class name and the [uniqueKey] are kept so that
/// the stored API key and the user's source selection carry over.
class ReaderChatgptSource extends ReaderMediaSource {
  /// Define this media source.
  ReaderChatgptSource._privateConstructor()
      : super(
          uniqueKey: 'reader_chatgpt',
          sourceName: 'AI Chat',
          description:
              'Allows the user to interact with an AI language model with their own API key from OpenAI or Anthropic.',
          icon: Icons.chat_outlined,
          implementsSearch: false,
          implementsHistory: false,
        );

  /// Get the singleton instance of this media type.
  static ReaderChatgptSource get instance => _instance;

  static final ReaderChatgptSource _instance =
      ReaderChatgptSource._privateConstructor();

  /// The service messages are sent to. OpenAI until the user picks another,
  /// which is what the source used before there was a choice.
  LlmProvider get provider {
    return LlmProvider.fromKey(
      getPreference<String?>(key: 'llm_provider', defaultValue: null),
    );
  }

  /// Used to persist the chosen service.
  Future<void> setProvider(LlmProvider value) async {
    await setPreference(key: 'llm_provider', value: value.key);
  }

  /// The API key stored for [provider], which is null or blank if there is
  /// none. Each service has its own.
  String? getApiKey(LlmProvider provider) {
    return getPreference<String?>(
      key: provider.apiKeyPreference,
      defaultValue: null,
    );
  }

  /// Used to persist the API key for [provider].
  Future<void> setApiKey(LlmProvider provider, String? value) async {
    await setPreference(key: provider.apiKeyPreference, value: value);
  }

  @override
  Future<void> onSearchBarTap({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) async {}

  @override
  BaseSourcePage buildLaunchPage({
    MediaItem? item,
  }) {
    throw UnsupportedError('The AI chat source does not launch any page');
  }

  @override
  List<Widget> getActions({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return [
      buildClearButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
      buildApiKeyButton(context: context, ref: ref, appModel: appModel),
    ];
  }

  /// Menu bar action.
  Widget buildApiKeyButton(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) {
    return FloatingSearchBarAction(
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.api_key,
        icon: Icons.key,
        onTap: () async {
          await showDialog(
            context: context,
            builder: (context) => const ChatgptSettingsDialogPage(),
          );

          mediaType.refreshTab();
        },
      ),
    );
  }

  /// Menu bar action.
  Widget buildClearButton(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) {
    return FloatingSearchBarAction(
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.clear_message_title,
        icon: Icons.clear_all,
        onTap: () {
          showClearPrompt(
            appModel: appModel,
            context: context,
            ref: ref,
          );
        },
      ),
    );
  }

  /// Shows when the clear button is pressed.
  void showClearPrompt(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) async {
    Widget alertDialog = AlertDialog(
      title: Text(t.clear_message_title),
      content: Text(t.clear_message_description),
      actions: <Widget>[
        TextButton(
          child: Text(
            t.dialog_clear,
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          onPressed: () async {
            Navigator.pop(context);
            await appModel.clearMessages();

            mediaType.refreshTab();
          },
        ),
        TextButton(
          child: Text(t.dialog_cancel),
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );

    await showDialog(
      context: context,
      builder: (context) => alertDialog,
    );
  }

  @override
  BasePage buildHistoryPage({MediaItem? item}) {
    return const ReaderChatgptPage();
  }
}
