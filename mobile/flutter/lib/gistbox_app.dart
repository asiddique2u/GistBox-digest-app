import 'package:material_ui/material_ui.dart';
import 'package:gistbox_mobile/data/gistbox_api.dart';
import 'package:gistbox_mobile/data/json_digest_history_store.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/screens/home_shell.dart';
import 'package:gistbox_mobile/data/pdf_digest_reader.dart';
import 'package:gistbox_mobile/sync/drive_sync.dart';
import 'package:gistbox_mobile/data/served_by.dart';
import 'package:gistbox_mobile/widgets/service_quality_bar.dart';

class GistBoxApp extends StatelessWidget {
  const GistBoxApp({
    super.key,
    required this.digestRepository,
    required this.historyStore,
    required this.newsGroups,
    required this.pdfLibrary,
    required this.chatRepository,
    required this.study,
    this.sync,
    this.pdfReader,
    this.servedBy,
  });

  static final messengerKey = GlobalKey<ScaffoldMessengerState>();

  final DigestRepository digestRepository;
  final DigestHistoryStore historyStore;
  final NewsGroupsController newsGroups;
  final PdfLibraryController pdfLibrary;
  final ChatRepository chatRepository;
  final StudyController study;
  final DriveSync? sync;
  final PdfDigestReader? pdfReader;

  /// Which AI service answered last; the app-wide tracker when null.
  final ServedByTracker? servedBy;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'GistBox',
    scaffoldMessengerKey: messengerKey,
    builder: (context, child) => ServiceQualityFrame(
      tracker: servedBy ?? servedByTracker,
      messengerKey: messengerKey,
      child: child ?? const SizedBox.shrink(),
    ),
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF2E644D),
        surface: const Color(0xFFFFFFFF),
      ),
      scaffoldBackgroundColor: const Color(0xFFF5F6F2),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFFF5F6F2),
        foregroundColor: Color(0xFF1B2C25),
        centerTitle: false,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFE5E9E3)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFE5E9E3)),
        ),
      ),
    ),
    home: HomeShell(
      digestRepository: digestRepository,
      historyStore: historyStore,
      newsGroups: newsGroups,
      pdfLibrary: pdfLibrary,
      chatRepository: chatRepository,
      study: study,
      sync: sync,
      pdfReader: pdfReader,
    ),
  );
}
