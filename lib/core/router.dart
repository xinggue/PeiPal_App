import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../providers/storefront_compliance_provider.dart';

import '../presentation/pages/main/main_navigation_shell.dart';
import '../presentation/pages/patients/patient_list_page.dart';
import '../presentation/pages/patients/patient_form_page.dart';
import '../presentation/pages/patients/patient_records_page.dart';
import '../presentation/pages/tasks/task_center_page.dart';
import '../presentation/pages/chat/chat_page.dart';
import '../presentation/pages/chat/record_review_page.dart';
import '../presentation/pages/templates/docs_hub_page.dart';
import '../presentation/pages/templates/template_list_page.dart';
import '../presentation/pages/templates/template_overview_page.dart';
import '../presentation/pages/templates/template_editor_page.dart';
import '../presentation/pages/templates/content_template_list_page.dart';
import '../presentation/pages/templates/content_template_editor_page.dart';
import '../presentation/pages/templates/typing_presets_page.dart';
import '../presentation/pages/diagnosis/favorite_diagnosis_page.dart';
import '../presentation/pages/diagnosis/diagnosis_search_page.dart';
import '../presentation/pages/settings/settings_page.dart';
import '../presentation/pages/settings/ocr_settings_page.dart';
import '../presentation/pages/settings/document_parser_settings_page.dart';
import '../presentation/pages/settings/asr_settings_page.dart';
import '../presentation/pages/settings/timing_settings_page.dart';
import '../presentation/pages/settings/ble_connect_page.dart';
import '../presentation/pages/settings/qr_settings_page.dart';
import '../presentation/pages/settings/llm_prompt_settings_page.dart';
import '../presentation/pages/settings/ai_providers_hub_page.dart';
import '../presentation/pages/settings/privacy_redaction_settings_page.dart';
import '../presentation/pages/settings/prompt_settings_page.dart';
import '../presentation/pages/settings/extractor_settings_page.dart';
import '../presentation/pages/settings/llm_providers_page.dart';
import '../presentation/pages/settings/backup_center_page.dart';
import '../presentation/pages/settings/session_backup_page.dart';
import '../presentation/pages/hub/template_hub_page.dart';
import '../presentation/pages/settings/char_replacement_settings_page.dart';
import '../presentation/pages/settings/quick_generation_settings_page.dart';
import '../presentation/pages/settings/notification_settings_page.dart';
import '../presentation/pages/settings/session_settings_page.dart';
import '../presentation/pages/settings/humanization_lab_page.dart';
import '../presentation/pages/settings/about_page.dart';
import '../presentation/pages/settings/disclaimer_page.dart';
import '../presentation/pages/settings/api_key_guide_page.dart';
import '../presentation/pages/settings/api_key_guides_page.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>();

