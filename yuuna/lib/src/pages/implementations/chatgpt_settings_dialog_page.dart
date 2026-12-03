import 'package:flutter/material.dart';
import 'package:spaces/spaces.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// The content of the dialog used for managing the AI chat settings: which
/// service to use, and the API key for each.
class ChatgptSettingsDialogPage extends BasePage {
  /// Create an instance of this page.
  const ChatgptSettingsDialogPage({super.key});

  @override
  BasePageState createState() => _ChatgptSettingsDialogPageState();
}

class _ChatgptSettingsDialogPageState extends BasePageState {
  ReaderChatgptSource get source => ReaderChatgptSource.instance;

  late final Map<LlmProvider, TextEditingController> _apiKeyControllers;
  final ScrollController _contentController = ScrollController();

  @override
  void initState() {
    super.initState();

    _apiKeyControllers = {
      for (final LlmProvider provider in LlmProvider.values)
        provider: TextEditingController(text: source.getApiKey(provider) ?? ''),
    };
  }

  @override
  void dispose() {
    for (final TextEditingController controller in _apiKeyControllers.values) {
      controller.dispose();
    }
    _contentController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      contentPadding: MediaQuery.of(context).orientation == Orientation.portrait
          ? Spacing.of(context).insets.exceptBottom.big
          : Spacing.of(context).insets.exceptBottom.normal.copyWith(
                left: Spacing.of(context).spaces.semiBig,
                right: Spacing.of(context).spaces.semiBig,
              ),
      actionsPadding: Spacing.of(context).insets.exceptBottom.normal.copyWith(
            left: Spacing.of(context).spaces.normal,
            right: Spacing.of(context).spaces.normal,
            bottom: Spacing.of(context).spaces.normal,
            top: Spacing.of(context).spaces.extraSmall,
          ),
      content: buildContent(),
      actions: actions,
    );
  }

  List<Widget> get actions => [
        buildCloseButton(),
      ];

  Widget buildCloseButton() {
    return TextButton(
      child: Text(t.dialog_close),
      onPressed: () => Navigator.pop(context),
    );
  }

  Widget buildContent() {
    return RawScrollbar(
      thickness: 3,
      thumbVisibility: true,
      controller: _contentController,
      child: SizedBox(
        width: MediaQuery.of(context).size.width * (1 / 3),
        child: SingleChildScrollView(
          controller: _contentController,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              buildProviderDropdown(),
              for (final LlmProvider provider in LlmProvider.values) ...[
                const Space.normal(),
                buildApiKeyField(provider),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget buildProviderDropdown() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t.llm_provider,
          style: TextStyle(
            fontSize: 10,
            color: theme.unselectedWidgetColor,
          ),
        ),
        JidoujishoDropdown<LlmProvider>(
          options: LlmProvider.values,
          initialOption: source.provider,
          generateLabel: (provider) => '${provider.label} (${provider.model})',
          onChanged: (provider) {
            if (provider != null) {
              source.setProvider(provider);
            }
          },
        ),
      ],
    );
  }

  Widget buildApiKeyField(LlmProvider provider) {
    return TextField(
      onChanged: (value) {
        source.setApiKey(provider, value.trim());
      },
      controller: _apiKeyControllers[provider],
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        floatingLabelBehavior: FloatingLabelBehavior.always,
        labelText: t.llm_api_key(provider: provider.label),
      ),
    );
  }
}
