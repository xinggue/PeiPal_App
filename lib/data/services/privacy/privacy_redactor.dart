import 'local_ner_engine.dart';
import 'privacy_redaction_config.dart';

/// Category of redacted entity, using domain-agnostic placeholder prefixes.
enum RedactionCategory {
  name('姓名'),
  recordId('编号'),
  idCard('证件号'),
  phone('电话'),
  email('邮箱'),
  bankCard('银行卡'),
  address('地址'),
  org('机构'),
  custom('敏感词');

  final String placeholderPrefix;
  const RedactionCategory(this.placeholderPrefix);
}

class PrivacyRedactionStats {
  final Map<RedactionCategory, int> countsByCategory;
  final bool usedLocalNer;
  final int elapsedMs;

  const PrivacyRedactionStats({
    this.countsByCategory = const {},
    this.usedLocalNer = false,
    this.elapsedMs = 0,
  });

  int get totalReplacements =>
      countsByCategory.values.fold(0, (sum, v) => sum + v);

  bool get hasRedactions => totalReplacements > 0;
}

class PrivacyRedactionTestResult {
  final String redactedText;
  final String restoredText;
  final PrivacyRedactionStats stats;
  final Map<String, String> placeholderToOriginal;

  const PrivacyRedactionTestResult({
    required this.redactedText,
    required this.restoredText,
    required this.stats,
    required this.placeholderToOriginal,
  });
}

class _SpanMatch {
  final int start;
  final int end;
  final RedactionCategory category;
  final String normalizedKey;
  final int priority;

  const _SpanMatch({
    required this.start,
    required this.end,
    required this.category,
    required this.normalizedKey,
    required this.priority,
  });
}

/// Deterministic, session-scoped redactor built once per outbound request/plan.
///
/// Guarantees that the same entity maps to the exact same placeholder across
/// all stages of a multi-stage prompt, preserving LLM prefix cache stability.
class PrivacyRedactionSession {
  final PrivacyRedactionConfig config;
  final bool usedLocalNer;

  final List<({String raw, String norm, RedactionCategory category})>
      _knownEntities;
  final Map<String, List<NerSpan>> _nerSpansByText;
  final Map<String, String> _preferredOriginals = {};

  // Placeholder allocation tables (deterministic within session).
  final Map<RedactionCategory, Map<String, String>> _entityToPlaceholder = {};
  final Map<String, String> _placeholderToOriginal = {};
  final Map<RedactionCategory, int> _counters = {};
  final Map<RedactionCategory, int> _replacementCounts = {};

  PrivacyRedactionSession._(
    this._knownEntities,
    this._nerSpansByText, {
    required this.config,
    required this.usedLocalNer,
  }) {
    for (final e in _knownEntities) {
      _preferredOriginals.putIfAbsent('${e.category.name}:${e.norm}', () => e.raw);
    }
  }

  /// No-op session when redaction is disabled.
  factory PrivacyRedactionSession.passthrough() => PrivacyRedactionSession._(
        const [],
        const {},
        config: PrivacyRedactionConfig.disabled,
        usedLocalNer: false,
      );

  bool get isEnabled => config.isEnabled;

  Map<String, String> get placeholderToOriginal =>
      Map.unmodifiable(_placeholderToOriginal);

  PrivacyRedactionStats stats({int elapsedMs = 0}) => PrivacyRedactionStats(
        countsByCategory: Map.unmodifiable(_replacementCounts),
        usedLocalNer: usedLocalNer,
        elapsedMs: elapsedMs,
      );

  /// Redacts a single known name field (e.g. session title / subject name).
  String redactSubjectName(String name) {
    final trimmed = name.trim();
    if (!isEnabled || trimmed.isEmpty) return trimmed;
    final norm = PrivacyRedactor._normalizeKey(trimmed);
    return _allocatePlaceholder(RedactionCategory.name, norm, trimmed);
  }

  /// Redacts a single known identifier field (e.g. record/case number).
  String redactSubjectId(String id) {
    final trimmed = id.trim();
    if (!isEnabled || trimmed.isEmpty) return trimmed;
    final norm = PrivacyRedactor._normalizeKey(trimmed);
    return _allocatePlaceholder(RedactionCategory.recordId, norm, trimmed);
  }

