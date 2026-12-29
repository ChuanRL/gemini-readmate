import 'package:pdfrx/pdfrx.dart';

import 'share_content_extractor.dart';

/// 以 `pdfrx`（PDFium）逐頁抽取 PDF 文字。
/// 全專案嚴格僅本檔匯入 `package:pdfrx/pdfrx.dart`，以維持核心解析層純 Dart 與可測性。
class PdfrxTextExtractor implements PdfTextExtractor {
  const PdfrxTextExtractor({
    this.maxPages = 120,
  });

  /// 單次最多掃描頁數，避免極大型電子書耗盡記憶體。
  final int maxPages;

  static Future<void>? _initFuture;

  static Future<void> _ensureInitialized() {
    return _initFuture ??= pdfrxFlutterInitialize(
      dismissPdfiumWasmWarnings: true,
    ).catchError((Object error, StackTrace stackTrace) {
      _initFuture = null;
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  @override
  Future<PdfExtractOutput> extractFromFile(
    String filePath, {
    required int maxChars,
  }) async {
    await _ensureInitialized();

    final PdfDocument document;
    try {
      document = await PdfDocument.openFile(filePath);
    } on ShareExtractException {
      rethrow;
    } catch (e) {
      throw ShareExtractException(
        ShareExtractErrorCode.encryptedOrCorruptedPdf,
        cause: e,
      );
    }

    try {
      final pageCount = document.pages.length;
      if (pageCount == 0) {
        throw const ShareExtractException(ShareExtractErrorCode.scannedPdfNoText);
      }

      final buf = StringBuffer();
      var stoppedEarly = false;
      var hasReadableText = false;

      for (int i = 0; i < pageCount; i++) {
        if (i >= maxPages) {
          stoppedEarly = true;
          break;
        }
        final pageText = await document.pages[i].loadStructuredText();
        final cleaned = pageText.fullText.trim();
        if (cleaned.isNotEmpty) {
          hasReadableText = true;
          if (buf.isNotEmpty) {
            buf.write('\n\n');
          }
          buf.write(cleaned);
        }

        if (buf.length > maxChars) {
          stoppedEarly = true;
          break;
        }
      }

      if (!hasReadableText) {
        throw const ShareExtractException(ShareExtractErrorCode.scannedPdfNoText);
      }

      return PdfExtractOutput(
        text: buf.toString(),
        pageCount: pageCount,
        reachedLimitEarly: stoppedEarly,
      );
    } on ShareExtractException {
      rethrow;
    } catch (e) {
      throw ShareExtractException(
        ShareExtractErrorCode.encryptedOrCorruptedPdf,
        cause: e,
      );
    } finally {
      await document.dispose();
    }
  }
}
