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
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:http/http.dart' as http;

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
  runApp(
    GistBoxApp(
      digestRepository: api,
      historyStore: JsonDigestHistoryStore(),
      newsGroups: NewsGroupsController(
        store: JsonNewsGroupStore(),
        digestRepository: api,
      ),
      pdfLibrary: PdfLibraryController(
        store: FilePdfLibraryStore(),
        extractor: const PdfrxTextExtractor(),
        modelFiles: EmbeddingModelStore(client: client),
      ),
      chatRepository: GistBoxChatApi(baseUrl: apiBaseUrl, client: client),
    ),
  );
}
