import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:charset/charset.dart' hide gbk;
import 'package:chinese_codec/chinese_codec.dart';
import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';

/// 分享來源類型（純資料識別，不含 UI 字串）。
enum ShareSourceType { url, pdf, docx, txt, plainText }

/// 強型別解析錯誤碼，供上層 UI 對應多語系 `.arb` 文案。
enum ShareExtractErrorCode {
  unsupportedLegacyDoc,
  scannedPdfNoText,
  encryptedOrCorruptedPdf,
  invalidDocx,
  invalidUrl,
  httpFailed,
  timeout,
  fileTooLarge,
  emptyContent,
}

/// 分享內容解析例外。
class ShareExtractException implements Exception {
  const ShareExtractException(
    this.code, {
    this.detail,
    this.cause,
  });

  final ShareExtractErrorCode code;
  final String? detail;
  final Object? cause;

  @override
  String toString() {
    final suffix = detail == null ? '' : ': $detail';
    return 'ShareExtractException(${code.name}$suffix)';
  }
}

/// 分享內容統一解析結果（不可變 DTO）。
class ShareExtractResult {
  const ShareExtractResult({
    required this.text,
    required this.sourceType,
    required this.wasTruncated,
    required this.originalCharCount,
    this.title,
    this.pageCount,
  });

  final String text;
  final String? title;
  final ShareSourceType sourceType;
  final bool wasTruncated;
  final int originalCharCount;
  final int? pageCount;
}

/// PDF 文字抽取原始輸出。
class PdfExtractOutput {
  const PdfExtractOutput({
    required this.text,
    required this.pageCount,
    required this.reachedLimitEarly,
  });

  final String text;
  final int pageCount;
  final bool reachedLimitEarly;
}

/// 可 Mock 化之 PDF 抽取介面，使本檔與單元測試完全不依賴 `package:pdfrx`。
abstract interface class PdfTextExtractor {
  Future<PdfExtractOutput> extractFromFile(
    String filePath, {
    required int maxChars,
  });
}

/// DNS 解析函式簽章（供正式環境防 DNS Rebinding；預設省略以便 Mock 測試）。
typedef DnsLookupFn = Future<List<InternetAddress>> Function(String host);

/// 跨 App 分享內容解析引擎（100% 純 Dart，支援 URL / PDF / `.docx` / `.txt`）。
class ShareContentExtractor {
  ShareContentExtractor({
    Dio? dio,
    this._pdfExtractor,
    this._dnsLookup,
    this.defaultMaxChars = defaultMaxCharsLimit,
    this.maxFileBytes = defaultMaxFileBytes,
    this.maxHtmlBytes = defaultMaxHtmlBytes,
    this.maxDocumentXmlBytes = defaultMaxDocumentXmlBytes,
    this.maxRedirects = defaultMaxRedirects,
  }) : _dio = dio ?? Dio();

  static const int defaultMaxCharsLimit = 12000;
  static const int defaultMaxFileBytes = 25 * 1024 * 1024;
  static const int defaultMaxHtmlBytes = 5 * 1024 * 1024;
  static const int defaultMaxDocumentXmlBytes = 20 * 1024 * 1024;
  static const int defaultMaxRedirects = 5;
  static const int maxUrlTitleRemainderChars = 120;

  final Dio _dio;
  final PdfTextExtractor? _pdfExtractor;
  final DnsLookupFn? _dnsLookup;
  final int defaultMaxChars;
  final int maxFileBytes;
  final int maxHtmlBytes;
  final int maxDocumentXmlBytes;
  final int maxRedirects;

  static const List<int> _ole2Magic = <int>[
    0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1,
  ];
  static const List<int> _zipMagic = <int>[0x50, 0x4B, 0x03, 0x04];
  static const List<int> _pdfMagic = <int>[0x25, 0x50, 0x44, 0x46, 0x2D]; // %PDF-

  static const Set<String> _docxExcludedLocalNames = <String>{
    'del',
    'delText',
    'txbxContent',
    'instrText',
    'footnoteReference',
    'endnoteReference',
    'Fallback',
  };

  static const Set<String> _htmlAlwaysRemoveTags = <String>{
    'script',
    'style',
    'noscript',
    'svg',
    'iframe',
    'nav',
    'footer',
    'aside',
    'form',
    'figcaption',
    'caption',
    'button',
    'select',
    'textarea',
    'canvas',
    'video',
    'audio',
  };

  static const Set<String> _htmlBlockTags = <String>{
    'h1',
    'h2',
    'h3',
    'p',
    'li',
    'blockquote',
  };

  static const Set<String> _mainContainerTags = <String>{
    'article',
    'main',
  };

  static const Set<String> _terminalPuncts = <String>{
    '。', '！', '？', '.', '!', '?', '．', '｡',
  };
  static const Set<String> _closingBrackets = <String>{
    '」', '』', '”', '’', '"', "'", '）', ')',
  };

