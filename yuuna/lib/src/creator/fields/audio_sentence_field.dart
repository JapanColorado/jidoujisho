import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:multi_value_listenable_builder/multi_value_listenable_builder.dart';
import 'package:yuuna/creator.dart';
import 'package:yuuna/dictionary.dart';
import 'package:yuuna/models.dart';
import 'package:yuuna/utils.dart';

/// Returns audio information from context.
class AudioSentenceField extends AudioExportField {
  /// Initialise this field with the predetermined and hardset values.
  AudioSentenceField._privateConstructor()
      : super(
          uniqueKey: key,
          label: 'Sentence Audio',
          description:
              'Audio pertaining to the sentence. Text field can be used'
              ' to enter search terms for audio sources.',
          icon: Icons.queue_music,
        );

  /// Get the singleton instance of this field.
  static AudioSentenceField get instance => _instance;

  static final AudioSentenceField _instance =
      AudioSentenceField._privateConstructor();

  /// The unique key for this field.
  static const String key = 'audio_sentence';

  AudioPlayer _audioPlayer = AudioPlayer();

  final ValueNotifier<Duration> _positionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration?> _durationNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<PlayerState?> _playerStateNotifier =
      ValueNotifier<PlayerState?>(null);

  /// Build the audio player.
  Widget buildAudioPlayer() {
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          buildPlayButton(),
          buildDurationAndPosition(),
          buildSlider(),
        ],
      ),
    );
  }

  /// Buiid the audio player.
  Widget buildDisabledPlayer(BuildContext context) {
    return SizedBox(
      height: 48,
      child: IgnorePointer(
        child: Opacity(
          opacity: 0.5,
          child: Row(
            children: [
              Container(
                height: 48,
                width: 48,
                padding: const EdgeInsets.all(16),
                child: CircularProgressIndicator(
                  valueColor: AlwaysStoppedAnimation(
                      Theme.of(context).unselectedWidgetColor),
                ),
              ),
              const Text(
                '--:-- / --:--',
              ),
              Expanded(
                child: Slider(
                  value: 0,
                  thumbColor: Theme.of(context).unselectedWidgetColor,
                  onChanged: (value) {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void setAudioFile({
    required AppModel appModel,
    required CreatorModel creatorModel,
    required File file,
    String? searchTermUsed,
  }) {
    initialiseAudio(file);
    super.setAudioFile(
      appModel: appModel,
      creatorModel: creatorModel,
      file: file,
    );
  }

  final List<StreamSubscription<dynamic>> _playerSubscriptions = [];

  /// Set up audio for new file.
  ///
  /// Every file gets a new player. The player it replaces used to be left
  /// running and was never released, and the position, duration and play
  /// state on screen stayed wired to the first player ever made, so they
  /// stopped following playback once a second file had been set.
  Future<void> initialiseAudio(File file) async {
    final AudioPlayer replaced = _audioPlayer;
    final AudioPlayer player = AudioPlayer();
    _audioPlayer = player;

    await _releasePlayer(replaced);

    _playerSubscriptions
      ..add(player.durationStream.listen((duration) {
        _durationNotifier.value = duration;
      }))
      ..add(player.positionStream.listen((position) {
        _positionNotifier.value = position;
      }))
      ..add(player.playerStateStream.listen((playerState) {
        _playerStateNotifier.value = playerState;
      }));

    await player.setFilePath(file.path);
    await player.pause();
    if (identical(_audioPlayer, player)) {
      _positionNotifier.value = player.position;
      _durationNotifier.value = player.duration ?? Duration.zero;
    }
  }

  /// Stop listening to [player] and release it.
  Future<void> _releasePlayer(AudioPlayer player) async {
    for (final StreamSubscription<dynamic> subscription
        in _playerSubscriptions) {
      unawaited(subscription.cancel());
    }
    _playerSubscriptions.clear();

    try {
      await player.dispose();
    } catch (error) {
      debugPrint('$error');
    }
  }

  /// Clears this field's data. The state refresh afterwards is not performed
  /// here and should be performed by the invocation of the clear field button.
  @override
  void clearFieldState({
    required CreatorModel creatorModel,
  }) {
    _audioPlayer.stop();
    super.clearFieldState(creatorModel: creatorModel);
  }

  /// Build the play/pause button
  Widget buildPlayButton() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _playerStateNotifier,
      ],
      builder: (context, values, _) {
        PlayerState? playerState = values.elementAt(0);

        IconData iconData = Icons.play_arrow;

        if (playerState == null ||
            playerState.processingState == ProcessingState.completed) {
          iconData = Icons.play_arrow;
        } else if (playerState.playing) {
          iconData = Icons.pause;
        } else {
          iconData = Icons.play_arrow;
        }

        return IconButton(
          icon: Icon(iconData, size: 24),
          onPressed: () async {
            final AudioSession session = await AudioSession.instance;
            await session.configure(
              const AudioSessionConfiguration(
                avAudioSessionCategory: AVAudioSessionCategory.playback,
                avAudioSessionCategoryOptions:
                    AVAudioSessionCategoryOptions.duckOthers,
                avAudioSessionMode: AVAudioSessionMode.defaultMode,
                avAudioSessionRouteSharingPolicy:
                    AVAudioSessionRouteSharingPolicy.defaultPolicy,
                avAudioSessionSetActiveOptions:
                    AVAudioSessionSetActiveOptions.none,
                androidAudioAttributes: AndroidAudioAttributes(
                  contentType: AndroidAudioContentType.music,
                  usage: AndroidAudioUsage.media,
                ),
                androidAudioFocusGainType:
                    AndroidAudioFocusGainType.gainTransientMayDuck,
                androidWillPauseWhenDucked: true,
              ),
            );

            session.becomingNoisyEventStream.listen((event) async {
              await _audioPlayer.pause();
              session.setActive(false);
            });

            if (playerState == null ||
                playerState.processingState == ProcessingState.completed) {
              await _audioPlayer.seek(Duration.zero);

              session.setActive(true);
              await _audioPlayer.play();
              session.setActive(false);
            } else if (playerState.playing) {
              await _audioPlayer.pause();
              session.setActive(false);
            } else {
              session.setActive(true);
              await _audioPlayer.play();
              session.setActive(false);
            }
          },
        );
      },
    );
  }

  /// Build the player duration label.
  Widget buildDurationAndPosition() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _durationNotifier,
        _positionNotifier,
        _playerStateNotifier,
      ],
      builder: (context, values, _) {
        Duration duration = values.elementAt(0);
        Duration position = values.elementAt(1);
        PlayerState? playerState = values.elementAt(2);

        if (duration == Duration.zero) {
          return const SizedBox.shrink();
        }

        String getPositionText() {
          if (playerState == null ||
              playerState.processingState == ProcessingState.completed) {
            position = Duration.zero;
          }

          return JidoujishoTimeFormat.getVideoDurationText(position).trim();
        }

        String getDurationText() {
          return JidoujishoTimeFormat.getVideoDurationText(duration).trim();
        }

        return Text(
          '${getPositionText()} / ${getDurationText()}',
        );
      },
    );
  }

  /// Build the duration slider.
  Widget buildSlider() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _durationNotifier,
        _positionNotifier,
        _playerStateNotifier,
      ],
      builder: (context, values, _) {
        Duration duration = values.elementAt(0);
        Duration position = values.elementAt(1);
        PlayerState? playerState = values.elementAt(2);

        double sliderValue = position.inMilliseconds.toDouble();
        double max = duration.inMilliseconds.toDouble();

        if (playerState == null ||
            playerState.processingState == ProcessingState.completed) {
          sliderValue = 0;
        }

        return Expanded(
          child: Slider(
              value: sliderValue <= max ? sliderValue : 0.0,
              max: max,
              onChanged: (progress) {
                _audioPlayer.seek(Duration(milliseconds: progress.floor()));
              }),
        );
      },
    );
  }

  @override
  String? onCreatorOpenAction({
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required DictionaryHeading heading,
    required bool creatorJustLaunched,
    required String? dictionaryName,
  }) {
    return null;
  }

  @override
  Widget buildTopWidget({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required Orientation orientation,
  }) {
    if (isSearching) {
      return buildDisabledPlayer(context);
    }

    if (!showWidget) {
      if (orientation == Orientation.landscape) {
        return const SizedBox(height: 24);
      } else {
        return const SizedBox.shrink();
      }
    }

    return buildAudioPlayer();
  }

  // Executed on close of the creator screen.
  @override
  void onCreatorClose() async {
    await _releasePlayer(_audioPlayer);
    _playerStateNotifier.value = null;
  }
}
