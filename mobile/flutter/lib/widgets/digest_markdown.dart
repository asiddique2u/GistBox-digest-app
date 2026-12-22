import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

class DigestMarkdown extends StatelessWidget {
  const DigestMarkdown(this.data, {super.key, this.onTapLink});

  final String data;

  /// Receives the target of a tapped link; links do nothing without it.
  final void Function(String href)? onTapLink;

  MarkdownStyleSheet _styleSheet(BuildContext context) {
    final theme = Theme.of(context);
    final body = theme.textTheme.bodyMedium;
    return MarkdownStyleSheet(
      a: TextStyle(color: theme.colorScheme.primary),
      p: body,
      pPadding: EdgeInsets.zero,
      code: body?.copyWith(fontFamily: 'monospace'),
      h1: theme.textTheme.headlineSmall,
      h1Padding: EdgeInsets.zero,
      h2: theme.textTheme.titleLarge,
      h2Padding: EdgeInsets.zero,
      h3: theme.textTheme.titleMedium,
      h3Padding: EdgeInsets.zero,
      h4: theme.textTheme.bodyLarge,
      h4Padding: EdgeInsets.zero,
      h5: theme.textTheme.bodyLarge,
      h5Padding: EdgeInsets.zero,
      h6: theme.textTheme.bodyLarge,
      h6Padding: EdgeInsets.zero,
      em: const TextStyle(fontStyle: FontStyle.italic),
      strong: const TextStyle(fontWeight: FontWeight.bold),
      del: const TextStyle(decoration: TextDecoration.lineThrough),
      blockquote: body,
      img: body,
      checkbox: body?.copyWith(color: theme.colorScheme.primary),
      blockSpacing: 8,
      listIndent: 24,
      listBullet: body,
      listBulletPadding: const EdgeInsets.only(right: 4),
      tableHead: const TextStyle(fontWeight: FontWeight.w600),
      tableBody: body,
      tableBorder: TableBorder.all(color: theme.colorScheme.outlineVariant),
      blockquotePadding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 4,
      ),
      blockquoteDecoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(3),
        border: Border(
          left: BorderSide(color: theme.colorScheme.primary, width: 3),
        ),
      ),
      codeblockPadding: const EdgeInsets.all(8),
      codeblockDecoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      // Avoid network requests from image links in untrusted digest text.
      MarkdownBody(
        data: data,
        selectable: true,
        styleSheet: _styleSheet(context),
        onTapLink: onTapLink == null
            ? null
            : (_, href, _) {
                if (href != null) {
                  onTapLink!(href);
                }
              },
        imageBuilder: (_, _, alt) =>
            alt == null || alt.isEmpty ? const SizedBox.shrink() : Text(alt),
      );
}
