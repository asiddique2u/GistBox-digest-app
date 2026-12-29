import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/screens/pdf_chat_screen.dart';
import 'package:gistbox_mobile/screens/study/study_pack_screen.dart';
import 'package:gistbox_mobile/screens/study/study_packs_screen.dart';
import 'package:gistbox_mobile/study/pdf_picking.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/widgets/time_ago.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

class PdfLibraryScreen extends StatelessWidget {
  const PdfLibraryScreen({
    super.key,
    required this.library,
    required this.chatRepository,
    this.study,
    this.pickFiles = pickPdfs,
  });

  final PdfLibraryController library;
  final ChatRepository chatRepository;

  /// Gives each PDF a contents list with lessons and quizzes, when set.
  final StudyController? study;
  final PdfPicker pickFiles;

  Future<void> _openContents(
    BuildContext context,
    StudyController study,
    LibraryDocument document,
  ) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var packId = study.packForDocument(document.id)?.id;
    if (packId == null) {
      // Bookmarks make this instant; an AI contents list takes a few
      // seconds, so the student sees what is happening.
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => PopScope(
            canPop: false,
            child: ListenableBuilder(
              listenable: study,
              builder: (_, _) => AlertDialog(
                content: Row(
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(width: 20),
                    Expanded(
                      child: Text(study.buildStep ?? 'Reading the contents'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      try {
        packId = await study.studyDocument(document.id);
      } on StudyException catch (error) {
        messenger.showSnackBar(SnackBar(content: Text(error.message)));
      } finally {
        navigator.pop();
      }
    }
    if (packId == null) {
      return;
    }
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => StudyPackScreen(
          study: study,
          packId: packId!,
          chatRepository: chatRepository,
          pickFiles: pickFiles,
        ),
      ),
    );
  }

  void _openChat(BuildContext context, {String? documentId}) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PdfChatScreen(
            library: library,
            chatRepository: chatRepository,
            documentId: documentId,
            study: study,
          ),
        ),
      );

  Future<void> _addPdf(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    File? temporary;
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      if (picked == null) {
        return;
      }
      if (!picked.name.toLowerCase().endsWith('.pdf')) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Choose a PDF file.')),
        );
        return;
      }
      var path = picked.path;
      if (path == null) {
        // The picker gave no file path, so the PDF is copied to one.
        final directory = await getTemporaryDirectory();
        temporary = File(
          '${directory.path}${Platform.pathSeparator}'
          'picked-${DateTime.now().microsecondsSinceEpoch}.pdf',
        );
        await temporary.writeAsBytes(await picked.readAsBytes(), flush: true);
        path = temporary.path;
      }
      await library.addPdf(path: path, fileName: picked.name);
    } on PdfReadException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } on Exception {
      messenger.showSnackBar(
        const SnackBar(content: Text('The selected PDF could not be opened.')),
      );
    } finally {
      if (temporary != null && await temporary.exists()) {
        await temporary.delete();
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    LibraryDocument document,
  ) async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove this PDF?'),
        content: Text(
          '“${document.title}”, its search index and any contents, lesson '
          'and quiz progress will be removed from this phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (shouldDelete == true) {
      await study?.forgetDocument(document.id);
      await library.delete(document.id);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final documents = library.askDocuments;
      final searchable = documents
          .where((d) => library.indexedChunks(d.id) > 0)
          .length;
      return Scaffold(
        appBar: AppBar(
          title: const Text(
            'Ask your PDFs',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          actions: [
            if (searchable > 1)
              TextButton.icon(
                onPressed: () => _openChat(context),
                icon: const Icon(Icons.forum_outlined),
                label: const Text('Ask all'),
              ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          heroTag: 'add-pdf',
          onPressed: library.adding == null ? () => _addPdf(context) : null,
          icon: const Icon(Icons.add),
          label: const Text('Add PDF'),
        ),
        body: !library.isLoaded
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                children: [
                  if (library.loadError != null)
                    _Notice(
                      icon: Icons.error_outline,
                      text: library.loadError!,
                    ),
                  _ModelCard(library: library),
                  if (library.adding != null)
                    _AddingCard(adding: library.adding!),
                  if (documents.isEmpty && library.adding == null)
                    const _EmptyLibrary(),
                  for (final document in documents)
                    _DocumentTile(
                      library: library,
                      document: document,
                      onOpen: () => _openChat(context, documentId: document.id),
                      onDelete: () => _confirmDelete(context, document),
                      onContents: study == null
                          ? null
                          : () => _openContents(context, study!, document),
                    ),
                ],
              ),
      );
    },
  );
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({required this.library});

  final PdfLibraryController library;

  static String _megabytes(int bytes) => (bytes / 1e6).toStringAsFixed(0);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    switch (library.modelState) {
      case ModelState.ready:
      case ModelState.checking:
        return const SizedBox.shrink();
      case ModelState.downloading:
        final total = library.modelBytes;
        final done = library.downloadedBytes;
        return _Card(
          children: [
            Text(
              'Downloading the search model',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: total == 0 ? null : done / total),
            const SizedBox(height: 6),
            Text(
              '${_megabytes(done)} of ${_megabytes(total)} MB',
              style: theme.textTheme.bodySmall,
            ),
          ],
        );
      case ModelState.missing:
      case ModelState.failed:
        return _Card(
          children: [
            Text('Search model needed', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              'PDFs are searched on this phone, in English, Arabic, Hindi and '
              'many other languages. This needs a one-time '
              '${_megabytes(library.modelBytes)} MB download; Wi-Fi is best.',
              style: theme.textTheme.bodyMedium,
            ),
            if (library.modelError != null) ...[
              const SizedBox(height: 8),
              Text(
                library.modelError!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: library.downloadModel,
                icon: const Icon(Icons.download),
                label: Text(
                  library.modelState == ModelState.failed
                      ? 'Try again'
                      : 'Download',
                ),
              ),
            ),
          ],
        );
    }
  }
}