  /// Synchronously and deterministically redacts [text] using the pre-built
  /// session vocabulary, structured patterns, form anchors, and cached NER spans.
  String redact(String text) {
    if (!isEnabled || text.isEmpty) return text;

    final matches = <_SpanMatch>[];

    // 1. Known entities (subject name, custom terms, cross-propagated names/IDs).
    for (final entity in _knownEntities) {
      if (entity.norm.isEmpty) continue;
      final pattern = PrivacyRedactor._buildWhitespaceTolerantPattern(entity.raw);
      for (final m in pattern.allMatches(text)) {
        if (m.end <= m.start) continue;
        // Avoid matching short 2-char alphanumeric IDs inside longer English words.
        if (entity.category == RedactionCategory.recordId &&
            !PrivacyRedactor._hasAlphaNumBoundary(text, m.start, m.end)) {
          continue;
        }
        matches.add(_SpanMatch(
          start: m.start,
          end: m.end,
          category: entity.category,
          normalizedKey: entity.norm,
          priority: 100,
        ));
      }
    }

    // 2. High-precision structured PII patterns.
    PrivacyRedactor._collectStructuredMatches(text, matches);

    // 3. Key-value form anchors (record IDs, addresses, names).
    PrivacyRedactor._collectFormAnchorMatches(
      text,
      matches,
      preserveDomainTerms: config.preserveDomainTerms,
    );

    // 4. Local NER spans (addresses in standard; orgs + shorter locations in strict).
    final nerSpans = _nerSpansByText[text];
    if (nerSpans != null && nerSpans.isNotEmpty) {
      PrivacyRedactor._collectNerMatches(
        text: text,
        spans: nerSpans,
        level: config.level,
        preserveDomainTerms: config.preserveDomainTerms,
        matches: matches,
      );
    }

    if (matches.isEmpty) return text;

    // Filter out any candidate match overlapping user-defined whitelist terms.
    final protectedRanges =
        PrivacyRedactor._collectWhitelistRanges(text, config.whitelistTerms);
    if (protectedRanges.isNotEmpty) {
      matches.removeWhere(
        (m) => protectedRanges.any((r) => m.start < r.$2 && m.end > r.$1),
      );
    }
    if (matches.isEmpty) return text;

    // Resolve overlaps: higher priority first, then longer span, then earlier start.
    matches.sort((a, b) {
      final p = b.priority.compareTo(a.priority);
      if (p != 0) return p;
      final len = (b.end - b.start).compareTo(a.end - a.start);
      if (len != 0) return len;
      return a.start.compareTo(b.start);
    });

    final accepted = <_SpanMatch>[];
    for (final candidate in matches) {
      final overlaps = accepted.any(
        (existing) =>
            candidate.start < existing.end && candidate.end > existing.start,
      );
      if (!overlaps) {
        accepted.add(candidate);
      }
    }

    // Apply in document order so placeholder indices increment top-to-bottom.
    accepted.sort((a, b) => a.start.compareTo(b.start));

    final buffer = StringBuffer();
    var cursor = 0;
    for (final span in accepted) {
      if (span.start > cursor) {
        buffer.write(text.substring(cursor, span.start));
      }
      final rawFragment = text.substring(span.start, span.end);
      final placeholder = _allocatePlaceholder(
        span.category,
        span.normalizedKey,
        rawFragment,
      );
      buffer.write(placeholder);
      _replacementCounts[span.category] =
          (_replacementCounts[span.category] ?? 0) + 1;
      cursor = span.end;
    }
    if (cursor < text.length) {
      buffer.write(text.substring(cursor));
    }
    return buffer.toString();
  }

  String _allocatePlaceholder(
    RedactionCategory category,
    String normalizedKey,
    String originalSample,
  ) {
    final table = _entityToPlaceholder.putIfAbsent(category, () => {});
    final existing = table[normalizedKey];
    if (existing != null) return existing;

    final nextIdx = (_counters[category] ?? 0) + 1;
    _counters[category] = nextIdx;
    final token = '[${category.placeholderPrefix}$nextIdx]';
    table[normalizedKey] = token;
    final cleanOriginal =
        _preferredOriginals['${category.name}:$normalizedKey'] ??
            originalSample;
    _placeholderToOriginal[token] = cleanOriginal;
    return token;
  }

  static final RegExp _placeholderTokenRegex = RegExp(
    r'\[(姓名|编号|证件号|电话|邮箱|银行卡|地址|机构|敏感词)\s*(\d+)\]',
  );

  /// Restores placeholders (e.g. `[姓名1]`, `[编号1]`) in [text] back to their
  /// original values captured during this session. Also tolerates an optional
  /// space before the index (e.g. `[姓名 1]`).
  String restoreText(String text) {
    if (_placeholderToOriginal.isEmpty || text.isEmpty || !text.contains('[')) {
      return text;
    }
    return text.replaceAllMapped(_placeholderTokenRegex, (m) {
      final canonical = '[${m.group(1)}${m.group(2)}]';
      return _placeholderToOriginal[canonical] ?? m.group(0)!;
    });
  }

  /// Restores placeholders across all values of a structured field map.
  Map<String, String> restoreMap(Map<String, String> values) {
    if (_placeholderToOriginal.isEmpty || values.isEmpty) return values;
    return {
      for (final e in values.entries) e.key: restoreText(e.value),
    };
  }
}

