import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/format.dart';
import '../../data/models/models.dart';

/// Full-screen photo viewer with pinch-zoom. Files open from local storage only.
class MediaPreviewScreen extends StatelessWidget {
  const MediaPreviewScreen({super.key, required this.message});
  final Message message;

  @override
  Widget build(BuildContext context) {
    final media = message.media!;
    final path = media.localPath;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(media.fileName, style: const TextStyle(fontSize: 15), overflow: TextOverflow.ellipsis),
          Text('${formatBytes(media.size)} · ${formatChatListTime(message.createdAt)} ${formatTime(message.createdAt)}',
              style: const TextStyle(fontSize: 12, color: Colors.white70)),
        ]),
        actions: [
          if (path != null)
            IconButton(
              tooltip: 'Open in another app',
              icon: const Icon(Icons.open_in_new),
              onPressed: () => OpenFilex.open(path),
            ),
        ],
      ),
      body: path == null
          ? const Center(child: Text('File is not on this phone', style: TextStyle(color: Colors.white)))
          : Center(
              child: InteractiveViewer(
                minScale: 1,
                maxScale: 5,
                child: Image.file(File(path), fit: BoxFit.contain),
              ),
            ),
      bottomNavigationBar: (message.body?.isNotEmpty ?? false)
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(message.body!, style: const TextStyle(color: Colors.white)),
              ),
            )
          : null,
    );
  }
}
