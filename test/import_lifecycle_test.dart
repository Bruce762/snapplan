import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:snapplan/image_text.dart';
import 'package:snapplan/import_flow.dart';
import 'package:snapplan/items.dart';
import 'package:snapplan/proposals.dart';

class _ControlledProposals extends ProposalService {
  final result = Completer<List<Proposal>>();
  final inputs = <String>[];

  @override
  Future<List<Proposal>> propose({
    required String text,
    required String apiKey,
    DateTime? baseDate,
    List<OcrBlock> lines = const [],
    String? logContext,
  }) {
    inputs.add(text);
    return result.future;
  }

  void finishWith(String title) {
    result.complete([
      Proposal(kind: ItemKind.event, title: title, sourceText: title),
    ]);
  }
}

class _Batch {
  _Batch(this.image);

  final File image;
  final ocr = Completer<OcrDocument>();
  final proposals = _ControlledProposals();
  final saves = <List<PlanItem>>[];

  Widget buildPage(BuildContext context) => ImportFlowPage(
    imagePath: image.path,
    recognize: (path) {
      expect(path, image.path);
      return ocr.future;
    },
    proposals: proposals,
    readApiKey: () async => 'test-only',
    onSettings: () async {},
    saveItems: (selected) async {
      saves.add(selected);
      return selected.length;
    },
  );

  void open(NavigatorState navigator) {
    navigator.push<int>(MaterialPageRoute(builder: buildPage));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late File firstImage;
  late File secondImage;

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync('snapplan_lifecycle_');
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4zwAE/xkgFAAb8gP91pbyKwAAAABJRU5ErkJggg==',
    );
    firstImage = File('${directory.path}/first.png')..writeAsBytesSync(bytes);
    secondImage = File('${directory.path}/second.png')..writeAsBytesSync(bytes);
    final codec = await ui.instantiateImageCodec(firstImage.readAsBytesSync());
    final frame = await codec.getNextFrame();
    expect((frame.image.width, frame.image.height), (2, 2));
    frame.image.dispose();
    codec.dispose();
  });
  tearDownAll(() => directory.deleteSync(recursive: true));

  Future<NavigatorState> launch(WidgetTester tester, {_Batch? initial}) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('行程')),
        initialRoute: initial == null ? '/' : '/import',
        routes: {if (initial != null) '/import': initial.buildPage},
      ),
    );
    return navigator.currentState!;
  }

  testWidgets('receipt, OCR, proposal and review appear before any save', (
    tester,
  ) async {
    final batch = _Batch(firstImage);
    await launch(tester, initial: batch);
    expect(find.text('已收到圖片'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);

    await tester.pump();
    expect(find.text('正在辨識文字'), findsOneWidget);
    expect(batch.proposals.inputs, isEmpty);
    batch.ocr.complete(const OcrDocument('週五交報告'));
    await tester.pump();
    expect(find.text('正在整理事項'), findsOneWidget);
    expect(batch.proposals.inputs, ['週五交報告']);
    expect(batch.saves, isEmpty);

    batch.proposals.finishWith('週五交報告');
    await tester.pumpAndSettle();
    expect(find.text('核對事項'), findsOneWidget);
    expect(find.text('對應原文　週五交報告'), findsOneWidget);
    expect(find.text('無法預覽圖片'), findsNothing);
    expect(batch.saves, isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('行程'), findsOneWidget);
    expect(batch.saves, isEmpty);
  });

  for (final cancelDuringOcr in [true, false]) {
    final stage = cancelDuringOcr ? 'OCR' : 'GPT';
    testWidgets(
      'late $stage from a cancelled batch cannot overwrite the next review',
      (tester) async {
        final navigator = await launch(tester);
        final old = _Batch(firstImage)..open(navigator);
        await tester.pump();
        await tester.pump();
        if (!cancelDuringOcr) {
          old.ocr.complete(const OcrDocument('第一批原文'));
          await tester.pump();
        }
        expect(
          find.text(cancelDuringOcr ? '正在辨識文字' : '正在整理事項'),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        final next = _Batch(secondImage)..open(navigator);
        await tester.pump();
        next.ocr.complete(const OcrDocument('第二批原文'));
        await tester.pump();
        next.proposals.finishWith('第二批的新事項');
        await tester.pumpAndSettle();
        expect(find.text('對應原文　第二批的新事項'), findsOneWidget);

        if (cancelDuringOcr) {
          old.ocr.complete(const OcrDocument('第一批原文'));
        } else {
          old.proposals.finishWith('第一批的舊事項');
        }
        await tester.pumpAndSettle();
        expect(old.proposals.inputs, cancelDuringOcr ? isEmpty : ['第一批原文']);
        expect(next.proposals.inputs, ['第二批原文']);
        expect(find.text('對應原文　第二批的新事項'), findsOneWidget);
        expect(find.textContaining('第一批'), findsNothing);
        expect(tester.takeException(), isNull);
        expect(old.saves, isEmpty);
        expect(next.saves, isEmpty);
      },
    );
  }
}