  static final RegExp _boilerplateTokenPattern = RegExp(
    r'(?:^|[\s_-])(?:ad|ads|advert|advertisement|banner|sidebar|comment|comments|cookie|share|social|breadcrumb|breadcrumbs|caption|credit|related|newsletter|footnote|footnotes|menu|toolbar|popup|modal|subscribe)(?:$|[\s_-])',
    caseSensitive: false,
  );
  static final RegExp _inlineFontSizePattern = RegExp(
    r'font-size\s*:\s*(\d+(?:\.\d+)?)\s*(px|pt|em|rem)\b',
    caseSensitive: false,
  );
  static final RegExp _captionBlockPattern = RegExp(
    r'^\s*(?:圖說|圖片說明|圖片來源|圖／|圖/|攝影／|攝影/|照片來源|資料來源|Photo\s+by|Image\s+credit|Credit|Source|Caption)\s*[:：／/]?',
    caseSensitive: false,
  );
  static final RegExp _metaCharsetPattern = RegExp(
    r'''<meta[^>]+charset\s*=\s*["']?\s*([A-Za-z0-9._-]+)''',
    caseSensitive: false,
  );
  static final RegExp _headerCharsetPattern = RegExp(
    r'''charset\s*=\s*["']?\s*([A-Za-z0-9._-]+)''',
    caseSensitive: false,
  );
  static final RegExp _refSupPattern = RegExp(r'^\[\d+\]$');
  static final RegExp _punctDensityPattern = RegExp(r'[。，！？；：.,!?;:]');
  static final RegExp _docxHeadingStylePattern = RegExp(
    r'^(?:title|subtitle|heading\s*[1-6])$',
    caseSensitive: false,
  );
  static final RegExp _wsCollapsePattern = RegExp(r'[\s\u00A0]+');
  static final RegExp _multiBlankLinePattern = RegExp(r'\n{3,}');
  static final RegExp _sharedUrlPattern = RegExp(
    r'https?://\S+',
    caseSensitive: false,
  );
  static const Set<String> _trailingUrlPuncts = <String>{
    ')', '>', '」', '』', '。', ',', ';', '!', '?', '，', '；', '！', '？', '）', ']', '"', "'",
  };