/// Domain-agnostic 4-layer privacy redactor combining:
/// 1. Known entities & user custom terms (with OCR whitespace tolerance)
/// 2. Checksum-verified structured PII patterns (ID card, phone, email, bank card)
/// 3. Key-value form anchor extraction (for OCR tables/forms)
/// 4. On-device INT8 BERT-NER (`PER`/`LOC`/`ORG`) + benign-term guard + cross-reference propagation
class PrivacyRedactor {
  PrivacyRedactor._();

  // ---- Structured PII patterns ----

  /// 18-digit Mainland China ID card (validated with ISO 7064 Mod 11-2 checksum).
  static final RegExp _idCard18Regex = RegExp(
    r'(?<![0-9A-Za-z])([1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx])(?![0-9A-Za-z])',
  );

  /// 15-digit legacy Mainland China ID card (only matched when preceded by ID label).
  static final RegExp _idCard15AnchoredRegex = RegExp(
    r'(?:身份证号?|证件号?|ID)[：:][ \t\u3000]*([1-9]\d{5}\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3})(?!\d)',
    caseSensitive: false,
  );

  /// Mainland China mobile numbers (allowing optional spaces or hyphens in OCR).
  static final RegExp _mobileRegex = RegExp(
    r'(?<!\d)(1[3-9]\d[\s-]?\d{4}[\s-]?\d{4})(?!\d)',
  );

  /// Mainland China landline numbers (area code + 7-8 digits).
  static final RegExp _landlineRegex = RegExp(
    r'(?<!\d)(0\d{2,3}-\d{7,8})(?!\d)',
  );

  /// Standard email addresses.
  static final RegExp _emailRegex = RegExp(
    r'(?<![A-Za-z0-9._%+-])([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})(?![A-Za-z0-9._%+-])',
  );

  /// Bank card numbers (16-19 digits, verified with Luhn checksum).
  static final RegExp _bankCardRegex = RegExp(
    r'(?<!\d)([3456]\d{3}(?:[\s-]?\d{4}){2}[\s-]?\d{4,7})(?!\d)',
  );

  // ---- Form Key-Value Anchor patterns (OCR reports, forms, contracts) ----

  static final RegExp _nameAnchorRegex = RegExp(
    r'(?:患者姓名|受检者姓名|被保险人|法定代表人|姓[ \t\u3000]*名|受检者|被检人|联系人|紧急联系人|家属|配偶|经办人|申请人|签字人|签字|送检医师|申请医师|报告医师|审核医师|审核者|主治医师|住院医师|检验者|核对者)[：:][ \t\u3000]*([\u4e00-\u9fa5·]{2,4}|[\u4e00-\u9fa5][ \u3000][\u4e00-\u9fa5](?![\u4e00-\u9fa5])(?:[ \u3000][\u4e00-\u9fa5](?![\u4e00-\u9fa5]))?)',
  );

  /// Explicit role prefixes that frequently precede a name directly without a
  /// colon in notes/forms (e.g. "联系人李四", "经办人陈婷").
  static final RegExp _rolePrefixNameRegex = RegExp(
    r'(?:紧急联系人|联系人|法定代表人|经办人|申请医师|送检医师|报告医师|审核医师|审核者|主治医师|住院医师)[ \t\u3000]*([\u4e00-\u9fa5·]{2,3})',
  );

  static final RegExp _recordIdAnchorRegex = RegExp(
    r'(?:住院号|门诊号|病案号|体检号|登记号|条码号|样本号|标本号|医保卡?号|社保卡?号|就诊卡号|工号|合同编号|保单号|案号)[：:][ \t\u3000]*([A-Za-z0-9][A-Za-z0-9\-_]{3,23})',
  );

  static final RegExp _addressAnchorRegex = RegExp(
    r'(?:家庭住址|现住址|户籍地址|户口地址|居住地址|联系地址|通讯地址|收件地址|住址)[：:][ \t\u3000]*([^\n\r，,；;。]{4,48})',
  );

  static final RegExp _orgAnchorRegex = RegExp(
    r'(?:工作单位|单位名称|所在单位|甲方|乙方)[：:][ \t\u3000]*([\u4e00-\u9fa5A-Za-z0-9（）()]{3,36})',
  );

  // ---- Stopwords & Benign-Term Guards ----

  /// Non-name tokens that may follow a form anchor when OCR misaligns columns.
  static const Set<String> _formStopwords = {
    '无',
    '不详',
    '未知',
    '暂无',
    '未填',
    '未见',
    '正常',
    '阳性',
    '阴性',
    '性别',
    '年龄',
    '科室',
    '床号',
    '日期',
    '时间',
    '住院',
    '门诊',
    '男',
    '女',
    '汉族',
    '已婚',
    '未婚',
    '离异',
    '丧偶',
    '本人',
    '患者',
    '家属',
    '配偶',
    '父亲',
    '母亲',
    '儿子',
    '女儿',
    '医生',
    '医师',
    '护士',
    '主任',
    '教授',
    '电话',
    '手机',
    '地址',
    '住址',
    '编号',
    '备注',
  };

