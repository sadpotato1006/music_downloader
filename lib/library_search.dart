import 'package:lpinyin/lpinyin.dart';

import 'models.dart';

class LibrarySearch {
  const LibrarySearch._();

  static bool matchesDownloadedTrack(
    DownloadedTrack track,
    String query, {
    String? lyrics,
  }) {
    final normalizedQuery = normalize(query);
    if (normalizedQuery.isEmpty) {
      return true;
    }

    return LibrarySearchIndex.fromTrack(
      track,
      lyrics: lyrics,
    ).matchesNormalizedQuery(normalizedQuery);
  }

  static bool matchesText(String text, String normalizedQuery) {
    if (text.trim().isEmpty || normalizedQuery.isEmpty) {
      return false;
    }
    final normalizedText = normalize(text);
    if (normalizedText.contains(normalizedQuery)) {
      return true;
    }

    final pinyinInitials = normalize(_safeShortPinyin(text));
    if (pinyinInitials.contains(normalizedQuery)) {
      return true;
    }
    if (_isClosePinyinInitialQuery(normalizedQuery, pinyinInitials)) {
      return true;
    }

    final fullPinyin = normalize(_safeFullPinyin(text));
    return fullPinyin.contains(normalizedQuery);
  }

  static String normalize(String value) {
    return value.toLowerCase().replaceAll(_noisePattern, '');
  }

  static String _safeShortPinyin(String text) {
    try {
      return PinyinHelper.getShortPinyin(text);
    } catch (_) {
      return '';
    }
  }

  static String _safeFullPinyin(String text) {
    try {
      return PinyinHelper.getPinyin(text, separator: '');
    } catch (_) {
      return '';
    }
  }

  static bool _isClosePinyinInitialQuery(
    String query,
    String initials, {
    String? foldedInitials,
  }) {
    if (!_asciiLetterPattern.hasMatch(query) || initials.length < 2) {
      return false;
    }
    final folded = foldedInitials ?? _foldRepeatedAsciiLetters(initials);
    if (folded.contains(query)) {
      return true;
    }
    if (query.length < 3 || query.length > 6) {
      return false;
    }
    return _editDistanceAtMostOne(query, folded);
  }

  static String _foldRepeatedAsciiLetters(String value) {
    final buffer = StringBuffer();
    var previous = '';
    for (final rune in value.runes) {
      final char = String.fromCharCode(rune);
      if (char != previous) {
        buffer.write(char);
      }
      previous = char;
    }
    return buffer.toString();
  }

  static bool _editDistanceAtMostOne(String left, String right) {
    if ((left.length - right.length).abs() > 1) {
      return false;
    }

    var leftIndex = 0;
    var rightIndex = 0;
    var edits = 0;
    while (leftIndex < left.length && rightIndex < right.length) {
      if (left.codeUnitAt(leftIndex) == right.codeUnitAt(rightIndex)) {
        leftIndex += 1;
        rightIndex += 1;
        continue;
      }
      edits += 1;
      if (edits > 1) {
        return false;
      }
      if (left.length > right.length) {
        leftIndex += 1;
      } else if (right.length > left.length) {
        rightIndex += 1;
      } else {
        leftIndex += 1;
        rightIndex += 1;
      }
    }

    if (leftIndex < left.length || rightIndex < right.length) {
      edits += 1;
    }
    return edits <= 1;
  }

  static final RegExp _noisePattern = RegExp(
    r'''[\s\-_.,，。·・/\\:：;；'"“”‘’!?！？()[\]{}<>《》【】]+''',
  );
  static final RegExp _asciiLetterPattern = RegExp(r'^[a-z]+$');
}

class LibrarySearchIndex {
  LibrarySearchIndex._({
    required this.normalizedText,
    required this.pinyinInitials,
    required this.foldedPinyinInitials,
    required this.fullPinyin,
    required this.fieldPinyinInitials,
    required this.foldedFieldPinyinInitials,
    required this.fieldFullPinyin,
    required this.normalizedLyrics,
  });

  factory LibrarySearchIndex.fromTrack(
    DownloadedTrack track, {
    String? lyrics,
    List<String> Function(String)? pinyinFor,
  }) {
    final metadataFields = [
      track.title,
      track.artist,
      track.album,
    ].where((value) => value.trim().isNotEmpty).toList();
    final metadataText = metadataFields.join(' ');
    final lookup = pinyinFor ?? buildPinyin;
    final joined = lookup(metadataText);
    final fields = [for (final field in metadataFields) lookup(field)];
    final pinyinInitials = joined.first;
    final fieldPinyinInitials = [for (final field in fields) field.first];
    return LibrarySearchIndex._(
      normalizedText: LibrarySearch.normalize(metadataText),
      pinyinInitials: pinyinInitials,
      foldedPinyinInitials: LibrarySearch._foldRepeatedAsciiLetters(
        pinyinInitials,
      ),
      fullPinyin: joined.last,
      fieldPinyinInitials: fieldPinyinInitials,
      foldedFieldPinyinInitials: [
        for (final field in fieldPinyinInitials)
          LibrarySearch._foldRepeatedAsciiLetters(field),
      ],
      fieldFullPinyin: [for (final field in fields) field.last],
      normalizedLyrics: LibrarySearch.normalize(lyrics ?? ''),
    );
  }

  static List<String> buildPinyin(String text) => [
    LibrarySearch.normalize(LibrarySearch._safeShortPinyin(text)),
    LibrarySearch.normalize(LibrarySearch._safeFullPinyin(text)),
  ];

  final String normalizedText;
  final String pinyinInitials;
  final String foldedPinyinInitials;
  final String fullPinyin;
  final List<String> fieldPinyinInitials;
  final List<String> foldedFieldPinyinInitials;
  final List<String> fieldFullPinyin;
  final String normalizedLyrics;

  bool matchesNormalizedQuery(String normalizedQuery) {
    if (normalizedQuery.isEmpty) {
      return true;
    }
    if (normalizedText.contains(normalizedQuery) ||
        normalizedLyrics.contains(normalizedQuery) ||
        pinyinInitials.contains(normalizedQuery) ||
        foldedPinyinInitials.contains(normalizedQuery) ||
        fullPinyin.contains(normalizedQuery) ||
        fieldFullPinyin.any((field) => field.contains(normalizedQuery)) ||
        foldedFieldPinyinInitials.any(
          (field) => field.contains(normalizedQuery),
        ) ||
        fieldPinyinInitials.any((field) => field.contains(normalizedQuery))) {
      return true;
    }
    for (var index = 0; index < fieldPinyinInitials.length; index += 1) {
      if (LibrarySearch._isClosePinyinInitialQuery(
        normalizedQuery,
        fieldPinyinInitials[index],
        foldedInitials: foldedFieldPinyinInitials[index],
      )) {
        return true;
      }
    }
    return false;
  }
}