  /// 依副檔名／MIME／魔數分派解析本機分享檔案。
  Future<ShareExtractResult> extractFromFile(
    String filePath, {
    String? mimeType,
    int? maxChars,
  }) async {
    final limit = maxChars ?? defaultMaxChars;
    final file = File(filePath);
    if (!await file.exists()) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent, detail: 'File not found');
    }

    final lowerPath = filePath.toLowerCase();
    final lowerMime = (mimeType ?? '').toLowerCase();

    if (lowerPath.endsWith('.doc') && !lowerPath.endsWith('.docx')) {
      throw const ShareExtractException(ShareExtractErrorCode.unsupportedLegacyDoc);
    }
    if (lowerMime == 'application/msword') {
      throw const ShareExtractException(ShareExtractErrorCode.unsupportedLegacyDoc);
    }

    final fileLength = await file.length();
    if (fileLength > maxFileBytes) {
      throw ShareExtractException(
        ShareExtractErrorCode.fileTooLarge,
        detail: 'File size $fileLength exceeds $maxFileBytes',
      );
    }

    final header = await _readHeaderBytes(file, 8);
    if (_startsWithBytes(header, _ole2Magic)) {
      throw const ShareExtractException(ShareExtractErrorCode.unsupportedLegacyDoc);
    }

    if (lowerPath.endsWith('.pdf') ||
        lowerMime == 'application/pdf' ||
        _startsWithBytes(header, _pdfMagic)) {
      return extractFromPdfFile(filePath, maxChars: limit);
    }

    final bytes = await file.readAsBytes();
    if (lowerPath.endsWith('.docx') ||
        lowerMime ==
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document' ||
        _startsWithBytes(header, _zipMagic)) {
      return extractFromDocxBytes(bytes, maxChars: limit);
    }

    return extractFromPlainTextBytes(bytes, maxChars: limit, sourceType: ShareSourceType.txt);
  }

  /// 抽取 PDF 文字（委派給注入之 [PdfTextExtractor]）。
  Future<ShareExtractResult> extractFromPdfFile(
    String filePath, {
    int? maxChars,
  }) async {
    final extractor = _pdfExtractor;
    if (extractor == null) {
      throw StateError('PdfTextExtractor must be provided for PDF extraction.');
    }
    final limit = maxChars ?? defaultMaxChars;
    final output = await extractor.extractFromFile(filePath, maxChars: limit);
    final normalized = _normalizeParagraphs(output.text);
    if (normalized.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.scannedPdfNoText);
    }

    final truncated = truncateAtSentenceBoundary(normalized, limit);
    return ShareExtractResult(
      text: truncated.text,
      sourceType: ShareSourceType.pdf,
      wasTruncated: truncated.wasTruncated || output.reachedLimitEarly,
      originalCharCount: normalized.length,
      pageCount: output.pageCount,
    );
  }

  /// 智慧解析來自 Android 分享的文字（辨識「標題＋單一網址」vs 長文／多連結純文字）。
  ///
  /// - 恰有 1 個合法 `http` / `https` 網址，且移除該網址後剩餘非空白文字 `<= 120` 字
  ///   → 視為網頁分享呼叫 [extractFromUrl]（網頁本身無標題時以 [subjectTitle] 或剩餘文字兜底）。
  /// - 若無網址、多個網址或剩餘文字 `> 120` 字 → 保留全文走 [extractFromPlainText]。
  Future<ShareExtractResult> extractFromSharedText(
    String sharedText, {
    String? subjectTitle,
    int? maxChars,
  }) async {
    final limit = maxChars ?? defaultMaxChars;
    final trimmed = sharedText.trim();
    if (trimmed.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }

    final urlMatches = _sharedUrlPattern.allMatches(trimmed).toList();
    if (urlMatches.length == 1) {
      final rawMatch = urlMatches.first.group(0)!;
      final cleanedUrl = _stripTrailingUrlPunct(rawMatch);
      final parsed = Uri.tryParse(cleanedUrl);
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
          parsed.host.isNotEmpty) {
        final matchStart = urlMatches.first.start;
        final matchEnd = matchStart + cleanedUrl.length;
        final remainder = _cleanInlineText(
          '${trimmed.substring(0, matchStart)} ${trimmed.substring(matchEnd)}',
        );
        if (remainder.length <= maxUrlTitleRemainderChars) {
          final webResult = await extractFromUrl(cleanedUrl, maxChars: limit);
          final fallbackTitle = _firstNonEmpty(<String?>[
            webResult.title,
            subjectTitle,
            remainder,
          ]);
          return ShareExtractResult(
            text: webResult.text,
            title: fallbackTitle,
            sourceType: webResult.sourceType,
            wasTruncated: webResult.wasTruncated,
            originalCharCount: webResult.originalCharCount,
            pageCount: webResult.pageCount,
          );
        }
      }
    }

    final plainResult = extractFromPlainText(
      trimmed,
      maxChars: limit,
      sourceType: ShareSourceType.plainText,
    );
    return ShareExtractResult(
      text: plainResult.text,
      title: _firstNonEmpty(<String?>[subjectTitle]),
      sourceType: plainResult.sourceType,
      wasTruncated: plainResult.wasTruncated,
      originalCharCount: plainResult.originalCharCount,
      pageCount: plainResult.pageCount,
    );
  }

  static String _stripTrailingUrlPunct(String rawUrl) {
    var end = rawUrl.length;
    while (end > 0 && _trailingUrlPuncts.contains(rawUrl[end - 1])) {
      end--;
    }
    return rawUrl.substring(0, end);
  }

  /// 安全下載並解析網頁文章（含手動轉址逐跳 SSRF 檢查與 5 MB 流量熔斷）。
  Future<ShareExtractResult> extractFromUrl(
    String rawUrl, {
    int? maxChars,
  }) async {
    final limit = maxChars ?? defaultMaxChars;
    var currentUri = _parseAndValidateUrlString(rawUrl);
    await _validateResolvedHostIfEnabled(currentUri);

    for (int hop = 0; hop <= maxRedirects; hop++) {
      final sizeCancelToken = CancelToken();
      var exceededLimit = false;
      Response<List<int>> response;

      try {
        response = await _dio.getUri<List<int>>(
          currentUri,
          cancelToken: sizeCancelToken,
          options: Options(
            followRedirects: false,
            maxRedirects: 0,
            responseType: ResponseType.bytes,
            validateStatus: (status) => status != null && status >= 200 && status < 400,
            connectTimeout: const Duration(seconds: 12),
            receiveTimeout: const Duration(seconds: 15),
            headers: const <String, String>{
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36',
              'Accept':
                  'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
              'Accept-Language': 'zh-TW,zh;q=0.9,en-US;q=0.8,en;q=0.7',
            },
          ),
          onReceiveProgress: (received, total) {
            if (received > maxHtmlBytes || total > maxHtmlBytes) {
              exceededLimit = true;
              if (!sizeCancelToken.isCancelled) {
                sizeCancelToken.cancel('RESPONSE_TOO_LARGE');
              }
            }
          },
        );
      } on DioException catch (e) {
        if (exceededLimit) {
          throw ShareExtractException(
            ShareExtractErrorCode.fileTooLarge,
            detail: 'Response exceeded $maxHtmlBytes bytes',
            cause: e,
          );
        }
        if (e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.receiveTimeout) {
          throw ShareExtractException(ShareExtractErrorCode.timeout, cause: e);
        }
        throw ShareExtractException(
          ShareExtractErrorCode.httpFailed,
          detail: e.response?.statusCode?.toString() ?? e.message,
          cause: e,
        );
      }

      final statusCode = response.statusCode ?? 0;
      if (statusCode >= 300 && statusCode < 400) {
        if (hop >= maxRedirects) {
          throw const ShareExtractException(
            ShareExtractErrorCode.httpFailed,
            detail: 'Too many redirects',
          );
        }
        final location = response.headers.value('location')?.trim();
        if (location == null || location.isEmpty) {
          throw const ShareExtractException(
            ShareExtractErrorCode.httpFailed,
            detail: 'Redirect missing Location header',
          );
        }
        final nextUri = currentUri.resolve(location);
        validatePublicHttpUri(nextUri);
        await _validateResolvedHostIfEnabled(nextUri);
        currentUri = nextUri;
        continue;
      }

      final contentLengthHeader = response.headers.value('content-length');
      final declaredLength =
          contentLengthHeader == null ? null : int.tryParse(contentLengthHeader.trim());
      if (declaredLength != null && declaredLength > maxHtmlBytes) {
        throw ShareExtractException(
          ShareExtractErrorCode.fileTooLarge,
          detail: 'Content-Length $declaredLength exceeds $maxHtmlBytes',
        );
      }

      final rawBytes = response.data;
      if (rawBytes == null || rawBytes.isEmpty) {
        throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
      }
      if (rawBytes.length > maxHtmlBytes) {
        throw ShareExtractException(
          ShareExtractErrorCode.fileTooLarge,
          detail: 'Payload ${rawBytes.length} exceeds $maxHtmlBytes',
        );
      }

      final bytes = rawBytes is Uint8List ? rawBytes : Uint8List.fromList(rawBytes);
      final contentType = response.headers.value('content-type') ?? '';
      final lowerContentType = contentType.toLowerCase();
      final headerCharset = _headerCharsetPattern.firstMatch(contentType)?.group(1);

      if (lowerContentType.contains('text/plain')) {
        return extractFromPlainTextBytes(
          bytes,
          declaredCharset: headerCharset,
          maxChars: limit,
          sourceType: ShareSourceType.url,
        );
      }
      if (lowerContentType.isNotEmpty &&
          !lowerContentType.contains('html') &&
          !lowerContentType.contains('xml')) {
        throw ShareExtractException(
          ShareExtractErrorCode.httpFailed,
          detail: 'Unsupported content-type: $contentType',
        );
      }

      return extractFromHtmlBytes(
        bytes,
        declaredCharset: headerCharset,
        maxChars: limit,
      );
    }

    throw const ShareExtractException(
      ShareExtractErrorCode.httpFailed,
      detail: 'Redirect loop exhausted',
    );
  }

  /// 解析 HTML 位元組（自動偵測 HTTP/meta charset、Big5、GB18030、Shift-JIS、UTF-8）。
  ShareExtractResult extractFromHtmlBytes(
    Uint8List bytes, {
    String? declaredCharset,
    int? maxChars,
  }) {
    final limit = maxChars ?? defaultMaxChars;
    if (bytes.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }
    final html = decodeBytesWithCharset(
      bytes,
      declaredCharset: declaredCharset,
      inspectHtmlMeta: true,
    );
    return extractFromHtmlString(html, maxChars: limit);
  }

  /// 以 Readability 啟發式邏輯提取 HTML 正文（保護文章內標題 `<header>`，移除導覽／圖說／小字）。
  ShareExtractResult extractFromHtmlString(
    String html, {
    int? maxChars,
  }) {
    final limit = maxChars ?? defaultMaxChars;
    if (html.trim().isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }

    final document = html_parser.parse(html);
    final body = document.body;
    if (body == null) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }

    // 1. 先提取主標題（優先主文容器內 h1 → 全頁 h1 → og:title → <title>），避免後續裁切遺失
    final h1InMain = body.querySelector('article h1, main h1, [role="main"] h1');
    final h1Any = h1InMain ?? body.querySelector('h1');
    final h1Title = h1Any == null ? null : _cleanInlineText(h1Any.text);
    final ogTitle = document
        .querySelector('meta[property="og:title"]')
        ?.attributes['content']
        ?.trim();
    final docTitle = document.head?.querySelector('title')?.text.trim();
    final title = _firstNonEmpty(<String?>[h1Title, ogTitle, docTitle]);

    // 2. 移除噪音節點（不可無差別刪除 <article>/<main> 內含 h1–h3 的 <header>）
    _pruneHtmlNoise(body);

    // 3. 選出最佳主文容器
    final root = _selectMainContentElement(body);

    // 4. 依序抽取結構化段落並排除圖說／來源短句
    final blocks = <String>[];
    _collectHtmlBlocks(root, blocks);

    if (blocks.isEmpty && root != body) {
      _collectHtmlBlocks(body, blocks);
    }

    final filteredBlocks = blocks.where((block) => !_isCaptionBlock(block)).toList();
    if (filteredBlocks.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }

    final joined = _normalizeParagraphs(filteredBlocks.join('\n\n'));
    if (joined.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }

    final truncated = truncateAtSentenceBoundary(joined, limit);
    return ShareExtractResult(
      text: truncated.text,
      title: title,
      sourceType: ShareSourceType.url,
      wasTruncated: truncated.wasTruncated,
      originalCharCount: joined.length,
    );
  }

  /// 解析 `.docx` 位元組（防 ZIP-Bomb，排除修訂刪除／浮動文字方塊／繪圖重複文字）。
  ShareExtractResult extractFromDocxBytes(
    Uint8List bytes, {
    int? maxChars,
  }) {
    final limit = maxChars ?? defaultMaxChars;
    if (_startsWithBytes(bytes, _ole2Magic)) {
      throw const ShareExtractException(ShareExtractErrorCode.unsupportedLegacyDoc);
    }
    if (bytes.length > maxFileBytes) {
      throw ShareExtractException(
        ShareExtractErrorCode.fileTooLarge,
        detail: 'DOCX size ${bytes.length} exceeds $maxFileBytes',
      );
    }
    if (!_startsWithBytes(bytes, _zipMagic)) {
      throw const ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Missing ZIP magic header',
      );
    }

    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
    } catch (e) {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Corrupted ZIP container',
        cause: e,
      );
    }

    ArchiveFile? documentEntry;
    for (final file in archive) {
      if (!file.isFile) continue;
      final normalizedName = file.name.replaceAll('\\', '/').toLowerCase();
      if (normalizedName == 'word/document.xml') {
        documentEntry = file;
        break;
      }
    }

    if (documentEntry == null) {
      throw const ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Missing word/document.xml',
      );
    }

    // 解壓前防 ZIP-Bomb 檢查
    if (documentEntry.size > maxDocumentXmlBytes) {
      throw ShareExtractException(
        ShareExtractErrorCode.fileTooLarge,
        detail: 'document.xml uncompressed size ${documentEntry.size} exceeds $maxDocumentXmlBytes',
      );
    }

    final Uint8List? xmlBytes;
    try {
      xmlBytes = documentEntry.readBytes();
    } catch (e) {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Failed to decompress document.xml',
        cause: e,
      );
    }

    if (xmlBytes == null || xmlBytes.isEmpty) {
      throw const ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Empty document.xml',
      );
    }

    // 解壓後再次檢查實際長度，防止 ZIP header 偽造 size
    if (xmlBytes.length > maxDocumentXmlBytes) {
      throw ShareExtractException(
        ShareExtractErrorCode.fileTooLarge,
        detail: 'document.xml actual size ${xmlBytes.length} exceeds $maxDocumentXmlBytes',
      );
    }

    XmlDocument xmlDoc;
    try {
      final xmlText = utf8.decode(xmlBytes, allowMalformed: false);
      xmlDoc = XmlDocument.parse(xmlText);
    } catch (e) {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Malformed document.xml',
        cause: e,
      );
    }

    final bodyElem = _findFirstChildByLocalName(xmlDoc.rootElement, 'body');
    if (bodyElem == null) {
      throw const ShareExtractException(
        ShareExtractErrorCode.invalidDocx,
        detail: 'Missing w:body',
      );
    }

    final paragraphs = <String>[];
    String? detectedTitle;
    _walkDocxBlockContainer(
      bodyElem,
      paragraphs,
      onHeading: (headingText) {
        detectedTitle ??= headingText;
      },
    );

    final joined = _normalizeParagraphs(paragraphs.join('\n\n'));
    if (joined.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }

    final truncated = truncateAtSentenceBoundary(joined, limit);
    return ShareExtractResult(
      text: truncated.text,
      title: detectedTitle,
      sourceType: ShareSourceType.docx,
      wasTruncated: truncated.wasTruncated,
      originalCharCount: joined.length,
    );
  }

  /// 解析純文字位元組（支援 BOM、Big5、GB18030、Shift-JIS、EUC-JP/KR、Windows-1252）。
  ShareExtractResult extractFromPlainTextBytes(
    Uint8List bytes, {
    String? declaredCharset,
    int? maxChars,
    ShareSourceType sourceType = ShareSourceType.txt,
  }) {
    final limit = maxChars ?? defaultMaxChars;
    if (bytes.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }
    final decoded = decodeBytesWithCharset(bytes, declaredCharset: declaredCharset);
    return extractFromPlainText(decoded, maxChars: limit, sourceType: sourceType);
  }

  /// 解析純文字字串並依句界截斷。
  ShareExtractResult extractFromPlainText(
    String rawText, {
    int? maxChars,
    ShareSourceType sourceType = ShareSourceType.plainText,
  }) {
    final limit = maxChars ?? defaultMaxChars;
    final normalized = _normalizeParagraphs(rawText);
    if (normalized.isEmpty) {
      throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
    }
    final truncated = truncateAtSentenceBoundary(normalized, limit);
    return ShareExtractResult(
      text: truncated.text,
      sourceType: sourceType,
      wasTruncated: truncated.wasTruncated,
      originalCharCount: normalized.length,
    );
  }

  /// 驗證 URI 僅允許 `http` / `https` 且非 loopback／私有網段位址。
  static void validatePublicHttpUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidUrl,
        detail: 'Disallowed scheme: ${uri.scheme}',
      );
    }
    final rawHost = uri.host.trim();
    if (rawHost.isEmpty) {
      throw const ShareExtractException(
        ShareExtractErrorCode.invalidUrl,
        detail: 'Empty host',
      );
    }
    final lowerHost = rawHost.toLowerCase();
    if (lowerHost == 'localhost' ||
        lowerHost.endsWith('.localhost') ||
        lowerHost.endsWith('.local')) {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidUrl,
        detail: 'Blocked local host: $rawHost',
      );
    }

    final cleanHost = _stripIpv6BracketsAndZone(lowerHost);
    final parsedIp = InternetAddress.tryParse(cleanHost);
    if (parsedIp != null && isPrivateOrLoopbackAddress(parsedIp)) {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidUrl,
        detail: 'Blocked private or loopback IP: $rawHost',
      );
    }
  }

  /// 判斷 IP 位址是否落入 loopback、未指定、link-local 或私有網段。
  static bool isPrivateOrLoopbackAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
      return _isPrivateIpv4Bytes(bytes);
    }
    if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
      // :: (unspecified) 與 ::1 (loopback)
      var allZeroPrefix = true;
      for (int i = 0; i < 15; i++) {
        if (bytes[i] != 0) {
          allZeroPrefix = false;
          break;
        }
      }
      if (allZeroPrefix && (bytes[15] == 0 || bytes[15] == 1)) {
        return true;
      }
      // IPv4-mapped IPv6 (::ffff:a.b.c.d)
      var isV4Mapped = true;
      for (int i = 0; i < 10; i++) {
        if (bytes[i] != 0) {
          isV4Mapped = false;
          break;
        }
      }
      if (isV4Mapped && bytes[10] == 0xFF && bytes[11] == 0xFF) {
        return _isPrivateIpv4Bytes(bytes.sublist(12, 16));
      }
      // fc00::/7 (Unique Local Address)
      if ((bytes[0] & 0xFE) == 0xFC) {
        return true;
      }
      // fe80::/10 (Link-Local)
      if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) {
        return true;
      }
    }
    return false;
  }

  static bool _isPrivateIpv4Bytes(List<int> b) {
    final b0 = b[0];
    final b1 = b[1];
    if (b0 == 0) return true; // 0.0.0.0/8
    if (b0 == 10) return true; // 10.0.0.0/8
    if (b0 == 127) return true; // 127.0.0.0/8
    if (b0 == 169 && b1 == 254) return true; // 169.254.0.0/16
    if (b0 == 172 && b1 >= 16 && b1 <= 31) return true; // 172.16.0.0/12
    if (b0 == 192 && b1 == 168) return true; // 192.168.0.0/16
    return false;
  }

  /// 依句界或段落邊界安全截斷文字（保護 UTF-16 surrogate pair 與小數點）。
  static ({String text, bool wasTruncated}) truncateAtSentenceBoundary(
    String text,
    int maxChars,
  ) {
    if (maxChars <= 0) {
      return (text: '', wasTruncated: text.isNotEmpty);
    }
    if (text.length <= maxChars) {
      return (text: text, wasTruncated: false);
    }

    final minAcceptable = (maxChars * 0.7).floor();

    // 1. 優先切於段落邊界 \n\n
    final paraIdx = text.lastIndexOf('\n\n', maxChars);
    if (paraIdx >= minAcceptable) {
      return (text: text.substring(0, paraIdx).trimRight(), wasTruncated: true);
    }

    // 2. 次優先切於句末標點（跳過數字小數點，連同閉合引號／括號保留）
    for (int i = maxChars - 1; i >= minAcceptable; i--) {
      final ch = text[i];
      if (!_terminalPuncts.contains(ch)) continue;
      if ((ch == '.' || ch == '．') &&
          i > 0 &&
          i + 1 < text.length &&
          _isAsciiDigit(text.codeUnitAt(i - 1)) &&
          _isAsciiDigit(text.codeUnitAt(i + 1))) {
        continue;
      }
      int end = i + 1;
      while (end < text.length &&
          end <= maxChars &&
          _closingBrackets.contains(text[end])) {
        end++;
      }
      return (text: text.substring(0, end).trimRight(), wasTruncated: true);
    }

    // 3. 退回單一換行／分號／逗號／空白
    const softBoundaries = <String>{'\n', '；', '，', ';', ',', ' '};
    for (int i = maxChars - 1; i >= minAcceptable; i--) {
      if (softBoundaries.contains(text[i])) {
        return (text: text.substring(0, i).trimRight(), wasTruncated: true);
      }
    }

    // 4. 硬截斷且避免拆斷 surrogate pair
    int hardEnd = maxChars;
    if (hardEnd > 0 && hardEnd < text.length) {
      final prevUnit = text.codeUnitAt(hardEnd - 1);
      if (prevUnit >= 0xD800 && prevUnit <= 0xDBFF) {
        hardEnd--;
      }
    }
    return (text: text.substring(0, hardEnd).trimRight(), wasTruncated: true);
  }

  /// 多語系編碼自動偵測解碼（BOM → 宣告 charset → meta charset → 嚴格 UTF-8 → Big5 / GB18030）。
  static String decodeBytesWithCharset(
    Uint8List bytes, {
    String? declaredCharset,
    bool inspectHtmlMeta = false,
  }) {
    if (bytes.isEmpty) return '';

    // UTF-8 BOM
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    // UTF-16 LE / BE BOM
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
            (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
      return utf16.decode(bytes);
    }

    String? effectiveCharset = declaredCharset?.trim().toLowerCase();
    if ((effectiveCharset == null || effectiveCharset.isEmpty) && inspectHtmlMeta) {
      final headLen = bytes.length < 4096 ? bytes.length : 4096;
      final headAscii = latin1.decode(bytes.sublist(0, headLen));
      effectiveCharset = _metaCharsetPattern.firstMatch(headAscii)?.group(1)?.toLowerCase();
    }

    if (effectiveCharset != null && effectiveCharset.isNotEmpty) {
      final encoding = _resolveEncodingByName(effectiveCharset);
      if (encoding != null) {
        if (identical(encoding, utf8)) {
          return utf8.decode(bytes, allowMalformed: true);
        }
        return encoding.decode(bytes);
      }
    }

    try {
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      final big5Candidate = big5.decode(bytes);
      final gbCandidate = gb18030.decode(bytes);
      final big5Bad = _countReplacementChars(big5Candidate);
      final gbBad = _countReplacementChars(gbCandidate);
      return big5Bad <= gbBad ? big5Candidate : gbCandidate;
    }
  }

  static Encoding? _resolveEncodingByName(String rawName) {
    final name = rawName.trim().toLowerCase().replaceAll('_', '-');
    switch (name) {
      case 'utf-8':
      case 'utf8':
        return utf8;
      case 'big5':
      case 'big-5':
      case 'cp950':
      case 'csbig5':
      case 'x-big5':
        return big5;
      case 'big5-hkscs':
      case 'big5hkscs':
        return big5hkscs;
      case 'gb18030':
      case 'gb-18030':
      case 'gb2312':
      case 'gb-2312':
      case 'csgb2312':
        return gb18030;
      case 'gbk':
      case 'cp936':
      case 'x-gbk':
      case 'ms936':
        return gbk;
      case 'shift-jis':
      case 'sjis':
      case 'ms932':
      case 'cp932':
      case 'windows-31j':
        return shiftJis;
      case 'euc-jp':
      case 'eucjp':
        return eucJp;
      case 'euc-kr':
      case 'euckr':
      case 'ks-c-5601-1987':
        return eucKr;
      case 'windows-1252':
      case 'cp1252':
      case 'iso-8859-1':
      case 'latin1':
      case 'latin-1':
        return windows1252;
      case 'utf-16':
      case 'utf-16le':
      case 'utf-16be':
        return utf16;
      default:
        return null;
    }
  }

  Uri _parseAndValidateUrlString(String rawUrl) {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      throw ShareExtractException(
        ShareExtractErrorCode.invalidUrl,
        detail: 'Malformed URL',
      );
    }
    validatePublicHttpUri(uri);
    return uri;
  }

  Future<void> _validateResolvedHostIfEnabled(Uri uri) async {
    final lookup = _dnsLookup;
    if (lookup == null) return;
    final cleanHost = _stripIpv6BracketsAndZone(uri.host.trim().toLowerCase());
    if (InternetAddress.tryParse(cleanHost) != null) return;
    final addresses = await lookup(cleanHost);
    for (final addr in addresses) {
      if (isPrivateOrLoopbackAddress(addr)) {
        throw ShareExtractException(
          ShareExtractErrorCode.invalidUrl,
          detail: 'Host resolved to blocked private IP: ${uri.host}',
        );
      }
    }
  }

  void _pruneHtmlNoise(dom.Element body) {
    final toRemove = <dom.Element>[];

    for (final el in body.querySelectorAll('*')) {
      final tag = el.localName?.toLowerCase() ?? '';
      if (tag == 'body' || tag == 'html') continue;

      if (_htmlAlwaysRemoveTags.contains(tag)) {
        toRemove.add(el);
        continue;
      }

      // <header> 防誤刪：保留位於 <article>/<main>/[role="main"] 內且含 h1–h3 之文章標題容器
      if (tag == 'header') {
        final insideMain = _isInsideMainContainer(el);
        final hasHeading = el.querySelector('h1, h2, h3') != null;
        if (!(insideMain && hasHeading)) {
          toRemove.add(el);
        }
        continue;
      }

      if (tag == 'sup') {
        final cls = (el.attributes['class'] ?? '').toLowerCase();
        final supText = el.text.trim();
        if (cls.contains('reference') || _refSupPattern.hasMatch(supText)) {
          toRemove.add(el);
          continue;
        }
      }

      final role = (el.attributes['role'] ?? '').toLowerCase();
      if (role == 'navigation' ||
          role == 'banner' ||
          role == 'contentinfo' ||
          role == 'complementary') {
        toRemove.add(el);
        continue;
      }

      if ((el.attributes['aria-hidden'] ?? '').toLowerCase() == 'true') {
        toRemove.add(el);
        continue;
      }

      if (!_mainContainerTags.contains(tag) &&
          role != 'main' &&
          !_containsMainDescendant(el)) {
        final idAndClass =
            '${el.attributes['id'] ?? ''} ${el.attributes['class'] ?? ''}';
        if (idAndClass.trim().isNotEmpty &&
            _boilerplateTokenPattern.hasMatch(idAndClass)) {
          toRemove.add(el);
          continue;
        }

        final style = el.attributes['style'];
        if (style != null && _hasTinyInlineFontSize(style)) {
          toRemove.add(el);
          continue;
        }
      }
    }

    for (final el in toRemove) {
      el.remove();
    }
  }

  static bool _isInsideMainContainer(dom.Element el) {
    dom.Element? cursor = el.parent;
    while (cursor != null) {
      final tag = cursor.localName?.toLowerCase() ?? '';
      final role = (cursor.attributes['role'] ?? '').toLowerCase();
      if (_mainContainerTags.contains(tag) || role == 'main') {
        return true;
      }
      cursor = cursor.parent;
    }
    return false;
  }

  static bool _containsMainDescendant(dom.Element el) {
    return el.querySelector('article, main, [role="main"]') != null;
  }

  static bool _hasTinyInlineFontSize(String style) {
    final match = _inlineFontSizePattern.firstMatch(style);
    if (match == null) return false;
    final value = double.tryParse(match.group(1) ?? '');
    final unit = (match.group(2) ?? '').toLowerCase();
    if (value == null) return false;
    switch (unit) {
      case 'px':
        return value < 11.0;
      case 'pt':
        return value < 8.0;
      case 'em':
      case 'rem':
        return value < 0.7;
      default:
        return false;
    }
  }

  dom.Element _selectMainContentElement(dom.Element body) {
    final semanticCandidates = body.querySelectorAll('article, main, [role="main"]');
    dom.Element? bestSemantic;
    double bestSemanticScore = 0.0;
    for (final el in semanticCandidates) {
      final score = _scoreContentElement(el);
      final cleanLen = _cleanInlineText(el.text).length;
      if (cleanLen >= 40 && score > bestSemanticScore) {
        bestSemanticScore = score;
        bestSemantic = el;
      }
    }
    if (bestSemantic != null) return bestSemantic;

    dom.Element best = body;
    double bestScore = _scoreContentElement(body);
    for (final el in body.querySelectorAll('div, section, td')) {
      final score = _scoreContentElement(el);
      if (score > bestScore) {
        bestScore = score;
        best = el;
      }
    }
    return best;
  }

  static double _scoreContentElement(dom.Element el) {
    final text = _cleanInlineText(el.text);
    if (text.length < 30) return 0.0;
    var linkChars = 0;
    for (final a in el.querySelectorAll('a')) {
      linkChars += _cleanInlineText(a.text).length;
    }
    final linkDensity = (linkChars / text.length).clamp(0.0, 0.9);
    final punctCount = _punctDensityPattern.allMatches(text).length;
    final pCount = el.querySelectorAll('p').length;
    return (text.length + punctCount * 4 + pCount * 20) * (1.0 - linkDensity);
  }

  void _collectHtmlBlocks(dom.Element element, List<String> out) {
    for (final node in element.nodes) {
      if (node is! dom.Element) continue;
      final tag = node.localName?.toLowerCase() ?? '';
      if (_htmlBlockTags.contains(tag)) {
        final hasNestedBlock =
            node.querySelector('h1, h2, h3, p, li, blockquote') != null;
        if (hasNestedBlock) {
          _collectHtmlBlocks(node, out);
        } else {
          final cleaned = _cleanInlineText(node.text);
          if (cleaned.isNotEmpty) {
            out.add(cleaned);
          }
        }
      } else {
        _collectHtmlBlocks(node, out);
      }
    }
  }

  static bool _isCaptionBlock(String text) {
    return text.length <= 120 && _captionBlockPattern.hasMatch(text);
  }

  void _walkDocxBlockContainer(
    XmlElement container,
    List<String> out, {
    required void Function(String headingText) onHeading,
  }) {
    for (final node in container.children) {
      if (node is! XmlElement) continue;
      final local = node.localName;
      if (_docxExcludedLocalNames.contains(local)) continue;

      if (local == 'p') {
        final isHeading = _isDocxHeadingParagraph(node);
        final buf = StringBuffer();
        _collectDocxInlineText(node, buf);
        final cleaned = _normalizeParagraphs(buf.toString());
        if (cleaned.isNotEmpty) {
          if (isHeading) {
            onHeading(cleaned.replaceAll('\n', ' '));
          }
          out.add(cleaned);
        }
      } else {
        _walkDocxBlockContainer(node, out, onHeading: onHeading);
      }
    }
  }

  bool _isDocxHeadingParagraph(XmlElement pElem) {
    final pPr = _findFirstChildByLocalName(pElem, 'pPr');
    if (pPr == null) return false;
    final pStyle = _findFirstChildByLocalName(pPr, 'pStyle');
    if (pStyle == null) return false;
    for (final attr in pStyle.attributes) {
      if (attr.localName == 'val') {
        return _docxHeadingStylePattern.hasMatch(attr.value.trim());
      }
    }
    return false;
  }

  void _collectDocxInlineText(XmlElement element, StringBuffer buf) {
    for (final child in element.children) {
      if (child is! XmlElement) continue;
      final local = child.localName;
      if (_docxExcludedLocalNames.contains(local)) continue;
      if (local == 't') {
        buf.write(child.innerText);
      } else if (local == 'tab') {
        buf.write(' ');
      } else if (local == 'br' || local == 'cr') {
        buf.write('\n');
      } else {
        _collectDocxInlineText(child, buf);
      }
    }
  }

  static XmlElement? _findFirstChildByLocalName(XmlElement parent, String localName) {
    for (final child in parent.children) {
      if (child is XmlElement && child.localName == localName) {
        return child;
      }
    }
    return null;
  }

  static Future<Uint8List> _readHeaderBytes(File file, int count) async {
    final raf = await file.open();
    try {
      return await raf.read(count);
    } finally {
      await raf.close();
    }
  }

  static bool _startsWithBytes(List<int> data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (int i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  static String _stripIpv6BracketsAndZone(String host) {
    var result = host;
    if (result.startsWith('[') && result.endsWith(']')) {
      result = result.substring(1, result.length - 1);
    }
    final zoneIdx = result.indexOf('%');
    if (zoneIdx != -1) {
      result = result.substring(0, zoneIdx);
    }
    return result;
  }

  static int _countReplacementChars(String s) {
    var count = 0;
    for (int i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) == 0xFFFD) count++;
    }
    return count;
  }

  static bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

  static String _cleanInlineText(String raw) {
    return raw.replaceAll(_wsCollapsePattern, ' ').trim();
  }

  static String _normalizeParagraphs(String raw) {
    var normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n').map((line) => line.trim()).toList();
    normalized = lines.join('\n').replaceAll(_multiBlankLinePattern, '\n\n').trim();
    return normalized;
  }

  static String? _firstNonEmpty(List<String?> candidates) {
    for (final c in candidates) {
      if (c != null && c.trim().isNotEmpty) return c.trim();
    }
    return null;
  }
}
