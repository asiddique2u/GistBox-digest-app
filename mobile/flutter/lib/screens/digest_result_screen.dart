import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:gistbox_mobile/data/json_digest_history_store.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/widgets/digest_markdown.dart';

class DigestResultScreen extends StatefulWidget {
  const DigestResultScreen({
    super.key,
    required this.record,
    required this.historyStore,
    this.initialSaveError,
  });

  final DigestRecord record;
  final DigestHistoryStore historyStore;
  final String? initialSaveError;

  @override
  State<DigestResultScreen> createState() => _DigestResultScreenState();
}

class _DigestResultScreenState extends State<DigestResultScreen> {
  late String? _saveError = widget.initialSaveError;
  bool _isSaving = false;

  Future<void> _retrySave() async {
    setState(() => _isSaving = true);
    String? error;
    try {
      await widget.historyStore.save(widget.record);
    } on FileSystemException {
      error = 'Could not save this digest on your device.';
    } on FormatException {
      error = 'Saved history could not be updated.';
    } on PlatformException {
      error = 'Local storage is unavailable on this device.';
    }
    if (mounted) {
      setState(() {
        _isSaving = false;
        _saveError = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Digest')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          Text(
            widget.record.title,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: const Color(0xFF1B2C25),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.record.source,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF536159)),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              Chip(label: Text('${widget.record.detailLevel.label} digest')),
              if (_saveError == null)
                const Chip(
                  avatar: Icon(Icons.bookmark_added_outlined, size: 18),
                  label: Text('Saved on this device'),
                ),
            ],
          ),
          if (_saveError != null) ...[
            const SizedBox(height: 8),
            MaterialBanner(
              content: Text(_saveError!),
              leading: const Icon(Icons.warning_amber_outlined),
              actions: [
                TextButton(
                  onPressed: _isSaving ? null : _retrySave,
                  child: Text(_isSaving ? 'Saving…' : 'Retry'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          DigestMarkdown(widget.record.summary),
        ],
      ),
    ),
  );
}