  /// If a NER-predicted `PER` span is immediately followed by any of these
  /// medical/scientific/technical suffixes, it is an eponymous term (e.g.
  /// 霍奇金淋巴瘤, 克罗恩病, 林格氏液, 巴宾斯基征, 布洛芬缓释) rather than a person.
  static const List<String> _eponymSuffixes = [
    '综合征',
    '综合症',
    '淋巴瘤',
    '注射液',
    '滴眼液',
    '肠溶片',
    '缓释片',
    '缓释胶囊',
    '缓释',
    '胶囊',
    '颗粒',
    '软膏',
    '凝胶',
    '喷雾',
    '混悬液',
    '氏液',
    '氏征',
    '氏病',
    '氏菌',
    '氏',
    '病',
    '征',
    '症',
    '瘤',
    '炎',
    '菌',
    '病毒',
    '素',
    '酸',
    '液',
    '片',
    '丸',
    '散',
    '膏',
    '栓',
    '胺',
    '醇',
    '酚',
    '苷',
    '肽',
    '酶',
    '蛋白',
    '细胞',
    '受体',
    '基因',
    '神经',
    '动脉',
    '静脉',
    '韧带',
    '小体',
    '反射',
    '试验',
    '实验',
    '评分',
    '分级',
    '分型',
    '手术',
    '术',
    '疗法',
    '定律',
    '公式',
    '指数',
    '系数',
  ];

  /// Built-in domain term whitelist preventing general Chinese NER models from
  /// misclassifying common transliterated terminology or proper-noun compounds
  /// as personal names.
  static const Set<String> _builtinDomainWhitelist = {
    '杜冷丁',
    '布洛芬',
    '阿司匹林',
    '吗啡',
    '哌替啶',
    '华法林',
    '利多卡因',
    '多巴胺',
    '奥美拉唑',
    '兰索拉唑',
    '泮托拉唑',
    '二甲双胍',
    '阿托品',
    '呋塞米',
    '氨氯地平',
    '硝苯地平',
    '辛伐他汀',
    '阿托伐他汀',
    '瑞舒伐他汀',
    '阿莫西林',
    '美托洛尔',
    '比索洛尔',
    '地塞米松',
    '泼尼松',
    '氯吡格雷',
    '替格瑞洛',
    '莫西沙星',
    '左氧氟沙星',
    '环丙沙星',
    '阿奇霉素',
    '罗红霉素',
    '庆大霉素',
    '万古霉素',
    '美罗培南',
    '头孢曲松',
    '头孢呋辛',
    '头孢克肟',
    '头孢他啶',
    '头孢哌酮',
    '厄贝沙坦',
    '缬沙坦',
    '氯沙坦',
    '卡托普利',
    '依那普利',
    '西地那非',
    '地高辛',
    '胺碘酮',
    '普罗帕酮',
    '苯妥英钠',
    '卡马西平',
    '丙戊酸钠',
    '艾司唑仑',
    '地西泮',
    '咪达唑仑',
    '舒芬太尼',
    '芬太尼',
    '丙泊酚',
    '霍奇金',
    '克罗恩',
    '林格',
    '巴宾斯基',
    '帕金森',
    '阿尔茨海默',
    '格林巴利',
    '梅尼埃',
    '库欣',
    '马方',
    '贝赫切特',
    '莫菲',
    '法洛',
    '雷诺',
    '白塞',
    '川崎',
    '吉兰巴雷',
    '亨廷顿',
    '查体',
    '患者',
    '病人',
    '主诉',
    '现病史',
    '既往史',
    '张力',
    '白细胞',
    '红细胞',
    '血小板',
  };

  /// Generic location words that are non-identifying and should not be masked.
  static const Set<String> _benignLocationWhitelist = {
    '中国',
    '国内',
    '国外',
    '本地',
    '当地',
    '外地',
    '院内',
    '院外',
    '外院',
    '本院',
    '我院',
    '家中',
    '家里',
    '病房',
    '门诊',
    '急诊',
    '社区',
    '市区',
    '郊区',
    '农村',
    '城市',
  };

  /// Generic department/division names preserved even in strict mode.
  static final RegExp _genericDepartmentRegex = RegExp(
    r'^(?:大|普通|普|心|呼吸|消化|神经|内分泌|肾|血液|风湿免疫|肿瘤|感染|急诊|重症|儿|妇|产|妇产|骨|泌尿|胸|肝胆|胃肠|甲乳|血管|烧伤|整形|眼|耳鼻咽喉|口腔|皮肤|精神|心理|康复|中医|麻醉|影像|放射|超声|检验|病理|药剂|营养|全科|老年|特需|介入|ICU|CCU|NICU|PICU|EICU)?(?:内|外|妇|产|儿|五官|急诊|重症|医学|手术|临床|门诊|住院)?(?:科|室|病区|中心|门诊)$',
    caseSensitive: false,
  );

