import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/api/api_service.dart';
import 'package:peipal/data/services/generation/pipeline_executor.dart';
import 'package:peipal/data/services/generation/stage_prompt_compiler.dart';
import 'package:peipal/data/services/privacy/bert_wordpiece_tokenizer.dart';
import 'package:peipal/data/services/privacy/local_ner_engine.dart';
import 'package:peipal/data/services/privacy/ner_model_loader.dart';
import 'package:peipal/data/services/privacy/privacy_redaction_config.dart';
import 'package:peipal/data/services/privacy/privacy_redactor.dart';
import 'package:peipal/domain/generation/generation_plan.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/patient.dart';
import 'package:peipal/domain/models/pipeline_graph.dart';
import 'package:peipal/domain/models/template.dart';

class _CapturingApiService extends ApiService {
  final List<String> sentUserPrompts = [];
  final List<String> scriptedResponses;
  int _idx = 0;

  _CapturingApiService(this.scriptedResponses);

  @override
  Future<String> chatCompletion({
    required String systemPrompt,
    required String userPrompt,
    List<Map<String, String>>? historyMessages,
    bool jsonMode = false,
    Map<String, dynamic>? jsonSchema,
    String? reasoningEffortOverride,
    void Function(String chunk, String accumulated)? onChunk,
    void Function(String reasoning, String content)? onStreamDetail,
    CancelToken? cancelToken,
  }) async {
    sentUserPrompts.add(userPrompt);
    return scriptedResponses[_idx++];
  }
}

class _FakeNerEngine implements PrivacyNerEngine {
  final Map<String, List<NerSpan>> responses;
  int callCount = 0;

  _FakeNerEngine(this.responses);

  @override
  Future<PrivacyNerStatus> getStatus() async => const PrivacyNerStatus(
        source: PrivacyNerModelSource.bundled,
        version: 'test-v1',
        isReady: true,
      );

  @override
  Future<List<NerSpan>> predict(String text) async {
    callCount++;
    return responses[text] ?? const [];
  }
}

