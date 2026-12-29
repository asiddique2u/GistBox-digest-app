import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens the original of a cited source on top of the current screen: a
/// PDF's page in [SourcePageScreen], or a web page in the browser. Says so
/// when the original isn't on this phone.
Future<void> openSource(
  BuildContext context, {
  required PdfLibraryController library,
  required String documentId,
  required int page,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final document = library.documentById(documentId);
  if (document == null) {
    messenger.showSnackBar(
      const SnackBar(content: Text('This document is no longer in Ask.')),
    );
    return;
  }
  if (document.kind == DocumentKind.web) {
    final url = Uri.tryParse(document.sourceUrl ?? '');
    final opened =
        url != null &&
        await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!opened) {
      messenger.showSnackBar(
        const SnackBar(content: Text('This web page could not be opened.')),
      );
    }
    return;
  }
  final path = await library.originalPath(documentId);
  if (path == null) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'The original PDF isn’t saved on this phone. PDFs added before '
          'this update kept only their text: add it again to see its pages.',
        ),
        duration: Duration(seconds: 6),
      ),
    );
    return;
  }
  await navigator.push(
    MaterialPageRoute<void>(
      builder: (_) =>
          SourcePageScreen(title: document.title, path: path, page: page),
    ),
  );
}

/// One PDF, opened at a cited page; the reader can scroll to others.
class SourcePageScreen extends StatefulWidget {
  const SourcePageScreen({
    super.key,
    required this.title,
    required this.path,
    required this.page,
  });

  final String title;
  final String path;
  final int page;

  @override
  State<SourcePageScreen> createState() => _SourcePageScreenState();
}

class _SourcePageScreenState extends State<SourcePageScreen> {
  final _controller = PdfViewerController();
  late int _page = widget.page;
  int? _pageCount;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(
            _pageCount == null ? 'Page $_page' : 'Page $_page of $_pageCount',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        if (_page != widget.page)
          TextButton(
            onPressed: () => _controller.goToPage(pageNumber: widget.page),
            child: Text('Back to p. ${widget.page}'),
          ),
      ],
    ),
    body: PdfViewer.file(
      widget.path,
      controller: _controller,
      initialPageNumber: widget.page,
      params: PdfViewerParams(
        onViewerReady: (document, _) =>
            setState(() => _pageCount = document.pages.length),
        onPageChanged: (page) {
          if (page != null && page != _page) {
            setState(() => _page = page);
          }
        },
        errorBannerBuilder: (context, error, stackTrace, documentRef) =>
            const Center(child: Text('This PDF could not be opened.')),
      ),
    ),
  );
}