  /// Prepares a deterministic [PrivacyRedactionSession] across all texts of an
  /// outbound request/plan.
  static Future<PrivacyRedactionSession> prepareSession({
    required PrivacyRedactionConfig config,
    Iterable<String> knownNames = const [],
    Iterable<String> knownIds = const [],
    Iterable<String> corpusTexts = const [],
    PrivacyNerEngine? nerEngine,
  }) async {
    if (!config.isEnabled) {
      return PrivacyRedactionSession.passthrough();
    }

    final knownEntities =
        <({String raw, String norm, RedactionCategory category})>[];
    final seenEntityKeys = <String>{};
    final whitelistNorms = {
      for (final w in config.whitelistTerms)
        if (_normalizeKey(w).isNotEmpty) _normalizeKey(w),
    };

    void addEntity(String raw, RedactionCategory category) {
      final trimmed = raw.trim();
      final norm = _normalizeKey(trimmed);
      if (norm.length < 2) return;
      if (whitelistNorms.contains(norm)) return;
      if (category == RedactionCategory.name && _formStopwords.contains(norm)) {
        return;
      }
      final dedupeKey = '${category.name}:$norm';
      if (seenEntityKeys.add(dedupeKey)) {
        knownEntities.add((raw: trimmed, norm: norm, category: category));
      }
    }

    // 1. Seed known subject names, IDs, and user custom terms.
    for (final name in knownNames) {
      addEntity(name, RedactionCategory.name);
    }
    for (final id in knownIds) {
      if (_normalizeKey(id).length >= 3) {
        addEntity(id, RedactionCategory.recordId);
      }
    }
    for (final term in config.customTerms) {
      addEntity(term, RedactionCategory.custom);
    }

    // Deduplicate non-empty corpus texts to avoid redundant NER runs.
    final uniqueTexts = <String>{
      for (final t in corpusTexts)
        if (t.trim().isNotEmpty) t,
    };

    // 2. Harvest names from key-value form anchors for cross-reference propagation.
    for (final text in uniqueTexts) {
      for (final regex in [_nameAnchorRegex, _rolePrefixNameRegex]) {
        for (final m in regex.allMatches(text)) {
          final rawName = m.group(1)?.trim() ?? '';
          if (_isPlausiblePersonName(
            rawName,
            text,
            m.end,
            preserveDomainTerms: config.preserveDomainTerms,
          )) {
            addEntity(rawName, RedactionCategory.name);
          }
        }
      }
    }

    // 3. Run on-device NER across unique corpus texts (if enabled & available).
    final nerSpansByText = <String, List<NerSpan>>{};
    var usedLocalNer = false;

    if (config.useLocalNer && nerEngine != null && uniqueTexts.isNotEmpty) {
      for (final text in uniqueTexts) {
        final spans = await nerEngine.predict(text);
        if (spans.isNotEmpty) {
          usedLocalNer = true;
          nerSpansByText[text] = spans;
          // Propagate confirmed NER person names globally across the session.
          for (final span in spans) {
            if (span.type == 'PER' &&
                span.score >= 0.75 &&
                _isPlausiblePersonName(
                  span.text,
                  text,
                  span.end,
                  preserveDomainTerms: config.preserveDomainTerms,
                )) {
              addEntity(span.text, RedactionCategory.name);
            }
          }
        }
      }
      if (!usedLocalNer) {
        final status = await nerEngine.getStatus();
        usedLocalNer = status.isReady;
      }
    }

    // Sort longest first so "张伟明" matches before "张伟".
    knownEntities.sort((a, b) => b.norm.length.compareTo(a.norm.length));

    return PrivacyRedactionSession._(
      knownEntities,
      nerSpansByText,
      config: config,
      usedLocalNer: usedLocalNer,
    );
  }

