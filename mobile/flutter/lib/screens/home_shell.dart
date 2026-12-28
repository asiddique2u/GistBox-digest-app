import 'dart:async';

import 'package:gistbox_mobile/data/gistbox_api.dart';
import 'package:gistbox_mobile/data/json_digest_history_store.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/screens/digest_home_screen.dart';
import 'package:gistbox_mobile/screens/news_groups_screen.dart';
import 'package:gistbox_mobile/screens/pdf_library_screen.dart';
import 'package:gistbox_mobile/screens/study/study_packs_screen.dart';
import 'package:gistbox_mobile/sync/drive_sync.dart';
import 'package:gistbox_mobile/data/pdf_digest_reader.dart';
import 'package:gistbox_mobile/widgets/sync_button.dart';
import 'package:material_ui/material_ui.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.digestRepository,
    required this.historyStore,
    required this.newsGroups,
    required this.pdfLibrary,
    required this.chatRepository,
    required this.study,
    this.sync,
    this.pdfReader,
  });

  final DigestRepository digestRepository;
  final DigestHistoryStore historyStore;
  final NewsGroupsController newsGroups;
  final PdfLibraryController pdfLibrary;
  final ChatRepository chatRepository;
  final StudyController study;
  final DriveSync? sync;
  final PdfDigestReader? pdfReader;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    unawaited(widget.newsGroups.load());
    unawaited(widget.pdfLibrary.load());
    unawaited(widget.study.load());
    final sync = widget.sync;
    if (sync != null) {
      unawaited(sync.start());
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: IndexedStack(
      index: _selectedIndex,
      children: [
        DigestHomeScreen(
          digestRepository: widget.digestRepository,
          historyStore: widget.historyStore,
          syncAction: widget.sync == null
              ? null
              : SyncButton(sync: widget.sync!),
          pdfReader: widget.pdfReader,
        ),
        NewsGroupsScreen(controller: widget.newsGroups),
        StudyPacksScreen(
          study: widget.study,
          chatRepository: widget.chatRepository,
        ),
        PdfLibraryScreen(
          library: widget.pdfLibrary,
          chatRepository: widget.chatRepository,
          study: widget.study,
        ),
      ],
    ),
    bottomNavigationBar: NavigationBar(
      backgroundColor: Colors.white,
      selectedIndex: _selectedIndex,
      onDestinationSelected: (index) {
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() => _selectedIndex = index);
      },
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.auto_awesome_outlined),
          label: 'Create',
        ),
        NavigationDestination(
          icon: Icon(Icons.newspaper_outlined),
          label: 'News',
        ),
        NavigationDestination(
          icon: Icon(Icons.school_outlined),
          label: 'Study',
        ),
        NavigationDestination(
          icon: Icon(Icons.question_answer_outlined),
          label: 'Ask',
        ),
      ],
    ),
  );
}
