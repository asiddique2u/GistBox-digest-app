import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:gistbox_mobile/data/gistbox_api.dart';
import 'package:gistbox_mobile/data/json_digest_history_store.dart';
import 'package:gistbox_mobile/data/news_group_store.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/gistbox_app.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/embedding_model_files.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/data/pdf_digest_reader.dart';
import 'package:gistbox_mobile/rag/page_ocr.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/study/study_api.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_pack_store.dart';
import 'package:gistbox_mobile/sync/drive_api.dart';
import 'package:gistbox_mobile/sync/drive_sync.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  const apiBaseUrl = String.fromEnvironment(
    'GISTBOX_API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000',
  );
  if (kReleaseMode && !apiBaseUrl.startsWith('https://')) {
    throw StateError(
      'Set GISTBOX_API_BASE_URL to the production HTTPS API URL.',
    );
  }

  final client = http.Client();
  final api = GistBoxApi(baseUrl: apiBaseUrl, client: client);
  final chat = GistBoxChatApi(baseUrl: apiBaseUrl, client: client);
  // Scanned pages are read on the phone: English with ML Kit, Urdu and
  // Arabic with Tesseract.
  final extractor = PdfrxTextExtractor(
    ocr: AutoPageOcr(
      latin: MlKitLatinReader(),
      arabicScript: const TesseractArabicScriptReader(),
    ),
  );
  final library = PdfLibraryController(
    store: FilePdfLibraryStore(),
    extractor: extractor,
    modelFiles: EmbeddingModelStore(client: client),
  );
  final newsGroups = NewsGroupsController(
    store: JsonNewsGroupStore(),
    digestRepository: api,
  );
  final study = StudyController(
    store: FileStudyPackStore(),
    library: library,
    api: GistBoxStudyApi(baseUrl: apiBaseUrl, client: client),
    downloader: HttpPdfDownloader(
      client: client,
      temporaryDirectory: getTemporaryDirectory,
    ),
    chat: chat,
  );
  // The web OAuth client ID; without it the app has no Drive sync.
  const googleClientId = String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');
  runApp(
    GistBoxApp(
      digestRepository: api,
      historyStore: JsonDigestHistoryStore(),
      newsGroups: newsGroups,
      pdfLibrary: library,
      chatRepository: chat,
      study: study,
      pdfReader: PdfDigestReader(extractor: extractor),
      sync: DriveSync(
        auth: GoogleDriveAuth(serverClientId: googleClientId),
        client: client,
        library: library,
        study: study,
        news: newsGroups,
      ),
    ),
  );
}