  /// Synchronous fallback session using layers 1-3 (known entities, checksum
  /// structured regexes, and form anchors) without invoking async ONNX NER.
  /// Used only by synchronous callers that did not pre-warm via [prepareSession].
  static PrivacyRedactionSession prepareSyncRulesOnly({
    required PrivacyRedactionConfig config,
    Iterable<String> knownNames = const [],
    Iterable<String> knownIds = const [],
    Iterable<String> corpusTexts = const [],
  }) {
    if (!config.isEnabled) {
      return PrivacyRedactionSession.passthrough();
    }

    final knownEntities =
        <({String raw, String norm, RedactionCategory category})>[];
    final seenEntityKeys = <String>{};
    final whitelistNorms = {
      for (final w in config.whitelistTerms)
        if (_normalizeKey(w).isNotEmpty) _normalizeKey(w),
    };

    void addEntity(String raw, RedactionCategory category) {
      final trimmed = raw.trim();
      final norm = _normalizeKey(trimmed);
      if (norm.length < 2) return;
      if (whitelistNorms.contains(norm)) return;
      if (category == RedactionCategory.name && _formStopwords.contains(norm)) {
        return;
      }
      final dedupeKey = '${category.name}:$norm';
      if (seenEntityKeys.add(dedupeKey)) {
        knownEntities.add((raw: trimmed, norm: norm, category: category));
      }
    }

    for (final name in knownNames) {
      addEntity(name, RedactionCategory.name);
    }
    for (final id in knownIds) {
      if (_normalizeKey(id).length >= 3) {
        addEntity(id, RedactionCategory.recordId);
      }
    }
    for (final term in config.customTerms) {
      addEntity(term, RedactionCategory.custom);
    }

    for (final text in corpusTexts) {
      if (text.trim().isEmpty) continue;
      for (final regex in [_nameAnchorRegex, _rolePrefixNameRegex]) {
        for (final m in regex.allMatches(text)) {
          final rawName = m.group(1)?.trim() ?? '';
          if (_isPlausiblePersonName(
            rawName,
            text,
            m.end,
            preserveDomainTerms: config.preserveDomainTerms,
          )) {
            addEntity(rawName, RedactionCategory.name);
          }
        }
      }
    }

    knownEntities.sort((a, b) => b.norm.length.compareTo(a.norm.length));

    return PrivacyRedactionSession._(
      knownEntities,
      const {},
      config: config,
      usedLocalNer: false,
    );
  }

  /// Convenience helper for single-text redaction (e.g. template extraction or
  /// settings live test box).
  static Future<PrivacyRedactionTestResult> redactSingleText({
    required String text,
    required PrivacyRedactionConfig config,
    Iterable<String> knownNames = const [],
    Iterable<String> knownIds = const [],
    PrivacyNerEngine? nerEngine,
  }) async {
    final sw = Stopwatch()..start();
    final session = await prepareSession(
      config: config,
      knownNames: knownNames,
      knownIds: knownIds,
      corpusTexts: [text],
      nerEngine: nerEngine,
    );
    final redacted = session.redact(text);
    final restored =
        config.restoreOutput ? session.restoreText(redacted) : redacted;
    sw.stop();
    return PrivacyRedactionTestResult(
      redactedText: redacted,
      restoredText: restored,
      stats: session.stats(elapsedMs: sw.elapsedMilliseconds),
      placeholderToOriginal: session.placeholderToOriginal,
    );
  }

  static List<(int, int)> _collectWhitelistRanges(
    String text,
    List<String> whitelistTerms,
  ) {
    if (whitelistTerms.isEmpty) return const [];
    final ranges = <(int, int)>[];
    for (final raw in whitelistTerms) {
      final term = raw.trim();
      if (term.isEmpty) continue;
      final pattern = _buildWhitespaceTolerantPattern(term);
      for (final m in pattern.allMatches(text)) {
        if (m.end > m.start) {
          ranges.add((m.start, m.end));
        }
      }
    }
    return ranges;
  }

  // ---- Internal matchers & validators ----

  static void _collectStructuredMatches(String text, List<_SpanMatch> out) {
    // 18-digit ID card (strict ISO 7064 checksum)
    for (final m in _idCard18Regex.allMatches(text)) {
      final candidate = m.group(1)!;
      if (isValidChineseId18(candidate)) {
        out.add(_SpanMatch(
          start: m.start,
          end: m.end,
          category: RedactionCategory.idCard,
          normalizedKey: candidate.toUpperCase(),
          priority: 95,
        ));
      }
    }

    // 15-digit legacy ID card (anchored)
    for (final m in _idCard15AnchoredRegex.allMatches(text)) {
      final val = m.group(1);
      if (val == null) continue;
      final valStart = text.indexOf(val, m.start);
      if (valStart >= 0) {
        out.add(_SpanMatch(
          start: valStart,
          end: valStart + val.length,
          category: RedactionCategory.idCard,
          normalizedKey: val,
          priority: 95,
        ));
      }
    }

    // Email
    for (final m in _emailRegex.allMatches(text)) {
      final val = m.group(1)!;
      out.add(_SpanMatch(
        start: m.start,
        end: m.end,
        category: RedactionCategory.email,
        normalizedKey: val.toLowerCase(),
        priority: 92,
      ));
    }

    // Mobile phone
    for (final m in _mobileRegex.allMatches(text)) {
      final val = m.group(1)!;
      final digits = val.replaceAll(RegExp(r'[\s-]'), '');
      if (digits.length == 11) {
        out.add(_SpanMatch(
          start: m.start,
          end: m.end,
          category: RedactionCategory.phone,
          normalizedKey: digits,
          priority: 90,
        ));
      }
    }

    // Landline phone
    for (final m in _landlineRegex.allMatches(text)) {
      final val = m.group(1)!;
      out.add(_SpanMatch(
        start: m.start,
        end: m.end,
        category: RedactionCategory.phone,
        normalizedKey: val,
        priority: 88,
      ));
    }

    // Bank card (Luhn verified)
    for (final m in _bankCardRegex.allMatches(text)) {
      final val = m.group(1)!;
      final digits = val.replaceAll(RegExp(r'[\s-]'), '');
      if (digits.length >= 16 && digits.length <= 19 && isValidLuhn(digits)) {
        out.add(_SpanMatch(
          start: m.start,
          end: m.end,
          category: RedactionCategory.bankCard,
          normalizedKey: digits,
          priority: 85,
        ));
      }
    }
  }

