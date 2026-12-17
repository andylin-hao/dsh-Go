import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/remote_agents_state.dart';
import 'package:dsh_app/ui/remote_agents/agent_chat_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_link/dsh_link.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// 1x1 transparent PNG.
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Widget _wrap(Widget child) => MaterialApp(
  locale: AppLocale.zhCN,
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  theme: buildLightTheme(),
  home: Scaffold(body: child),
);

void main() {
  test('safeAgentCacheFileName caps long CJK filenames under POSIX NAME_MAX while keeping extension', () {
    final longName = '${'超长中文截图名称' * 20}.png';
    final safe = safeAgentCacheFileName('f123456789abc', longName);
    expect(safe.endsWith('.png'), isTrue);
    expect(utf8.encode('$safe.part').length, lessThanOrEqualTo(185));
    expect(safe.startsWith('f123456789abc_'), isTrue);
  });

  testWidgets('AgentFileView auto-downloads image, displays progress, and renders image', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dsh-agent-file-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final imgFile = File('${dir.path}/sample.png')..writeAsBytesSync(_pngBytes);

    final completer = Completer<File?>();
    void Function(int, int)? reportProgress;

    const item = AgentFileItem(
      seq: 1,
      fileId: 'f1',
      name: 'sample.png',
      mimeType: 'image/png',
      size: 1000,
      isImage: true,
    );

    await tester.pumpWidget(
      _wrap(
        AgentFileView(
          item: item,
          onDownload: (_, {onProgress}) {
            reportProgress = onProgress;
            return completer.future;
          },
        ),
      ),
    );

    expect(find.text('正在下载…'), findsOneWidget);

    reportProgress?.call(500, 1000);
    await tester.pump();
    expect(find.text('正在下载… 50%'), findsOneWidget);

    completer.complete(imgFile);
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('正在下载'), findsNothing);
  });

  testWidgets('AgentFileView exits loading state on exception and retries on reconnect or tap', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dsh-agent-file-err-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final imgFile = File('${dir.path}/retry.png')..writeAsBytesSync(_pngBytes);

    var attempts = 0;
    const item = AgentFileItem(
      seq: 2,
      fileId: 'f2',
      name: 'retry.png',
      mimeType: 'image/png',
      size: 512,
      isImage: true,
    );

    await tester.pumpWidget(
      _wrap(
        AgentFileView(
          item: item,
          attached: false,
          onDownload: (_, {onProgress}) async {
            attempts++;
            if (attempts == 1) throw const FileSystemException('simulated error');
            return imgFile;
          },
        ),
      ),
    );
    await tester.pump();

    expect(attempts, 1);
    expect(find.text('正在下载…'), findsNothing);
    expect(find.text('文件加载失败，点按重试'), findsOneWidget);

    // Re-attaching automatically retries once.
    await tester.pumpWidget(
      _wrap(
        AgentFileView(
          item: item,
          attached: true,
          onDownload: (_, {onProgress}) async {
            attempts++;
            return imgFile;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(attempts, 2);
    expect(find.byType(Image), findsOneWidget);
  });
}
