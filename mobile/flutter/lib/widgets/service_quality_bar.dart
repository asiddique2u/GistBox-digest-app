import 'package:gistbox_mobile/data/served_by.dart';
import 'package:material_ui/material_ui.dart';

/// A thin strip above every screen saying which AI service answered last,
/// and a snackbar when the service changes.
class ServiceQualityFrame extends StatefulWidget {
  const ServiceQualityFrame({
    super.key,
    required this.tracker,
    required this.messengerKey,
    required this.child,
  });

  final ServedByTracker tracker;
  final GlobalKey<ScaffoldMessengerState> messengerKey;
  final Widget child;

  @override
  State<ServiceQualityFrame> createState() => _ServiceQualityFrameState();
}

class _ServiceQualityFrameState extends State<ServiceQualityFrame> {
  @override
  void initState() {
    super.initState();
    widget.tracker.addListener(_changed);
  }

  @override
  void didUpdateWidget(ServiceQualityFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tracker != widget.tracker) {
      oldWidget.tracker.removeListener(_changed);
      widget.tracker.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.tracker.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) {
      return;
    }
    setState(() {});
    final notice = widget.tracker.takeNotice();
    if (notice == null) {
      return;
    }
    widget.messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 8),
          backgroundColor: notice.warning
              ? const Color(0xFF7A2E28)
              : const Color(0xFF214B39),
          content: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                notice.warning
                    ? Icons.warning_amber_rounded
                    : Icons.info_outline,
                color: Colors.white,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(notice.message)),
            ],
          ),
          action: SnackBarAction(
            label: 'OK',
            textColor: Colors.white,
            onPressed: () {},
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Column(
      children: [
        Material(
          color: const Color(0xFFF5F6F2),
          child: Padding(
            padding: EdgeInsets.only(
              top: media.padding.top + 4,
              left: 12,
              right: 12,
              bottom: 2,
            ),
            child: Align(
              alignment: Alignment.centerRight,
              child: QualityBadge(served: widget.tracker.current),
            ),
          ),
        ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

class QualityBadge extends StatelessWidget {
  const QualityBadge({super.key, required this.served});

  final ServedBy? served;

  @override
  Widget build(BuildContext context) {
    final served = this.served;
    final (background, border, foreground) = switch (served?.quality) {
      ServiceQuality.high => (
        const Color(0xFFE9F1EB),
        const Color(0xFFB9D8C4),
        const Color(0xFF214B39),
      ),
      ServiceQuality.medium => (
        const Color(0xFFFBF4DF),
        const Color(0xFFECD9A4),
        const Color(0xFF7A5A12),
      ),
      ServiceQuality.low => (
        const Color(0xFFFBECEA),
        const Color(0xFFEEC3BF),
        const Color(0xFFAD453D),
      ),
      null => (Colors.white, const Color(0xFFE5E9E3), const Color(0xFF536159)),
    };
    final text = served == null
        ? 'Quality: –'
        : 'Quality: ${qualityLabel(served.quality)} · '
              '${providerName(served.provider)}';
    return Semantics(
      label: served == null
          ? 'Answer quality is shown after the first answer'
          : 'Answer quality ${qualityLabel(served.quality)}, '
                'from ${providerName(served.provider)}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: background,
          border: Border.all(color: border),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: foreground,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
