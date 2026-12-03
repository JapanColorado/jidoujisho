import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_floating_search_bar/material_floating_search_bar.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/models.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A media source that allows the user to fetch lyrics from Google.
class ReaderWebsocketSource extends ReaderMediaSource {
  /// Define this media source.
  ReaderWebsocketSource._privateConstructor()
      : super(
          uniqueKey: 'reader_websocket',
          sourceName: 'WebSocket',
          description: 'Select and mine text received from a WebSocket server.',
          icon: Icons.webhook,
          implementsSearch: false,
          implementsHistory: false,
        );

  /// Get the singleton instance of this media type.
  static ReaderWebsocketSource get instance => _instance;

  static final ReaderWebsocketSource _instance =
      ReaderWebsocketSource._privateConstructor();

  /// Current server address.
  String? get serverAddress => _serverAddress;
  String? _serverAddress;

  /// List of received messages from the server.
  List<String> messages = [];

  /// Connect to the server at [address] and collect the text it sends.
  void setServerAddress({
    required String address,
  }) {
    _channel?.sink.close();

    final WebSocketChannel channel = WebSocketChannel.connect(
      Uri.parse(address),
    );
    _channel = channel;

    channel.stream.listen((message) {
      // Events of a connection that has since been replaced or closed by
      // the user are of no interest.
      if (!identical(_channel, channel) || message is! String) {
        return;
      }

      messages.add(message);
      _controller.add(null);
    }, onError: (_) {
      if (!identical(_channel, channel)) {
        return;
      }

      clearServerAddress();
      mediaType.refreshTab();
    }, onDone: () {
      if (!identical(_channel, channel)) {
        return;
      }

      // The server closed the connection. Nothing handled this, so the
      // source went on showing itself as connected for good. The text
      // already received stays on screen; the connect button goes back to
      // offering a connection.
      _channel = null;
      _controller.add(null);
      mediaType.refreshTab();
    });
  }

  /// Clear server action.
  void clearServerAddress() {
    _controller.add(null);
    messages = [];
    _channel?.sink.close();
    _channel = null;
  }

  /// Communicates override changes.

  WebSocketChannel? _channel;

  @override
  Future<void> onSearchBarTap({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) async {}

  /// Communicates  changes.
  Stream<void> get stream => _controller.stream;
  final StreamController<void> _controller = StreamController.broadcast();

  @override
  Future<void> onSourceExit({
    required AppModel appModel,
    required WidgetRef ref,
  }) async {}

  @override
  BaseSourcePage buildLaunchPage({
    MediaItem? item,
  }) {
    throw UnsupportedError('WebSocket source does not launch any page');
  }

  @override
  List<Widget> getActions({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return [
      if (isActive || messages.isNotEmpty)
        buildClearButton(
          context: context,
          ref: ref,
          appModel: appModel,
        ),
      buildConnectButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
    ];
  }

  @override
  BasePage buildHistoryPage({MediaItem? item}) {
    return const ReaderWebsocketPage();
  }

  /// Whether or not there is a connection to a server.
  bool get isActive => _channel != null;

  /// Menu bar action.
  Widget buildClearButton(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) {
    return FloatingSearchBarAction(
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.clear_text_title,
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
      title: Text(t.clear_text_title),
      content: Text(t.clear_text_description),
      actions: <Widget>[
        TextButton(
          child: Text(
            t.dialog_clear,
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          onPressed: () async {
            messages = [];
            _controller.add(null);

            Navigator.pop(context);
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

  /// Shows when the close button is pressed.
  void showDisconnectPrompt(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) async {
    Widget alertDialog = AlertDialog(
      title: Text(t.close_connection_title),
      content: Text(
        t.close_connection_description,
      ),
      actions: <Widget>[
        TextButton(
          child: Text(
            t.dialog_close,
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          onPressed: () async {
            clearServerAddress();
            mediaType.refreshTab();

            Navigator.pop(context);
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

  /// Menu bar action.
  Widget buildConnectButton(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) {
    return FloatingSearchBarAction(
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.connect_disconnect,
        enabledColor: isActive ? Colors.red : null,
        icon: Icons.leak_add,
        onTap: () {
          showConnectDialog(
            context: context,
            ref: ref,
            appModel: appModel,
          );
        },
      ),
    );
  }

  /// Set the last used server address.
  Future<void> setLastAddress(String address) async {
    await setPreference<String>(key: 'last_address', value: address);
  }

  /// Get the last used server address.
  String get lastAddress =>
      getPreference<String>(key: 'last_address', defaultValue: '');

  /// Dialog for menu action.
  void showConnectDialog(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) async {
    if (isActive) {
      showDisconnectPrompt(
        context: context,
        ref: ref,
        appModel: appModel,
      );
    } else {
      await showDialog(
        context: context,
        builder: (context) => WebsocketDialogPage(
          address: lastAddress,
          onConnect: (address) {
            Navigator.pop(context);
            setLastAddress(address);
            setServerAddress(
              address: address,
            );

            mediaType.refreshTab();
            _controller.add(null);
          },
        ),
      );
    }
  }
}