  static void _collectFormAnchorMatches(
    String text,
    List<_SpanMatch> out, {
    required bool preserveDomainTerms,
  }) {
    // Record / Case / Hospital / Policy IDs
    for (final m in _recordIdAnchorRegex.allMatches(text)) {
      final val = m.group(1);
      if (val == null || val.length < 4) continue;
      final valStart = text.indexOf(val, m.start);
      if (valStart >= 0) {
        out.add(_SpanMatch(
          start: valStart,
          end: valStart + val.length,
          category: RedactionCategory.recordId,
          normalizedKey: val.toUpperCase(),
          priority: 82,
        ));
      }
    }

    // Anchored addresses
    for (final m in _addressAnchorRegex.allMatches(text)) {
      final val = m.group(1)?.trim();
      if (val == null || val.length < 4) continue;
      if (_formStopwords.contains(val)) continue;
      final valStart = text.indexOf(val, m.start);
      if (valStart >= 0) {
        out.add(_SpanMatch(
          start: valStart,
          end: valStart + val.length,
          category: RedactionCategory.address,
          normalizedKey: _normalizeKey(val),
          priority: 80,
        ));
      }
    }

    // Anchored orgs (company / employer)
    for (final m in _orgAnchorRegex.allMatches(text)) {
      final val = m.group(1)?.trim();
      if (val == null || val.length < 3) continue;
      if (_formStopwords.contains(val) ||
          (preserveDomainTerms && _genericDepartmentRegex.hasMatch(val))) {
        continue;
      }
      final valStart = text.indexOf(val, m.start);
      if (valStart >= 0) {
        out.add(_SpanMatch(
          start: valStart,
          end: valStart + val.length,
          category: RedactionCategory.org,
          normalizedKey: _normalizeKey(val),
          priority: 78,
        ));
      }
    }
  }

