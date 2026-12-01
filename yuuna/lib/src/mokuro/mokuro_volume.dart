import 'dart:convert';
import 'dart:ui';

/// The OCR data of one manga volume, as stored in a `.mokuro` file.
///
/// This is the format written by mokuro (>= 0.2) and by mokuro-bunko, and read
/// by reader.mokuro.app. Only the fields the app needs are modelled; the raw
/// JSON is not kept.
class MokuroVolumeData {
  /// Initialise this object.
  const MokuroVolumeData({
    required this.version,
    required this.title,
    required this.titleUuid,
    required this.volume,
    required this.volumeUuid,
    required this.pages,
  });

  /// Parse a decoded `.mokuro` JSON object.
  factory MokuroVolumeData.fromJson(Map<String, dynamic> json) {
    return MokuroVolumeData(
      version: (json['version'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      titleUuid: (json['title_uuid'] ?? '').toString(),
      volume: (json['volume'] ?? '').toString(),
      volumeUuid: (json['volume_uuid'] ?? '').toString(),
      pages: ((json['pages'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => MokuroPage.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }

  /// Parse the text of a `.mokuro` file.
  factory MokuroVolumeData.parse(String source) {
    return MokuroVolumeData.fromJson(
        jsonDecode(source) as Map<String, dynamic>);
  }

  /// The mokuro version that produced the file.
  final String version;

  /// Series title.
  final String title;

  /// Series identifier shared by every volume of a series.
  final String titleUuid;

  /// Volume title.
  final String volume;

  /// Volume identifier. reader.mokuro.app keys reading progress by this.
  final String volumeUuid;

  /// Pages in reading order.
  final List<MokuroPage> pages;

  /// Total number of characters of OCR text, as the reader counts them.
  int get charCount => pages.fold(0, (sum, page) => sum + page.charCount);

  /// Characters on pages before [pageIndex] plus that page, matching the
  /// reader's cumulative `chars` figure for a progress of `pageIndex + 1`.
  int charsUpToPage(int pageIndex) {
    int sum = 0;
    for (int i = 0; i <= pageIndex && i < pages.length; i++) {
      sum += pages[i].charCount;
    }
    return sum;
  }
}

/// One page of a `.mokuro` file.
class MokuroPage {
  /// Initialise this object.
  const MokuroPage({
    required this.imgWidth,
    required this.imgHeight,
    required this.imgPath,
    required this.blocks,
  });

  /// Parse a page object.
  factory MokuroPage.fromJson(Map<String, dynamic> json) {
    return MokuroPage(
      imgWidth: (json['img_width'] as num?)?.toDouble() ?? 0,
      imgHeight: (json['img_height'] as num?)?.toDouble() ?? 0,
      imgPath: (json['img_path'] ?? '').toString(),
      blocks: ((json['blocks'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => MokuroBlock.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }

  /// Width of the source image in pixels.
  final double imgWidth;

  /// Height of the source image in pixels.
  final double imgHeight;

  /// Path of the image relative to the volume, e.g. `001.jpg`.
  final String imgPath;

  /// Text blocks on this page.
  final List<MokuroBlock> blocks;

  /// Size of the source image.
  Size get size => Size(imgWidth, imgHeight);

  /// Number of Japanese characters on this page, as reader.mokuro.app counts
  /// them (see [MokuroBlock.charCount]).
  int get charCount => blocks.fold(0, (sum, block) => sum + block.charCount);
}

/// A block of OCR text: a speech bubble or caption, one or more lines.
class MokuroBlock {
  /// Initialise this object.
  const MokuroBlock({
    required this.box,
    required this.vertical,
    required this.fontSize,
    required this.lines,
    required this.lineCoords,
  });

  /// Parse a block object.
  factory MokuroBlock.fromJson(Map<String, dynamic> json) {
    List<double> box = ((json['box'] as List?) ?? [0, 0, 0, 0])
        .map((e) => (e as num).toDouble())
        .toList();
    while (box.length < 4) {
      box.add(0);
    }

    List<List<Offset>>? lineCoords;
    final rawCoords = json['lines_coords'];
    if (rawCoords is List) {
      lineCoords = rawCoords.whereType<List>().map((quad) {
        return quad.whereType<List>().where((p) => p.length >= 2).map((p) {
          return Offset((p[0] as num).toDouble(), (p[1] as num).toDouble());
        }).toList();
      }).toList();
    }

    return MokuroBlock(
      box: Rect.fromLTRB(box[0], box[1], box[2], box[3]),
      vertical: json['vertical'] == true,
      fontSize: (json['font_size'] as num?)?.toDouble() ?? 0,
      lines: ((json['lines'] as List?) ?? []).map((e) => e.toString()).toList(),
      lineCoords: lineCoords,
    );
  }

  /// Bounding box in source-image pixels.
  final Rect box;

  /// Whether the text runs top to bottom (columns right to left).
  final bool vertical;

  /// Estimated font size in source-image pixels.
  final double fontSize;

  /// Lines of text, in reading order.
  final List<String> lines;

  /// Optional per-line quadrilaterals in source-image pixels, one per line.
  final List<List<Offset>>? lineCoords;

  /// The block's text with lines joined, as used for card sentences.
  String get text => lines.join();

  /// Number of Japanese characters in this block: kana, kanji and a few
  /// marks, the same set reader.mokuro.app's `countChars` (from ッツ Reader)
  /// counts. Latin letters, digits and punctuation don't count, so the
  /// `chars` figures synced to the reader match its own.
  int get charCount =>
      lines.fold(0, (sum, line) => sum + _japaneseChar.allMatches(line).length);

  static final RegExp _japaneseChar = RegExp(
    r'[○◯々-〇〻ぁ-ゖゝ-ゞァ-ヺー\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}]',
    unicode: true,
  );

  /// Bounding rectangle of line [index] in source-image pixels. Uses
  /// `lines_coords` when available, otherwise splits the block box evenly.
  Rect lineRect(int index) {
    final coords = lineCoords;
    if (coords != null &&
        coords.length == lines.length &&
        index < coords.length &&
        coords[index].isNotEmpty) {
      final points = coords[index];
      double left = points.first.dx, right = points.first.dx;
      double top = points.first.dy, bottom = points.first.dy;
      for (final p in points) {
        if (p.dx < left) left = p.dx;
        if (p.dx > right) right = p.dx;
        if (p.dy < top) top = p.dy;
        if (p.dy > bottom) bottom = p.dy;
      }
      return Rect.fromLTRB(left, top, right, bottom);
    }

    final count = lines.isEmpty ? 1 : lines.length;
    if (vertical) {
      // Columns run right to left.
      final width = box.width / count;
      final right = box.right - width * index;
      return Rect.fromLTRB(right - width, box.top, right, box.bottom);
    } else {
      final height = box.height / count;
      final top = box.top + height * index;
      return Rect.fromLTRB(box.left, top, box.right, top + height);
    }
  }
}