void main() {
  group('BertWordPieceTokenizer', () {
    late BertWordPieceTokenizer tokenizer;

    setUpAll(() {
      final vocabFile = File('assets/models/privacy_ner/vocab.txt');
      expect(vocabFile.existsSync(), isTrue,
          reason: 'Bundled vocab.txt should exist');
      tokenizer =
          BertWordPieceTokenizer.fromVocabText(vocabFile.readAsStringSync());
    });

    test('loads 21,128 Chinese BERT tokens and maps exact UTF-16 offsets', () {
      expect(tokenizer.vocabSize, 21128);
      const text = '姓名：张伟明，手机13812345678';
      final chunks = tokenizer.encodeChunked(text);
      expect(chunks, hasLength(1));

      final chunk = chunks.first;
      expect(chunk.inputIds.first, tokenizer.clsId);
      expect(chunk.inputIds.last, tokenizer.sepId);
      expect(chunk.offsets.first, (0, 0));
      expect(chunk.offsets.last, (0, 0));

      // Verify reconstructed substrings from non-special offsets match source.
      final slices = <String>[];
      for (var i = 1; i < chunk.offsets.length - 1; i++) {
        final (s, e) = chunk.offsets[i];
        slices.add(text.substring(s, e));
      }
      expect(slices.join(''), text);
    });

    test('chunks long OCR documents with sliding-window overlap', () {
      final longText = List.generate(700, (i) => '测').join();
      final chunks = tokenizer.encodeChunked(
        longText,
        maxSeqLen: 512,
        overlapTokens: 64,
      );
      expect(chunks.length, greaterThanOrEqualTo(2));
      for (final c in chunks) {
        expect(c.inputIds.length, lessThanOrEqualTo(512));
        expect(c.inputIds.first, tokenizer.clsId);
        expect(c.inputIds.last, tokenizer.sepId);
      }
      // Second chunk overlaps the end of the first chunk.
      final firstLastOffset = chunks[0].offsets[chunks[0].offsets.length - 2].$2;
      final secondFirstOffset = chunks[1].offsets[1].$1;
      expect(secondFirstOffset, lessThan(firstLastOffset));
    });
  });

  group('OnnxPrivacyNerEngine.decodeBioFromLogits', () {
    test('decodes BIO spans including OCR split-character Chinese names', () {
      const text = '姓名：李 雷，家属赵强';
      // Offsets for: [CLS], 姓, 名, ：, 李, 雷, ，, 家, 属, 赵, 强, [SEP]
      final offsets = <(int, int)>[
        (0, 0),
        (0, 1),
        (1, 2),
        (2, 3),
        (3, 4),
        (5, 6),
        (6, 7),
        (7, 8),
        (8, 9),
        (9, 10),
        (10, 11),
        (0, 0),
      ];
      List<double> oneHot(int idx) =>
          List<double>.generate(9, (i) => i == idx ? 10.0 : 0.0);

      final logits = [
        oneHot(0), // [CLS]
        oneHot(0), // 姓
        oneHot(0), // 名
        oneHot(0), // ：
        oneHot(1), // B-PER 李
        oneHot(2), // I-PER 雷 (start=5 <= prevEnd=4 + 2)
        oneHot(0), // ，
        oneHot(0), // 家
        oneHot(0), // 属
        oneHot(1), // B-PER 赵
        oneHot(2), // I-PER 强
        oneHot(0), // [SEP]
      ];

      final spans = OnnxPrivacyNerEngine.decodeBioFromLogits(
        text: text,
        offsets: offsets,
        seqLogits: logits,
        id2label: PrivacyNerModelLoader.defaultId2Label,
      );

      expect(spans, hasLength(2));
      expect(spans[0].type, 'PER');
      expect(spans[0].text, '李 雷');
      expect(spans[0].score, greaterThan(0.95));
      expect(spans[1].type, 'PER');
      expect(spans[1].text, '赵强');
    });
  });

  group('PrivacyRedactor', () {
    test('validates ISO 7064 18-digit ID checksum and Luhn bank card', () {
      expect(PrivacyRedactor.isValidChineseId18('11010519491231002X'), isTrue);
      expect(PrivacyRedactor.isValidChineseId18('110105194912310021'), isFalse);
      // 18-digit arbitrary device/barcode number fails checksum.
      expect(PrivacyRedactor.isValidChineseId18('123456202501019999'), isFalse);

      expect(PrivacyRedactor.isValidLuhn('6222021234567890128'), isTrue);
      expect(PrivacyRedactor.isValidLuhn('6222021234567890120'), isFalse);
    });

    test('redacts known 2-char/3-char names, OCR split names, structured PII & form anchors',
        () async {
      const ocrText =
          '检验报告单\n姓 名：李 雷  住院号：ZY202503180042\n申请医师：王芳\n'
          '身份证11010519491231002X，手机13812345678，座机010-65296114，邮箱lilei@example.com，'
          '银行卡6222021234567890128，设备条码123456202501019999。\n'
          '备注：李雷复查结果已由王芳复核。';

      final result = await PrivacyRedactor.redactSingleText(
        text: ocrText,
        config: const PrivacyRedactionConfig(
          level: PrivacyRedactionLevel.standard,
          useLocalNer: false,
        ),
        knownNames: const ['李雷'],
        knownIds: const ['ZY202503180042'],
      );

      final out = result.redactedText;
      expect(out, isNot(contains('李 雷')));
      expect(out, isNot(contains('李雷')));
      expect(out, isNot(contains('王芳')));
      expect(out, isNot(contains('ZY202503180042')));
      expect(out, isNot(contains('11010519491231002X')));
      expect(out, isNot(contains('13812345678')));
      expect(out, isNot(contains('010-65296114')));
      expect(out, isNot(contains('lilei@example.com')));
      expect(out, isNot(contains('6222021234567890128')));

      // Non-ID 18-digit barcode failing checksum must NOT be falsely redacted.
      expect(out, contains('123456202501019999'));
      // Domain-agnostic placeholders used consistently ("李 雷" and "李雷" -> same [姓名1]).
      expect(out, contains('[姓名1]'));
      expect(out, contains('[姓名2]'));
      expect(out, isNot(contains('[患者')));
    });

    test('protects medical eponyms/drugs and clinical departments while using NER spans',
        () async {
      const text =
          '北京协和医院心内科记录：患者由赵强陪同，住上海市徐汇区漕溪北路88号302室。'
          '否认霍奇金淋巴瘤、克罗恩病史，予杜冷丁镇痛、林格氏液补液，查体巴宾斯基征阴性，带药布洛芬缓释胶囊。'
          '曾在华西医院消化内科就诊。';

      NerSpan spanOf(String type, String sub, double score) {
        final idx = text.indexOf(sub);
        expect(idx, greaterThanOrEqualTo(0), reason: 'Missing "$sub"');
        return NerSpan(
          type: type,
          start: idx,
          end: idx + sub.length,
          text: sub,
          score: score,
        );
      }

      final fakeNer = _FakeNerEngine({
        text: [
          spanOf('ORG', '北京协和医院', 0.98),
          spanOf('ORG', '心内科', 0.88),
          spanOf('PER', '赵强', 0.99),
          spanOf('LOC', '上海市', 1.0),
          spanOf('LOC', '徐汇区', 0.95),
          spanOf('LOC', '漕溪北路88号302室', 0.92),
          // Simulated false-positive medical eponyms/drugs from general NER:
          spanOf('PER', '霍奇金', 0.95),
          spanOf('PER', '克罗恩', 0.91),
          spanOf('PER', '杜冷丁', 0.93),
          spanOf('PER', '林格', 0.94),
          spanOf('PER', '查体巴宾斯基', 0.78),
          spanOf('PER', '布洛芬', 0.94),
          spanOf('ORG', '华西医院消化内科', 0.98),
        ],
      });

      // Standard mode: redacts name + merged detailed address, preserves hospital & medical terms.
      final std = await PrivacyRedactor.redactSingleText(
        text: text,
        config: const PrivacyRedactionConfig(
          level: PrivacyRedactionLevel.standard,
          useLocalNer: true,
        ),
        nerEngine: fakeNer,
      );
      expect(std.redactedText, isNot(contains('赵强')));
      expect(std.redactedText, isNot(contains('漕溪北路88号302室')));
      expect(std.redactedText, contains('[地址1]'));
      // All medical trap terms preserved:
      for (final term in const [
        '霍奇金淋巴瘤',
        '克罗恩病',
        '杜冷丁',
        '林格氏液',
        '巴宾斯基征',
        '布洛芬缓释胶囊',
        '心内科',
      ]) {
        expect(std.redactedText, contains(term), reason: 'Should keep "$term"');
      }

      // Strict mode: also redacts hospital names while preserving departments.
      final strict = await PrivacyRedactor.redactSingleText(
        text: text,
        config: const PrivacyRedactionConfig(
          level: PrivacyRedactionLevel.strict,
          useLocalNer: true,
        ),
        nerEngine: fakeNer,
      );
      expect(strict.redactedText, isNot(contains('北京协和医院')));
      expect(strict.redactedText, isNot(contains('华西医院')));
      expect(strict.redactedText, contains('心内科'));
      expect(strict.redactedText, contains('消化内科'));
    });

    test('StagePromptCompiler redacts all outbound sections and keeps multi-stage prefix identical',
        () async {
      final patient = Patient(
        id: 'p1',
        name: '张三',
        gender: Gender.male,
        age: 42,
        medicalRecordNumber: 'MR20250099',
        notes: '联系人李四 13900139000',
      );
      final slot1 = TemplateSlot(
        key: 's1',
        label: '摘要',
        type: SlotType.text,
        order: 0,
      );
      final slot2 = TemplateSlot(
        key: 's2',
        label: '建议',
        type: SlotType.text,
        order: 1,
      );
      final template = Template(
        id: 't1',
        name: '记录单',
        slots: [slot1, slot2],
      );
      final ocrMsg = Message.photo(
        patientId: 'p1',
        filePaths: const ['/tmp/a.jpg'],
        fileSizes: const [1024],
      ).copyWith(
        extractedText: '姓名：张 三  审核者：王五\n主诉：头痛3天。',
      );
      final asrMsg = Message.voice(
        patientId: 'p1',
        filePath: '/tmp/a.wav',
        fileSize: 2048,
        durationMs: 1000,
      ).copyWith(
        transcribedText: '张三说他朋友赵六陪着来的，电话13800138000',
      );
      final histMsg = Message.generatedRecord(
        patientId: 'p1',
        templateId: 't1',
        recordJson: '{"摘要": "张三既往记录"}',
      );

      final fakeNer = _FakeNerEngine({
        asrMsg.transcribedText!: [
          NerSpan(
            type: 'PER',
            start: asrMsg.transcribedText!.indexOf('赵六'),
            end: asrMsg.transcribedText!.indexOf('赵六') + 2,
            text: '赵六',
            score: 0.99,
          ),
        ],
      });

      final plan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: [ocrMsg, asrMsg],
        historicalRecords: [histMsg],
        extraInstructions: '补充说明：张三对青霉素过敏',
        now: DateTime(2026, 1, 1, 10, 0),
        privacyConfig: PrivacyRedactionConfig.defaults,
      );

      final session = await StagePromptCompiler.prepareRedactionSession(
        plan,
        nerEngine: fakeNer,
      );
      final stage1 = StagePromptCompiler.compile(
        plan: plan,
        batchSlots: [slot1],
        accumulatedOutputs: const {},
        refTime: plan.now,
        redactionSession: session,
      );
      final stage2 = StagePromptCompiler.compile(
        plan: plan,
        batchSlots: [slot2],
        accumulatedOutputs: const {'s1': '头痛3天'},
        refTime: plan.now,
        redactionSession: session,
      );

      for (final leaked in const [
        '张三',
        '张 三',
        'MR20250099',
        '李四',
        '王五',
        '赵六',
        '13900139000',
        '13800138000',
      ]) {
        expect(stage1.userPrompt, isNot(contains(leaked)),
            reason: 'Stage 1 leaked "$leaked"');
        expect(stage2.userPrompt, isNot(contains(leaked)),
            reason: 'Stage 2 leaked "$leaked"');
      }

      // Clinical facts remain intact.
      expect(stage1.userPrompt, contains('头痛3天'));
      expect(stage1.userPrompt, contains('青霉素过敏'));
      expect(stage1.userPrompt, contains('42岁'));

      // Prefix before stage-specific section must be 100% identical across stages.
      final marker = '【当前生成时间】：';
      final p1Prefix =
          stage1.userPrompt.substring(0, stage1.userPrompt.indexOf(marker));
      final p2Prefix =
          stage2.userPrompt.substring(0, stage2.userPrompt.indexOf(marker));
      expect(p2Prefix, equals(p1Prefix));

      // Manual prompt compilation also redacts cleanly.
      final flat = StagePromptCompiler.compileFlatManualPrompt(
        plan,
        redactionSession: session,
      );
      expect(flat, isNot(contains('张三')));
      expect(flat, isNot(contains('赵六')));
      expect(flat, isNot(contains('MR20250099')));
    });

    test('level off disables redaction completely', () async {
      const raw = '姓名：张三，电话13812345678';
      final result = await PrivacyRedactor.redactSingleText(
        text: raw,
        config: PrivacyRedactionConfig.disabled,
        knownNames: const ['张三'],
      );
      expect(result.redactedText, raw);
      expect(result.restoredText, raw);
      expect(result.stats.hasRedactions, isFalse);
    });

    test('whitelistTerms protects phrases across all layers and medical guard is toggleable',
        () async {
      const text = '联系人：张三丰，曾用杜冷丁镇痛，电话13812345678。';
      final fakeNer = _FakeNerEngine({
        text: [
          NerSpan(
            type: 'PER',
            start: text.indexOf('张三丰'),
            end: text.indexOf('张三丰') + 3,
            text: '张三丰',
            score: 0.99,
          ),
          NerSpan(
            type: 'PER',
            start: text.indexOf('杜冷丁'),
            end: text.indexOf('杜冷丁') + 3,
            text: '杜冷丁',
            score: 0.95,
          ),
        ],
      });

      final withWhitelist = await PrivacyRedactor.redactSingleText(
        text: text,
        config: const PrivacyRedactionConfig(
          level: PrivacyRedactionLevel.standard,
          useLocalNer: true,
          preserveDomainTerms: true,
          whitelistTerms: ['张三丰'],
        ),
        knownNames: const ['张三丰'],
        nerEngine: fakeNer,
      );
      expect(withWhitelist.redactedText, contains('张三丰'));
      expect(withWhitelist.redactedText, contains('杜冷丁'));
      expect(withWhitelist.redactedText, isNot(contains('13812345678')));

      // When preserveDomainTerms is turned off, NER-detected "杜冷丁" is redacted.
      final withoutDomainGuard = await PrivacyRedactor.redactSingleText(
        text: text,
        config: const PrivacyRedactionConfig(
          level: PrivacyRedactionLevel.standard,
          useLocalNer: true,
          preserveDomainTerms: false,
        ),
        nerEngine: fakeNer,
      );
      expect(withoutDomainGuard.redactedText, isNot(contains('杜冷丁')));
    });

    test('restores placeholders cleanly after all multi-stage batches without leaking mid-pipeline',
        () async {
      final patient = Patient(
        id: 'p1',
        name: '李雷',
        gender: Gender.male,
        age: 35,
        medicalRecordNumber: 'CASE-8899',
      );
      final s1 = TemplateSlot(key: 's1', label: '首段', type: SlotType.text, order: 0);
      final s2 = TemplateSlot(key: 's2', label: '尾段', type: SlotType.text, order: 1);
      final template = Template(
        id: 't_multi',
        name: '多阶段文档',
        slots: [s1, s2],
        pipeline: PipelineGraph(
          nodes: [
            PipelineNode(id: 'n1', label: '阶段1', col: 0, row: 0, slotKeys: ['s1']),
            PipelineNode(id: 'n2', label: '阶段2', col: 1, row: 0, slotKeys: ['s2']),
          ],
          edges: [PipelineEdge(from: 'n1', to: 'n2')],
        ),
      );
      final msg = Message.photo(
        patientId: 'p1',
        filePaths: const ['/tmp/1.jpg'],
        fileSizes: const [100],
      ).copyWith(extractedText: '姓 名：李 雷  电话：13812345678');

      final api = _CapturingApiService([
        '{"s1": "[姓名1] 编号[编号1] 联系[电话1]"}',
        '{"s2": "复核确认 [姓名 1] 已登记"}',
      ]);
      final executor = PipelineExecutor(api, nerEngine: _FakeNerEngine(const {}));

      final plan = GenerationPlan(
        template: template,
        patient: patient,
        rawChatStream: [msg],
        historicalRecords: const [],
        privacyConfig: const PrivacyRedactionConfig(
          level: PrivacyRedactionLevel.standard,
          useLocalNer: false,
          restoreOutput: true,
        ),
      );

      final result = await executor.execute(plan: plan);
      expect(result.isSuccess, isTrue);

      // Neither stage 1 nor stage 2 outbound prompt may ever contain raw PII!
      expect(api.sentUserPrompts, hasLength(2));
      for (final outbound in api.sentUserPrompts) {
        expect(outbound, isNot(contains('李雷')));
        expect(outbound, isNot(contains('李 雷')));
        expect(outbound, isNot(contains('CASE-8899')));
        expect(outbound, isNot(contains('13812345678')));
      }
      // Stage 2 receives redacted placeholder from Stage 1, NOT restored name.
      expect(api.sentUserPrompts[1], contains('[姓名1]'));

      // Final returned fieldValues are restored to clean original text (including `[姓名 1]`!).
      expect(result.fieldValues['s1'], '李雷 编号CASE-8899 联系13812345678');
      expect(result.fieldValues['s2'], '复核确认 李雷 已登记');
    });
  });
}