class _AddingCard extends StatelessWidget {
  const _AddingCard({required this.adding});

  final AddingPdf adding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = adding.totalPages;
    return _Card(
      children: [
        Text('Reading ${adding.fileName}', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: total == 0 ? null : adding.donePages / total,
        ),
        if (total > 0) ...[
          const SizedBox(height: 6),
          Text(
            'Page ${adding.donePages} of $total',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}

class _DocumentTile extends StatelessWidget {
  const _DocumentTile({
    required this.library,
    required this.document,
    required this.onOpen,
    required this.onDelete,
    this.onContents,
  });

  final PdfLibraryController library;
  final LibraryDocument document;
  final VoidCallback onOpen;
  final VoidCallback onDelete;
  final VoidCallback? onContents;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final indexed = library.indexedChunks(document.id);
    final error = library.indexingError(document.id);
    final ready = indexed >= document.chunkCount;
    final pages =
        '${document.pageCount} ${document.pageCount == 1 ? 'page' : 'pages'}';
    final String status;
    if (error != null) {
      status = error;
    } else if (ready) {
      status = '$pages · Added ${timeAgo(document.addedAt)}';
    } else if (library.modelState != ModelState.ready) {
      status = '$pages · Waiting for the search model';
    } else {
      final percent = (indexed * 100 / document.chunkCount).floor();
      final through = library.searchablePages(document.id);
      status = through == null
          ? '$pages · Indexing $percent%'
          : '$pages · Indexing $percent% · pages 1–$through can be asked about';
    }

    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        leading: Icon(
          Icons.picture_as_pdf_outlined,
          color: theme.colorScheme.primary,
        ),
        title: Text(
          document.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Text(
              status,
              style: error == null
                  ? null
                  : TextStyle(color: theme.colorScheme.error),
            ),
            if (!ready &&
                error == null &&
                library.modelState == ModelState.ready) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: indexed / document.chunkCount),
            ],
          ],
        ),
        onTap: error != null
            ? library.retryIndexing
            : indexed > 0
            ? onOpen
            : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onContents != null)
              IconButton(
                tooltip: 'Contents & quiz',
                icon: const Icon(Icons.toc),
                // Topics are found by search, so the PDF must be indexed.
                onPressed: ready && error == null ? onContents : null,
              ),
            IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      child: Column(
        children: [
          Icon(
            Icons.menu_book_outlined,
            size: 48,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 12),
          Text(
            'Ask questions about your PDFs',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            'Add a book, manual or report. GistBox indexes it on this phone, '
            'then answers your questions and shows the pages it used.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    elevation: 0,
    color: Colors.white,
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      children: [
        Icon(icon, color: Theme.of(context).colorScheme.error),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );
}