  static void _collectNerMatches({
    required String text,
    required List<NerSpan> spans,
    required PrivacyRedactionLevel level,
    required bool preserveDomainTerms,
    required List<_SpanMatch> matches,
  }) {
    // 1. Merge adjacent LOC spans (e.g. "上海市" + "徐汇区" + "漕溪北路88号302室")
    final locSpans = spans
        .where((s) => s.type == 'LOC' && s.score >= 0.78 && s.text.trim().length >= 2)
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));

    final mergedLocs = <({int start, int end, double score})>[];
    for (final loc in locSpans) {
      if (mergedLocs.isEmpty) {
        mergedLocs.add((start: loc.start, end: loc.end, score: loc.score));
      } else {
        final prev = mergedLocs.last;
        final gap = text.substring(prev.end, loc.start);
        if (loc.start <= prev.end + 2 && gap.trim().isEmpty) {
          mergedLocs[mergedLocs.length - 1] = (
            start: prev.start,
            end: loc.end > prev.end ? loc.end : prev.end,
            score: (prev.score + loc.score) / 2,
          );
        } else {
          mergedLocs.add((start: loc.start, end: loc.end, score: loc.score));
        }
      }
    }

    for (final loc in mergedLocs) {
      final raw = text.substring(loc.start, loc.end).trim();
      final norm = _normalizeKey(raw);
      if (norm.length < 2 || _benignLocationWhitelist.contains(norm)) continue;

      final isDetailedAddress = norm.length >= 5 ||
          RegExp(r'[路街巷弄号室楼栋单元村镇区县省市]').hasMatch(raw) &&
              norm.length >= 4;

      if (level == PrivacyRedactionLevel.strict || isDetailedAddress) {
        matches.add(_SpanMatch(
          start: loc.start,
          end: loc.end,
          category: RedactionCategory.address,
          normalizedKey: norm,
          priority: 70,
        ));
      }
    }

    // 2. ORG spans in strict mode only (preserving clinical department names if enabled).
    if (level == PrivacyRedactionLevel.strict) {
      for (final s in spans) {
        if (s.type != 'ORG' || s.score < 0.80) continue;
        final raw = s.text.trim();
        if (raw.length < 3) continue;
        if (preserveDomainTerms && _genericDepartmentRegex.hasMatch(raw)) {
          continue;
        }

        // If span combines institution + generic department suffix,
        // mask only the institution portion and preserve the department context.
        var targetEnd = s.end;
        if (preserveDomainTerms) {
          final hospIdx = raw.indexOf('医院');
          if (hospIdx > 0 && hospIdx + 2 < raw.length) {
            final tail = raw.substring(hospIdx + 2);
            if (_genericDepartmentRegex.hasMatch(tail)) {
              targetEnd = s.start + hospIdx + 2;
            }
          }
        }
        final finalText = text.substring(s.start, targetEnd).trim();
        if (finalText.length < 3) continue;

        matches.add(_SpanMatch(
          start: s.start,
          end: targetEnd,
          category: RedactionCategory.org,
          normalizedKey: _normalizeKey(finalText),
          priority: 65,
        ));
      }
    }
  }

  static bool _isPlausiblePersonName(
    String rawSpan,
    String fullText,
    int spanEnd, {
    required bool preserveDomainTerms,
  }) {
    final trimmed = rawSpan.trim();
    final norm = _normalizeKey(trimmed);

    // Chinese / mixed names in PII are typically 2..6 characters.
    if (norm.length < 2 || norm.length > 6) return false;

    // Must not contain digits or line breaks.
    if (RegExp(r'[\d\r\n]').hasMatch(trimmed)) return false;

    // Must be primarily CJK characters (optionally with middle dot '·' or OCR space).
    if (!RegExp(r'^[\u4e00-\u9fa5·\s\u3000]+$').hasMatch(trimmed)) return false;

    // Reject form stopwords always; reject built-in domain terms when guard enabled.
    if (_formStopwords.contains(norm)) return false;
    if (preserveDomainTerms && _builtinDomainWhitelist.contains(norm)) {
      return false;
    }

    // Reject if immediately followed by a technical/scientific eponym suffix.
    if (preserveDomainTerms && spanEnd < fullText.length) {
      final tail = fullText.substring(
        spanEnd,
        (spanEnd + 6).clamp(0, fullText.length),
      );
      for (final suffix in _eponymSuffixes) {
        if (tail.startsWith(suffix)) return false;
      }
    }

    // Reject spans prefixed with common record-structuring phrases.
    if (preserveDomainTerms &&
        (norm.startsWith('查体') ||
            norm.startsWith('患者') ||
            norm.startsWith('否认') ||
            norm.startsWith('排除'))) {
      return false;
    }

    return true;
  }

  static String _normalizeKey(String input) =>
      input.replaceAll(RegExp(r'[\s\u3000]+'), '').trim();

  /// Builds a regex for [raw] that tolerates OCR-inserted spaces between
  /// adjacent Chinese characters (e.g. "李雷" matches both "李雷" and "李 雷").
  static RegExp _buildWhitespaceTolerantPattern(String raw) {
    final compact = _normalizeKey(raw);
    final isPureCjk = RegExp(r'^[\u4e00-\u9fa5·]+$').hasMatch(compact);
    if (isPureCjk && compact.length >= 2 && compact.length <= 6) {
      final parts = compact.split('').map(RegExp.escape).join(r'[\s\u3000]*');
      return RegExp(parts);
    }
    return RegExp(RegExp.escape(raw.trim()));
  }

  static bool _hasAlphaNumBoundary(String text, int start, int end) {
    bool isAsciiAlphaNum(int cu) =>
        (cu >= 48 && cu <= 57) ||
        (cu >= 65 && cu <= 90) ||
        (cu >= 97 && cu <= 122);
    if (start > 0 && isAsciiAlphaNum(text.codeUnitAt(start - 1))) return false;
    if (end < text.length && isAsciiAlphaNum(text.codeUnitAt(end))) {
      return false;
    }
    return true;
  }

  /// Validates an 18-digit Mainland China Resident ID number using ISO 7064
  /// Mod 11-2 checksum weights, preventing false positives on random 18-digit codes.
  static bool isValidChineseId18(String id) {
    if (id.length != 18) return false;
    const weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2];
    const checkChars = ['1', '0', 'X', '9', '8', '7', '6', '5', '4', '3', '2'];
    var sum = 0;
    for (var i = 0; i < 17; i++) {
      final digit = id.codeUnitAt(i) - 48;
      if (digit < 0 || digit > 9) return false;
      sum += digit * weights[i];
    }
    final expected = checkChars[sum % 11];
    return id[17].toUpperCase() == expected;
  }

  /// Standard Luhn checksum validation for bank/credit card numbers.
  static bool isValidLuhn(String digits) {
    if (digits.length < 13) return false;
    var sum = 0;
    var alt = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      final d = digits.codeUnitAt(i) - 48;
      if (d < 0 || d > 9) return false;
      var v = d;
      if (alt) {
        v *= 2;
        if (v > 9) v -= 9;
      }
      sum += v;
      alt = !alt;
    }
    return sum % 10 == 0;
  }
}