final routerProvider = Provider<GoRouter>((ref) {
  final restrictionNotifier = ValueNotifier<bool>(
    ref.read(isChinaAiRestrictedProvider),
  );
  ref.listen<bool>(isChinaAiRestrictedProvider, (_, next) {
    restrictionNotifier.value = next;
  });
  ref.onDispose(restrictionNotifier.dispose);

  const restrictedRoutes = <String>{
    '/settings/llm-providers',
    '/settings/extractor',
    '/settings/api-key-guides',
    '/settings/deepseek-key-guide',
    '/settings/zhipu-key-guide',
  };

  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/patients',
    refreshListenable: restrictionNotifier,
    redirect: (context, state) {
      if (restrictionNotifier.value &&
          restrictedRoutes.contains(state.matchedLocation)) {
        return '/settings';
      }
      return null;
    },
    routes: [
      StatefulShellRoute(
        builder: (context, state, navigationShell) => navigationShell,
        navigatorContainerBuilder: (context, navigationShell, children) {
          return MainNavigationShell(
            navigationShell: navigationShell,
            children: children,
          );
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/patients',
                name: 'patients',
                builder: (context, state) => const PatientListPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            preload: true,
            routes: [
              GoRoute(
                path: '/ble',
                name: 'ble',
                builder: (context, state) => const BleConnectPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            preload: true,
            routes: [
              GoRoute(
                path: '/workspace',
                name: 'workspace',
                builder: (context, state) => const DocsHubPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            preload: true,
            routes: [
              GoRoute(
                path: '/settings',
                name: 'settings',
                builder: (context, state) => const SettingsPage(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/patients/new',
        name: 'patient_new',
        builder: (context, state) => const PatientFormPage(),
      ),
      GoRoute(
        path: '/patients/:id/edit',
        name: 'patient_edit',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          final autoExtract = state.uri.queryParameters['autoExtract'] == 'true';
          return PatientFormPage(
            patientId: id,
            autoExtractFromSession: autoExtract,
          );
        },
      ),
      GoRoute(
        path: '/patients/:id/chat',
        name: 'chat',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          final highlightId = state.uri.queryParameters['highlightId'];
          return ChatPage(patientId: id, highlightMessageId: highlightId);
        },
      ),
      GoRoute(
        path: '/patients/:id/records',
        name: 'patient_records',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return PatientRecordsPage(patientId: id);
        },
      ),
      GoRoute(
        path: '/patients/:pid/records/:mid/review',
        name: 'record_review',
        builder: (context, state) {
          final pid = state.pathParameters['pid']!;
          final mid = state.pathParameters['mid']!;
          return RecordReviewPage(patientId: pid, messageId: mid);
        },
      ),
      GoRoute(
        path: '/tasks',
        name: 'tasks',
        builder: (context, state) => const TaskCenterPage(),
      ),
      GoRoute(path: '/settings/document-parser', name: 'document_parser',
        builder: (context, state) => const DocumentParserSettingsPage()),
      GoRoute(
        path: '/templates',
        name: 'templates',
        builder: (context, state) => const TemplateListPage(),
      ),
      GoRoute(
        path: '/templates/new',
        name: 'template_new',
        builder: (context, state) => const TemplateEditorPage(),
      ),
      GoRoute(
        path: '/templates/:id/overview',
        name: 'template_overview',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return TemplateOverviewPage(templateId: id);
        },
      ),
      GoRoute(
        path: '/templates/:id/edit',
        name: 'template_edit',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return TemplateEditorPage(templateId: id);
        },
      ),
      GoRoute(
        path: '/content-templates',
        name: 'content_templates',
        builder: (context, state) => const ContentTemplateListPage(),
      ),
      GoRoute(
        path: '/typing-presets',
        name: 'typing_presets',
        builder: (context, state) => const TypingPresetsPage(),
      ),
      GoRoute(
        path: '/templates/:id/content/new',
        name: 'content_template_new',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          final migrateFromId = state.uri.queryParameters['migrateFrom'];
          final fromRecordId = state.uri.queryParameters['fromRecord'];
          return ContentTemplateEditorPage(
            structureTemplateId: id,
            initialMigrateFromId: migrateFromId,
            initialFromRecordMessageId: fromRecordId,
          );
        },
      ),
      GoRoute(
        path: '/templates/:sid/content/:cid/edit',
        name: 'content_template_edit',
        builder: (context, state) {
          final sid = state.pathParameters['sid']!;
          final cid = state.pathParameters['cid']!;
          final feedbackRecordId = state.uri.queryParameters['feedbackRecord'];
          return ContentTemplateEditorPage(
            structureTemplateId: sid,
            contentTemplateId: cid,
            initialFeedbackMessageId: feedbackRecordId,
          );
        },
      ),
      GoRoute(
        path: '/diagnoses',
        name: 'diagnoses',
        builder: (context, state) => const FavoriteDiagnosisPage(),
      ),
      GoRoute(
        path: '/diagnoses/search',
        name: 'diagnosis_search',
        builder: (context, state) => const DiagnosisSearchPage(),
      ),
      GoRoute(
        path: '/settings/timing',
        name: 'timing_settings',
        builder: (context, state) => const TimingSettingsPage(),
      ),
      GoRoute(
        path: '/settings/ble',
        name: 'ble_settings',
        builder: (context, state) => const BleConnectPage(),
      ),
      GoRoute(
        path: '/settings/qr',
        name: 'qr_settings',
        builder: (context, state) => const QrSettingsPage(),
      ),
      GoRoute(
        path: '/settings/ai-providers',
        name: 'ai_providers_hub',
        builder: (context, state) => const AiProvidersHubPage(),
      ),
      GoRoute(
        path: '/settings/llm-providers',
        name: 'llm_providers',
        builder: (context, state) => const LlmProvidersPage(),
      ),
      GoRoute(
        path: '/settings/ocr',
        name: 'ocr_settings',
        builder: (context, state) => const OcrSettingsPage(),
      ),
      GoRoute(
        path: '/settings/asr',
        name: 'asr_settings',
        builder: (context, state) => const AsrSettingsPage(),
      ),
      GoRoute(
        path: '/settings/prompts',
        name: 'prompt_settings',
        builder: (context, state) => const PromptSettingsPage(),
      ),
      GoRoute(
        path: '/settings/privacy-redaction',
        name: 'privacy_redaction_settings',
        builder: (context, state) => const PrivacyRedactionSettingsPage(),
      ),
      GoRoute(
        path: '/settings/llm',
        name: 'llm_settings',
        builder: (context, state) => const LlmPromptSettingsPage(),
      ),
      GoRoute(
        path: '/settings/extractor',
        name: 'extractor_settings',
        builder: (context, state) => const ExtractorSettingsPage(),
      ),
      GoRoute(
        path: '/settings/session-backup',
        name: 'session_backup',
        builder: (context, state) => const SessionBackupPage(),
      ),
      GoRoute(
        path: '/settings/backup',
        name: 'backup_center',
        builder: (context, state) => const BackupCenterPage(),
      ),
      GoRoute(
        path: '/hub',
        name: 'template_hub',
        builder: (context, state) => const TemplateHubPage(),
      ),
      GoRoute(
        path: '/settings/char-replacement',
        name: 'char_replacement_settings',
        builder: (context, state) => const CharReplacementSettingsPage(),
      ),
      GoRoute(
        path: '/settings/quick-generation',
        name: 'quick_generation_settings',
        builder: (context, state) => const QuickGenerationSettingsPage(),
      ),
      GoRoute(
        path: '/settings/notifications',
        name: 'notification_settings',
        builder: (context, state) => const NotificationSettingsPage(),
      ),
      GoRoute(
        path: '/settings/display-notifications',
        name: 'display_notification_settings',
        builder: (context, state) => const NotificationSettingsPage(),
      ),
      GoRoute(
        path: '/settings/session',
        name: 'session_settings',
        builder: (context, state) => const SessionSettingsPage(),
      ),
      GoRoute(
        path: '/settings/humanization-lab',
        name: 'humanization_lab',
        builder: (context, state) => const HumanizationLabPage(),
      ),
      GoRoute(
        path: '/settings/about',
        name: 'about_settings',
        builder: (context, state) => const AboutPage(),
      ),
      GoRoute(
        path: '/settings/disclaimer',
        name: 'disclaimer_settings',
        builder: (context, state) => const DisclaimerPage(),
      ),
      GoRoute(
        path: '/settings/api-key-guides',
        name: 'api_key_guides',
        builder: (context, state) => const ApiKeyGuidesPage(),
      ),
      GoRoute(
        path: '/settings/deepseek-key-guide',
        name: 'deepseek_key_guide',
        builder: (context, state) => const ApiKeyGuidePage(provider: ApiKeyGuideProvider.deepseek),
      ),
      GoRoute(
        path: '/settings/zhipu-key-guide',
        name: 'zhipu_key_guide',
        builder: (context, state) => const ApiKeyGuidePage(provider: ApiKeyGuideProvider.zhipu),
      ),
    ],
  );
});
