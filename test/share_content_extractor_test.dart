import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:chinese_codec/chinese_codec.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/share/share_content_extractor.dart';

typedef _StubHttpHandler = ResponseBody Function(RequestOptions options);

class _FakeShareHttpAdapter implements HttpClientAdapter {
  _FakeShareHttpAdapter(this._handler);

  final _StubHttpHandler _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

class _FakePdfTextExtractor implements PdfTextExtractor {
  _FakePdfTextExtractor(this._handler);

  final Future<PdfExtractOutput> Function(String filePath, int maxChars) _handler;

  @override
  Future<PdfExtractOutput> extractFromFile(
    String filePath, {
    required int maxChars,
  }) =>
      _handler(filePath, maxChars);
}

Uint8List _buildDocxBytes(
  String documentXml, {
  String entryName = 'word/document.xml',
}) {
  final archive = Archive();
  final xmlBytes = utf8.encode(documentXml);
  archive.addFile(ArchiveFile(entryName, xmlBytes.length, xmlBytes));
  final encoded = ZipEncoder().encode(archive);
  return Uint8List.fromList(encoded);
}

void main() {
  group('ShareContentExtractor URL & Readability', () {
    test('keeps article header heading, extracts title, and drops nav/captions/tiny inline text', () async {
      const html = '''
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <title>小樹懶故事 - 測試網站</title>
  <meta property="og:title" content="OG 小樹懶故事">
</head>
<body>
  <header>
    <div class="menu"><a href="/">首頁</a> <a href="/about">關於我們</a></div>
  </header>
  <nav><a href="/list">分類導覽</a></nav>
  <article>
    <header>
      <h1>小樹懶愛看書</h1>
    </header>
    <p>今天天氣真好，小樹懶慢慢爬上大樹，準備開始閱讀一本精采的自然百科全書。</p>
    <figure>
      <img src="sloth.jpg" alt="sloth">
      <figcaption>圖說：這是圖說不應該出現。</figcaption>
    </figure>
    <p>圖說：小樹懶坐在樹枝上的照片。</p>
    <p>Photo by Jane Doe</p>
    <p style="font-size: 9px">這是極小字註腳，不應該朗讀。</p>
    <p style="font-size: 0.65em">這也是過小的文字。</p>
    <p style="font-size: 14px">閱讀能帶來快樂，也能讓我們認識更多有趣又奇妙的新知識。<sup class="reference">[1]</sup></p>
  </article>
  <footer>版權所有 © 2026</footer>
</body>
</html>
''';
      final dio = Dio();
      dio.httpClientAdapter = _FakeShareHttpAdapter((options) {
        return ResponseBody.fromBytes(
          utf8.encode(html),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      });

      final extractor = ShareContentExtractor(dio: dio);
      final result = await extractor.extractFromUrl('https://example.com/story');

      expect(result.sourceType, ShareSourceType.url);
      expect(result.title, '小樹懶愛看書');
      expect(result.text, contains('小樹懶愛看書'));
      expect(result.text, contains('小樹懶慢慢爬上大樹'));
      expect(result.text, contains('閱讀能帶來快樂'));
      expect(result.text, isNot(contains('首頁')));
      expect(result.text, isNot(contains('分類導覽')));
      expect(result.text, isNot(contains('圖說')));
      expect(result.text, isNot(contains('Photo by')));
      expect(result.text, isNot(contains('極小字註腳')));
      expect(result.text, isNot(contains('過小的文字')));
      expect(result.text, isNot(contains('[1]')));
      expect(result.text, isNot(contains('版權所有')));
    });

    test('decodes Big5 HTML via meta charset and GB18030 via HTTP Content-Type', () async {
      final big5Html = big5.encode(
        '<html><head><meta charset="big5"></head><body><article>'
        '<h1>台灣故事</h1><p>這是一段繁體中文的網頁測試內容，確保 Big5 編碼可以正確轉成可讀文字。</p>'
        '</article></body></html>',
      );
      final gbHtml = gb18030.encode(
        '<html><body><article>'
        '<h1>简体故事</h1><p>这是一段简体中文网页测试内容，确保编码转换正常且没有乱码。</p>'
        '</article></body></html>',
      );

      final dio = Dio();
      dio.httpClientAdapter = _FakeShareHttpAdapter((options) {
        if (options.uri.path == '/big5') {
          return ResponseBody.fromBytes(
            big5Html,
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html'],
            },
          );
        }
        return ResponseBody.fromBytes(
          gbHtml,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=gb18030'],
          },
        );
      });

      final extractor = ShareContentExtractor(dio: dio);
      final big5Res = await extractor.extractFromUrl('https://example.com/big5');
      expect(big5Res.title, '台灣故事');
      expect(big5Res.text, contains('繁體中文的網頁測試內容'));

      final gbRes = await extractor.extractFromUrl('https://example.com/gb');
      expect(gbRes.title, '简体故事');
      expect(gbRes.text, contains('简体中文网页测试内容'));
    });

    test('blocks SSRF schemes, loopback, private IPs, and redirect hops into private networks', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeShareHttpAdapter((options) {
        if (options.uri.path == '/redir-private') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['http://192.168.1.10/secret'],
            },
          );
        }
        if (options.uri.path == '/redir-loop') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['https://example.com/redir-loop'],
            },
          );
        }
        return ResponseBody.fromBytes(
          utf8.encode('<article><p>這是合法公開網頁內容，長度足夠通過正文門檻測試。</p></article>'),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      });

      final extractor = ShareContentExtractor(dio: dio);

      for (final badUrl in [
        'file:///etc/passwd',
        'content://com.android.providers/test',
        'http://localhost/admin',
        'http://127.0.0.1:8080/',
        'http://10.0.0.1/',
        'http://172.16.5.4/',
        'http://192.168.0.1/',
        'http://169.254.169.254/latest/meta-data',
        'http://0.0.0.0/',
        'http://[::1]/',
        'http://[fc00::1]/',
        'http://[fe80::1]/',
      ]) {
        await expectLater(
          () => extractor.extractFromUrl(badUrl),
          throwsA(
            isA<ShareExtractException>().having(
              (e) => e.code,
              'code',
              ShareExtractErrorCode.invalidUrl,
            ),
          ),
          reason: 'Should block $badUrl',
        );
      }

      await expectLater(
        () => extractor.extractFromUrl('https://example.com/redir-private'),
        throwsA(
          isA<ShareExtractException>().having(
            (e) => e.code,
            'code',
            ShareExtractErrorCode.invalidUrl,
          ),
        ),
      );

      await expectLater(
        () => extractor.extractFromUrl('https://example.com/redir-loop'),
        throwsA(
          isA<ShareExtractException>().having(
            (e) => e.code,
            'code',
            ShareExtractErrorCode.httpFailed,
          ),
        ),
      );
    });

    test('rejects HTML responses exceeding 5 MB limit', () async {
      final dio = Dio();
      final huge = Uint8List(ShareContentExtractor.defaultMaxHtmlBytes + 1024);
      dio.httpClientAdapter = _FakeShareHttpAdapter((options) {
        return ResponseBody.fromBytes(
          huge,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            Headers.contentLengthHeader: ['${huge.length}'],
          },
        );
      });

      final extractor = ShareContentExtractor(dio: dio);
      await expectLater(
        () => extractor.extractFromUrl('https://example.com/huge'),
        throwsA(
          isA<ShareExtractException>().having(
            (e) => e.code,
            'code',
            ShareExtractErrorCode.fileTooLarge,
          ),
        ),
      );
    });
  });

  group('ShareContentExtractor DOCX & legacy DOC', () {
    test('extracts headings and body while excluding del/delText/txbxContent/instrText/Fallback', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">
  <w:body>
    <w:p>
      <w:pPr><w:pStyle w:val="Heading1"/></w:pPr>
      <w:r><w:t>第一章：森林裡的早晨</w:t></w:r>
    </w:p>
    <w:p>
      <w:r><w:t>陽光灑在樹葉上。</w:t></w:r>
      <w:del><w:r><w:delText>舊草稿刪除文字</w:delText></w:r></w:del>
      <w:r><w:instrText>PAGE \\* MERGEFORMAT</w:instrText></w:r>
      <w:r><w:footnoteReference w:id="1"/></w:r>
      <w:r><w:t>小鳥開始唱歌。</w:t></w:r>
      <w:r><w:txbxContent><w:p><w:r><w:t>浮動文字方塊不可混入</w:t></w:r></w:p></w:txbxContent></w:r>
      <mc:Fallback><w:p><w:r><w:t>重複備援文字不可混入</w:t></w:r></w:p></mc:Fallback>
    </w:p>
  </w:body>
</w:document>
''';
      final extractor = ShareContentExtractor();
      final result = extractor.extractFromDocxBytes(_buildDocxBytes(xml));

      expect(result.sourceType, ShareSourceType.docx);
      expect(result.title, '第一章：森林裡的早晨');
      expect(result.text, '第一章：森林裡的早晨\n\n陽光灑在樹葉上。小鳥開始唱歌。');
      expect(result.text, isNot(contains('舊草稿刪除文字')));
      expect(result.text, isNot(contains('MERGEFORMAT')));
      expect(result.text, isNot(contains('浮動文字方塊')));
      expect(result.text, isNot(contains('重複備援文字')));
    });

    test('blocks document.xml exceeding uncompressed ZIP-bomb size limit', () {
      final padded = 'A' * 4096;
      final xml =
          '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
          '<w:body><w:p><w:r><w:t>$padded</w:t></w:r></w:p></w:body></w:document>';
      final extractor = ShareContentExtractor(maxDocumentXmlBytes: 512);

      expect(
        () => extractor.extractFromDocxBytes(_buildDocxBytes(xml)),
        throwsA(
          isA<ShareExtractException>().having(
            (e) => e.code,
            'code',
            ShareExtractErrorCode.fileTooLarge,
          ),
        ),
      );
    });

    test('rejects legacy .doc extension and OLE2 magic header', () async {
      final tempDir = await Directory.systemTemp.createTemp('readmate_doc_test_');
      try {
        final docByExt = File('${tempDir.path}/legacy.doc');
        await docByExt.writeAsBytes(utf8.encode('dummy'));

        final ole2ByMagic = File('${tempDir.path}/renamed.docx');
        await ole2ByMagic.writeAsBytes(<int>[
          0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00,
        ]);

        final extractor = ShareContentExtractor();
        for (final f in [docByExt, ole2ByMagic]) {
          await expectLater(
            () => extractor.extractFromFile(f.path),
            throwsA(
              isA<ShareExtractException>().having(
                (e) => e.code,
                'code',
                ShareExtractErrorCode.unsupportedLegacyDoc,
              ),
            ),
          );
        }
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('ShareContentExtractor PDF & truncation', () {
    test('handles scanned PDF error and truncates long text at sentence boundary with 12000 default cap', () async {
      final scannedExtractor = ShareContentExtractor(
        pdfExtractor: _FakePdfTextExtractor((_, __) async {
          return const PdfExtractOutput(
            text: '   \n\n  ',
            pageCount: 3,
            reachedLimitEarly: false,
          );
        }),
      );
      await expectLater(
        () => scannedExtractor.extractFromPdfFile('dummy.pdf'),
        throwsA(
          isA<ShareExtractException>().having(
            (e) => e.code,
            'code',
            ShareExtractErrorCode.scannedPdfNoText,
          ),
        ),
      );

      final sentence = '這是一段適合閱讀練習的完整句子。'; // 16 字
      final longDoc = List.generate(900, (_) => sentence).join(''); // 14400 字 > 12000
      final normalExtractor = ShareContentExtractor(
        pdfExtractor: _FakePdfTextExtractor((_, maxChars) async {
          expect(maxChars, 12000);
          return PdfExtractOutput(
            text: longDoc,
            pageCount: 15,
            reachedLimitEarly: true,
          );
        }),
      );
      final res = await normalExtractor.extractFromPdfFile('storybook.pdf');

      expect(res.sourceType, ShareSourceType.pdf);
      expect(res.wasTruncated, isTrue);
      expect(res.originalCharCount, 14400);
      expect(res.pageCount, 15);
      expect(res.text.length, lessThanOrEqualTo(12000));
      expect(res.text, endsWith('。'));
    });

    test('protects decimal numbers during sentence-boundary truncation', () {
      final input = '${'測' * 80}數值為6.14且穩定。${'後' * 30}';
      final out = ShareContentExtractor.truncateAtSentenceBoundary(input, 86);
      expect(out.wasTruncated, isTrue);
      expect(out.text, isNot(endsWith('6.')));
    });

    test('smart shared-text routing fetches title+single URL and keeps long prose or multi-URL text intact', () async {
      var httpCalls = 0;
      final dio = Dio();
      dio.httpClientAdapter = _FakeShareHttpAdapter((options) {
        httpCalls++;
        return ResponseBody.fromBytes(
          utf8.encode('<article><p>這是一篇從新聞分享連結成功抓回來的完整報導內容，字數足夠通過門檻。</p></article>'),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      });

      final extractor = ShareContentExtractor(dio: dio);

      // 1. 標題＋單一 URL → 觸發抓網頁，並以剩餘標題兜底
      final newsRes = await extractor.extractFromSharedText(
        '【快訊】台積電法說會重點\nhttps://example.com/news',
      );
      expect(httpCalls, 1);
      expect(newsRes.sourceType, ShareSourceType.url);
      expect(newsRes.title, '【快訊】台積電法說會重點');
      expect(newsRes.text, contains('完整報導內容'));

      // 2. > 120 字長文末尾附連結 → 保留全文不觸發 HTTP
      final longBody = '${'這是一段很長的心得分享內容。' * 10}\n參考：https://example.com/ref';
      expect(longBody.length, greaterThan(130));
      final longRes = await extractor.extractFromSharedText(longBody);
      expect(httpCalls, 1);
      expect(longRes.sourceType, ShareSourceType.plainText);
      expect(longRes.text, contains('很長的心得分享內容'));
      expect(longRes.text, contains('https://example.com/ref'));

      // 3. 多連結貼文 → 保留全文不觸發 HTTP
      final multiUrl = '推薦兩個好網站 https://example.com/a 和 https://example.com/b';
      final multiRes = await extractor.extractFromSharedText(multiUrl);
      expect(httpCalls, 1);
      expect(multiRes.sourceType, ShareSourceType.plainText);
      expect(multiRes.text, multiUrl);
    });
  });
}
