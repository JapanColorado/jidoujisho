import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' as gestures show Drag;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:spaces/spaces.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// The native manga reader for [ReaderMokuroSource]: paged, pinch-zoomable,
/// right-to-left aware, with single/dual page spreads. Tapping OCR text looks
/// it up in the dictionary; progress is written in reader.mokuro.app's format
/// and synced through Google Drive.
class MokuroReaderPage extends BaseSourcePage {
  /// Create an instance of this page.
  const MokuroReaderPage({
    required super.item,
    super.key,
  });

  @override
  BaseSourcePageState createState() => _MokuroReaderPageState();
}

/// What is highlighted after a lookup: a character range of one block.
class _Highlight {
  const _Highlight({
    required this.pageIndex,
    required this.blockIndex,
    required this.start,
    required this.length,
  });

  final int pageIndex;
  final int blockIndex;
  final int start;
  final int length;
}

class _MokuroReaderPageState extends BaseSourcePageState<MokuroReaderPage>
    with WidgetsBindingObserver {
  ReaderMokuroSource get source => ReaderMokuroSource.instance;
  MokuroReaderSettings get settings => MokuroReaderSettings.instance;

  LocalMokuroVolume? _volume;
  MokuroVolumeData? _data;
  bool _loading = true;

  PageController? _pageController;
  List<List<int>> _spreads = [];
  int _spreadIndex = 0;

  /// The first page (in reading order) of the spread on screen.
  int _pageIndex = 0;

  bool _chromeVisible = false;
  bool _zoomed = false;
  final TransformationController _zoomController = TransformationController();
  _Highlight? _highlight;
  bool _isRecursiveSearching = false;
  Orientation? _orientation;
  String _layoutKey = '';

  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    settings.addListener(_onSettingsChanged);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_onSettingsChanged);
    _pageController?.dispose();
    _zoomController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused) {
      MokuroSyncService.instance.flush();
    } else if (state == AppLifecycleState.resumed) {
      _focusNode.requestFocus();
    }
  }

  Future<void> _load() async {
    final volume = source.volumeForItem(widget.item);
    if (volume == null) {
      setState(() => _loading = false);
      return;
    }
    final data = await MokuroLibrary.instance.loadVolumeData(volume);
    if (!mounted) {
      return;
    }
    final progress =
        MokuroVolumeDataStore.instance.progressFor(volume.volumeUuid);
    final start = progress?.pageIndex ?? 0;
    setState(() {
      _volume = volume;
      _data = data;
      _pageIndex = start.clamp(0, math.max(0, volume.pageCount - 1));
      _loading = false;
    });
    MokuroVolumeDataStore.instance.markVolumeAdded(volume);
  }

  void _onSettingsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  // ---------------------------------------------------------------------------
  // Layout

  bool get _rightToLeft => _volume == null
      ? settings.rightToLeft
      : settings.rightToLeftFor(_volume!.volumeUuid);

  bool _isDual(Orientation orientation) {
    switch (settings.pageViewMode) {
      case MokuroPageViewMode.single:
        return false;
      case MokuroPageViewMode.dual:
        return true;
      case MokuroPageViewMode.auto:
        return orientation == Orientation.landscape;
    }
  }

  bool _isWide(int index) {
    final page = _data!.pages[index];
    return page.imgWidth > 0 && page.imgWidth > page.imgHeight;
  }

  List<List<int>> _computeSpreads({required bool dual, required bool hasCover}) {
    final count = _volume!.pageCount;
    if (!dual) {
      return [for (int i = 0; i < count; i++) [i]];
    }
    final out = <List<int>>[];
    int i = 0;
    if (hasCover && count > 0) {
      out.add([0]);
      i = 1;
    }
    while (i < count) {
      if (i + 1 < count && !_isWide(i) && !_isWide(i + 1)) {
        out.add([i, i + 1]);
        i += 2;
      } else {
        out.add([i]);
        i += 1;
      }
    }
    return out;
  }

  /// Recompute spreads when orientation or page settings change, keeping the
  /// current page on screen.
  void _ensureLayout(Orientation orientation) {
    final dual = _isDual(orientation);
    final hasCover = settings.hasCoverFor(_volume!.volumeUuid);
    final key = '$dual:$hasCover:$_rightToLeft';
    if (key == _layoutKey && _pageController != null) {
      return;
    }
    _layoutKey = key;
    _swipe?.cancel();
    _swipe = null;
    _spreads = _computeSpreads(dual: dual, hasCover: hasCover);
    _spreadIndex = _spreads.indexWhere((s) => s.contains(_pageIndex));
    if (_spreadIndex < 0) {
      _spreadIndex = 0;
    }
    _pageIndex = _spreads[_spreadIndex].first;
    final old = _pageController;
    _pageController = PageController(initialPage: _spreadIndex);
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  // ---------------------------------------------------------------------------
  // Navigation and progress

  void _onSpreadChanged(int index) {
    clearDictionaryResult();
    setState(() {
      _spreadIndex = index;
      _pageIndex = _spreads[index].first;
      _zoomed = false;
      _zoomController.value = Matrix4.identity();
    });
    _saveProgress();
    _precacheAround(index);
  }

  void _precacheAround(int index) {
    for (final i in [index + 1, index + 2, index - 1]) {
      if (i < 0 || i >= _spreads.length) {
        continue;
      }
      for (final p in _spreads[i]) {
        precacheImage(
            FileImage(MokuroLibrary.instance.pageFile(_volume!, p)), context);
      }
    }
  }

  void _saveProgress() {
    final volume = _volume;
    if (volume == null) {
      return;
    }
    MokuroVolumeDataStore.instance
        .recordPage(volume: volume, pageIndex: _pageIndex);
    final item = widget.item;
    if (item != null) {
      // The 1-based page, as [ReaderMokuroSource.mediaItemForVolume] builds
      // it: the history progress bar is position / duration, and a 0-based
      // index left the last page of a volume looking unfinished.
      item.position = MokuroVolumeDataStore.instance
              .progressFor(volume.volumeUuid)
              ?.page ??
          _pageIndex + 1;
      item.duration = volume.pageCount;
      appModel.updateMediaItem(item);
    }
  }

  void _goToSpread(int index) {
    if (index < 0 || index >= _spreads.length || _pageController == null) {
      if (index >= _spreads.length) {
        Fluttertoast.showToast(msg: 'End of volume');
      }
      return;
    }
    _pageController!.jumpToPage(index);
  }

  void _next() => _goToSpread(_spreadIndex + 1);
  void _previous() => _goToSpread(_spreadIndex - 1);

  /// Turn towards the left edge of the screen: forwards in right-to-left
  /// reading.
  void _turnLeft() => _rightToLeft ? _next() : _previous();
  void _turnRight() => _rightToLeft ? _previous() : _next();

  // ---------------------------------------------------------------------------
  // Taps and lookups

  void _onBackgroundTap(Offset global) {
    if (isDictionaryShown) {
      clearDictionaryResult();
      return;
    }
    final width = MediaQuery.of(context).size.width;
    if (global.dx < width * 0.3) {
      _turnLeft();
    } else if (global.dx > width * 0.7) {
      _turnRight();
    } else {
      setState(() => _chromeVisible = !_chromeVisible);
    }
  }

  /// Find the block under [pos] (source-image pixels), topmost first.
  int? _hitBlock(MokuroPage page, Offset pos) {
    for (int i = page.blocks.length - 1; i >= 0; i--) {
      final block = page.blocks[i];
      final pad = math.max(4.0, block.fontSize * 0.2);
      if (block.box.inflate(pad).contains(pos)) {
        return i;
      }
    }
    return null;
  }

  /// Rectangle of character [charIndex] of line [lineIndex] in image pixels.
  Rect _charRect(MokuroBlock block, int lineIndex, int charIndex) {
    final line = block.lines[lineIndex];
    final rect = block.lineRect(lineIndex);
    final len = math.max(1, line.length);
    final hasCoords = block.lineCoords != null &&
        block.lineCoords!.length == block.lines.length;
    if (block.vertical) {
      final step = hasCoords || block.fontSize <= 0
          ? rect.height / len
          : math.min(block.fontSize, rect.height / len);
      final top = rect.top + step * charIndex;
      return Rect.fromLTRB(rect.left, top, rect.right, top + step);
    } else {
      final step = hasCoords || block.fontSize <= 0
          ? rect.width / len
          : math.min(block.fontSize, rect.width / len);
      final left = rect.left + step * charIndex;
      return Rect.fromLTRB(left, rect.top, left + step, rect.bottom);
    }
  }

  /// Map a point inside [block] to an offset into `block.lines.join()`.
  int _offsetAt(MokuroBlock block, Offset pos) {
    if (block.lines.isEmpty) {
      return 0;
    }
    int bestLine = 0;
    double bestDistance = double.infinity;
    for (int i = 0; i < block.lines.length; i++) {
      final r = block.lineRect(i);
      final double distance = block.vertical
          ? (pos.dx < r.left
              ? r.left - pos.dx
              : (pos.dx > r.right ? pos.dx - r.right : 0))
          : (pos.dy < r.top
              ? r.top - pos.dy
              : (pos.dy > r.bottom ? pos.dy - r.bottom : 0));
      if (distance < bestDistance) {
        bestDistance = distance;
        bestLine = i;
      }
    }

    final line = block.lines[bestLine];
    int charIndex = 0;
    for (int c = 0; c < line.length; c++) {
      final r = _charRect(block, bestLine, c);
      final edge = block.vertical ? r.bottom : r.right;
      final p = block.vertical ? pos.dy : pos.dx;
      charIndex = c;
      if (p <= edge) {
        break;
      }
    }

    int offset = 0;
    for (int i = 0; i < bestLine; i++) {
      offset += block.lines[i].length;
    }
    return offset + charIndex;
  }

  JidoujishoPopupPosition _popupPosition(Offset global) {
    final size = MediaQuery.of(context).size;
    if (MediaQuery.of(context).orientation == Orientation.portrait) {
      return global.dy < size.height * 0.5
          ? JidoujishoPopupPosition.bottomHalf
          : JidoujishoPopupPosition.topHalf;
    }
    return global.dx < size.width / 2
        ? JidoujishoPopupPosition.rightHalf
        : JidoujishoPopupPosition.leftHalf;
  }

  void _onPageTap(int pageIndex, Offset imagePos, Offset global) {
    final page = _data!.pages[pageIndex];
    final blockIndex = _hitBlock(page, imagePos);
    if (blockIndex == null) {
      _onBackgroundTap(global);
      return;
    }
    _lookup(pageIndex, blockIndex, imagePos, global);
  }

  Future<void> _lookup(
      int pageIndex, int blockIndex, Offset imagePos, Offset global) async {
    final block = _data!.pages[pageIndex].blocks[blockIndex];
    final text = block.lines.join();
    if (text.trim().isEmpty) {
      return;
    }
    int index = _offsetAt(block, imagePos).clamp(0, text.length - 1);

    // Don't start a search on the low half of a surrogate pair.
    if (index > 0 &&
        text.codeUnitAt(index) >= 0xDC00 &&
        text.codeUnitAt(index) <= 0xDFFF) {
      index -= 1;
    }

    final language = appModel.targetLanguage;
    final searchTerm =
        language.getSearchTermFromIndex(text: text, index: index);
    if (searchTerm.trim().isEmpty) {
      clearDictionaryResult();
      return;
    }
    final whitespaceOffset = searchTerm.length - searchTerm.trimLeft().length;
    final int start =
        language.getStartingIndex(text: text, index: index) + whitespaceOffset;
    int length = language.getGuessHighlightLength(searchTerm: searchTerm);

    source.setExtraData(
        MokuroLibrary.instance.pageFile(_volume!, pageIndex).path);
    if (settings.highlightOnTap) {
      setState(() {
        _highlight = _Highlight(
            pageIndex: pageIndex,
            blockIndex: blockIndex,
            start: start,
            length: length);
      });
    }

    final bool shown = await searchDictionaryResult(
      searchTerm: searchTerm,
      position: _popupPosition(global),
    );
    if (!shown || !mounted) {
      return;
    }

    length = language.getFinalHighlightLength(
      result: currentResult,
      searchTerm: searchTerm,
    );
    final int end = math.min(text.length, start + math.max(1, length));
    source.setCurrentSentence(
      selection: JidoujishoTextSelection(
        text: text,
        range: TextRange(start: start, end: end),
      ),
    );
    if (settings.highlightOnTap && currentResult != null) {
      setState(() {
        _highlight = _Highlight(
            pageIndex: pageIndex,
            blockIndex: blockIndex,
            start: start,
            length: end - start);
      });
    }
  }

  void _onPageLongPress(int pageIndex, Offset imagePos) {
    final page = _data!.pages[pageIndex];
    final blockIndex = _hitBlock(page, imagePos);
    if (blockIndex == null) {
      return;
    }
    final text = page.blocks[blockIndex].lines.join();
    Clipboard.setData(ClipboardData(text: text));
    Fluttertoast.showToast(msg: 'Copied: $text');
  }

  @override
  void clearDictionaryResult() {
    super.clearDictionaryResult();
    if (_highlight != null && mounted) {
      setState(() => _highlight = null);
    }
  }

  @override
  void onSearch(String searchTerm, {String? sentence = ''}) async {
    _isRecursiveSearching = true;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await appModel.openRecursiveDictionarySearch(
      searchTerm: searchTerm,
      killOnPop: false,
    );
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _isRecursiveSearching = false;
    _focusNode.requestFocus();
  }

  @override
  void onCreatorClose() {
    _focusNode.unfocus();
    _focusNode.requestFocus();
  }

  // ---------------------------------------------------------------------------
  // Leaving

  @override
  Future<void> onSourcePagePop() async {
    _saveProgress();
    // Not awaited: the flush saves locally and then does a Drive round trip
    // (several requests, with retries when offline). Waiting for it here left
    // the back button dead for seconds. The sync service outlives this page.
    unawaited(MokuroSyncService.instance.flush());
  }

  /// Back closes the popup first, then leaves without a confirmation dialog:
  /// progress is saved on every page turn.
  @override
  Future<bool> onWillPop() async {
    if (isDictionaryShown) {
      clearDictionaryResult();
      return false;
    }
    if (_chromeVisible) {
      setState(() => _chromeVisible = false);
      return false;
    }
    await onSourcePagePop();
    final mediaSource = appModel.currentMediaSource;
    if (mediaSource != null) {
      unawaited(appModel.closeMedia(
        ref: ref,
        mediaSource: mediaSource,
        item: widget.item,
      ));
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Build

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!(ModalRoute.of(context)?.isCurrent ?? false) ||
        !settings.volumeKeysTurnPages ||
        event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final up = event.logicalKey == LogicalKeyboardKey.audioVolumeUp;
    final down = event.logicalKey == LogicalKeyboardKey.audioVolumeDown;
    if (!up && !down) {
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return KeyEventResult.handled;
    }
    if (isDictionaryShown) {
      clearDictionaryResult();
      return KeyEventResult.handled;
    }
    final forward = settings.volumeKeysInverted ? up : down;
    forward ? _next() : _previous();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final orientation = MediaQuery.of(context).orientation;
    if (_orientation != orientation) {
      if (_orientation != null) {
        clearDictionaryResult();
      }
      _orientation = orientation;
    }

    return Focus(
      autofocus: true,
      focusNode: _focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (hasFocus) {
        if (!hasFocus &&
            settings.volumeKeysTurnPages &&
            (ModalRoute.of(context)?.isCurrent ?? false) &&
            !appModel.isCreatorOpen &&
            !_isRecursiveSearching) {
          _focusNode.requestFocus();
        }
      },
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) {
            return;
          }
          final navigator = Navigator.of(context);
          if (await onWillPop()) {
            navigator.pop();
          }
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          resizeToAvoidBottomInset: false,
          body: _buildBody(orientation),
        ),
      ),
    );
  }

  Widget _buildBody(Orientation orientation) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_volume == null || _data == null) {
      return _buildMissing();
    }
    if (_volume!.pageCount == 0) {
      return _buildMessage('This volume has no pages.');
    }

    _ensureLayout(orientation);

    return Stack(
      fit: StackFit.expand,
      children: [
        _buildPager(),
        if (settings.showPageNumber && !_chromeVisible) _buildPageNumber(),
        _buildChrome(),
        Padding(
          padding: Spacing.of(context).insets.onlyTop.extraBig * 1.5,
          child: buildDictionary(),
        ),
      ],
    );
  }

  Widget _buildPageNumber() {
    final spread = _spreads[_spreadIndex];
    final label = spread.length == 1
        ? '${spread.first + 1}'
        : '${spread.first + 1}–${spread.last + 1}';
    return Positioned(
      bottom: 6,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Center(
          child: Text(
            '$label / ${_volume!.pageCount}',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 11,
              shadows: [Shadow(blurRadius: 3)],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMissing() {
    return _buildMessage(
      'This volume is no longer on the device.\n'
      'Download it again from the catalog or Google Drive.',
    );
  }

  Widget _buildMessage(String message) {
    return SafeArea(
      child: Stack(
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70),
              ),
            ),
          ),
          Positioned(
            left: 4,
            top: 4,
            child: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () async {
                final navigator = Navigator.of(context);
                if (await onWillPop()) {
                  navigator.pop();
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPager() {
    // One InteractiveViewer wraps the whole pager and owns every touch: a
    // single finger drives the page swipe by hand ([_onSwipeStart]), two
    // fingers zoom. The pager has no drag recogniser of its own, so a pinch
    // can't lose the gesture arena to a page drag when one thumb lands and
    // moves before the other. It sits outside the pager because a scrolling
    // pager ignores pointers on its children, which would hide the second
    // finger from a per-page viewer.
    return InteractiveViewer(
      transformationController: _zoomController,
      minScale: 1,
      maxScale: 5,
      onInteractionStart: _onSwipeStart,
      onInteractionUpdate: (details) {
        _updateZoomed();
        _onSwipeUpdate(details);
      },
      onInteractionEnd: (details) {
        _updateZoomed();
        _onSwipeEnd(details);
      },
      child: PageView.builder(
        key: ValueKey(_layoutKey),
        controller: _pageController,
        reverse: _rightToLeft,
        physics: const NeverScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        itemCount: _spreads.length,
        onPageChanged: _onSpreadChanged,
        itemBuilder: (context, index) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) => _onBackgroundTap(details.globalPosition),
            child: Center(child: _buildSpread(_spreads[index])),
          );
        },
      ),
    );
  }

  void _updateZoomed() {
    final zoomed = _zoomController.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) {
      setState(() => _zoomed = zoomed);
    }
  }

  // ---------------------------------------------------------------------------
  // Swipe paging, driven by the pager's InteractiveViewer gesture

  gestures.Drag? _swipe;
  int _swipeStartSpread = 0;

  void _onSwipeStart(ScaleStartDetails details) {
    _swipe?.cancel();
    _swipe = null;
    final controller = _pageController;
    if (_zoomed ||
        details.pointerCount > 1 ||
        controller == null ||
        !controller.hasClients) {
      return;
    }
    _swipeStartSpread = _spreadIndex;
    late final gestures.Drag drag;
    drag = controller.position.drag(
      DragStartDetails(
        globalPosition: details.focalPoint,
        localPosition: details.localFocalPoint,
        sourceTimeStamp: details.sourceTimeStamp,
      ),
      () {
        if (identical(_swipe, drag)) {
          _swipe = null;
        }
      },
    );
    _swipe = drag;
  }

  void _onSwipeUpdate(ScaleUpdateDetails details) {
    final swipe = _swipe;
    if (swipe == null) {
      return;
    }
    if (details.pointerCount > 1) {
      _cancelSwipe();
      return;
    }
    final dx = details.focalPointDelta.dx;
    swipe.update(DragUpdateDetails(
      globalPosition: details.focalPoint,
      localPosition: details.localFocalPoint,
      delta: Offset(dx, 0),
      primaryDelta: dx,
      sourceTimeStamp: details.sourceTimeStamp,
    ));
  }

  /// A second finger joined a swipe: it's a pinch, not a page turn. Put the
  /// page back and let the InteractiveViewer zoom.
  void _cancelSwipe() {
    final swipe = _swipe;
    _swipe = null;
    swipe?.cancel();
    final controller = _pageController;
    if (controller != null && controller.hasClients) {
      controller.animateToPage(
        _swipeStartSpread,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    }
  }

  void _onSwipeEnd(ScaleEndDetails details) {
    final swipe = _swipe;
    if (swipe == null) {
      return;
    }
    if (details.pointerCount > 0) {
      // Fingers are still down, so a second finger joined: a pinch.
      _cancelSwipe();
      return;
    }
    _swipe = null;
    // A slow drag settles on whichever page is mostly on screen instead of
    // flicking onwards; only a real flick turns the page early.
    var vx = details.velocity.pixelsPerSecond.dx;
    if (vx.abs() < 300) {
      vx = 0;
    }
    swipe.end(DragEndDetails(
      velocity: Velocity(pixelsPerSecond: Offset(vx, 0)),
      primaryVelocity: vx,
    ));
  }

  Widget _buildSpread(List<int> pages) {
    final ordered = _rightToLeft ? pages.reversed.toList() : pages;
    if (ordered.length == 1) {
      return _buildPage(ordered.first);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (final p in ordered) Flexible(child: _buildPage(p)),
      ],
    );
  }

  Widget _buildPage(int index) {
    final page = _data!.pages[index];
    final file = MokuroLibrary.instance.pageFile(_volume!, index);
    final image = Image.file(
      file,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (context, error, stack) => const Center(
        child: Icon(Icons.broken_image_outlined, color: Colors.white38),
      ),
    );

    if (page.imgWidth <= 0 || page.imgHeight <= 0) {
      return image;
    }

    return AspectRatio(
      aspectRatio: page.imgWidth / page.imgHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = constraints.maxWidth / page.imgWidth;
          final highlight =
              _highlight?.pageIndex == index ? _highlight : null;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) =>
                _onPageTap(index, d.localPosition / scale, d.globalPosition),
            onLongPressStart: (d) =>
                _onPageLongPress(index, d.localPosition / scale),
            child: Stack(
              fit: StackFit.expand,
              children: [
                image,
                if (settings.showTextBoxBorders || highlight != null)
                  CustomPaint(
                    painter: _OverlayPainter(
                      page: page,
                      scale: scale,
                      showBorders: settings.showTextBoxBorders,
                      highlightRects: highlight == null
                          ? const []
                          : _highlightRects(page, highlight),
                      highlightColor: theme.colorScheme.primary,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Image-pixel rectangles of the highlighted characters.
  List<Rect> _highlightRects(MokuroPage page, _Highlight highlight) {
    if (highlight.blockIndex >= page.blocks.length) {
      return const [];
    }
    final block = page.blocks[highlight.blockIndex];
    final rects = <Rect>[];
    int offset = 0;
    for (int line = 0; line < block.lines.length; line++) {
      final len = block.lines[line].length;
      for (int c = 0; c < len; c++) {
        final k = offset + c;
        if (k >= highlight.start && k < highlight.start + highlight.length) {
          rects.add(_charRect(block, line, c));
        }
      }
      offset += len;
    }
    return rects;
  }

  Widget _buildChrome() {
    final volume = _volume!;
    final pageCount = volume.pageCount;
    final spread = _spreads[_spreadIndex];
    final pageLabel = spread.length == 1
        ? '${spread.first + 1}'
        : '${spread.first + 1}–${spread.last + 1}';

    return IgnorePointer(
      ignoring: !_chromeVisible,
      child: AnimatedOpacity(
        opacity: _chromeVisible ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: Column(
          children: [
            Material(
              color: Colors.black.withValues(alpha: 0.75),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: t.back,
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      onPressed: () async {
                        final navigator = Navigator.of(context);
                        setState(() => _chromeVisible = false);
                        if (await onWillPop()) {
                          navigator.pop();
                        }
                      },
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            volume.volumeTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w500),
                          ),
                          Text(
                            volume.seriesTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    if (!volume.hasOcr)
                      const Tooltip(
                        message: 'No OCR text for this volume',
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          child: Icon(Icons.text_fields_outlined,
                              color: Colors.white38),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Reader settings',
                      icon: const Icon(Icons.tune, color: Colors.white),
                      onPressed: () => showDialog(
                        context: context,
                        builder: (context) =>
                            MokuroSettingsDialogPage(volume: volume),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            Material(
              color: Colors.black.withValues(alpha: 0.75),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(
                    children: [
                      Text(
                        '$pageLabel / $pageCount',
                        style: const TextStyle(color: Colors.white),
                      ),
                      Expanded(
                        child: Directionality(
                          textDirection: _rightToLeft
                              ? TextDirection.rtl
                              : TextDirection.ltr,
                          child: Slider(
                            value: _spreadIndex.toDouble(),
                            min: 0,
                            max: math.max(1, _spreads.length - 1).toDouble(),
                            divisions: math.max(1, _spreads.length - 1),
                            label: pageLabel,
                            onChanged: _spreads.length <= 1
                                ? null
                                : (v) => _goToSpread(v.round()),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints text-box outlines and the lookup highlight over a page.
class _OverlayPainter extends CustomPainter {
  _OverlayPainter({
    required this.page,
    required this.scale,
    required this.showBorders,
    required this.highlightRects,
    required this.highlightColor,
  });

  final MokuroPage page;
  final double scale;
  final bool showBorders;
  final List<Rect> highlightRects;
  final Color highlightColor;

  Rect _scaled(Rect r) => Rect.fromLTRB(
      r.left * scale, r.top * scale, r.right * scale, r.bottom * scale);

  @override
  void paint(Canvas canvas, Size size) {
    if (showBorders) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = highlightColor.withValues(alpha: 0.6);
      for (final block in page.blocks) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(_scaled(block.box), const Radius.circular(3)),
          paint,
        );
      }
    }
    if (highlightRects.isNotEmpty) {
      final paint = Paint()..color = highlightColor.withValues(alpha: 0.35);
      for (final r in highlightRects) {
        canvas.drawRect(_scaled(r), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter old) =>
      old.page != page ||
      old.scale != scale ||
      old.showBorders != showBorders ||
      old.highlightRects != highlightRects ||
      old.highlightColor != highlightColor;
}
