part of 'chat_input_area.dart';

extension _ChatInputAttachmentSupport on _ChatInputAreaStateBase {
  Widget _buildAttachmentPreview() {
    final imageSources = <ImagePreviewSource>[];
    final heroTags = <String>[];
    final imageIndices = List<int>.filled(widget.attachments.length, -1);
    for (final (index, item) in widget.attachments.indexed) {
      if (!item.isImage) continue;
      imageIndices[index] = imageSources.length;
      final bytes = item.previewBytes;
      imageSources.add(
        bytes == null ? FileImageSource(item.path) : MemoryImageSource(bytes),
      );
      heroTags.add('img_preview_input_${item.id}');
    }

    return SizedBox(
      height: widget.attachmentPreviewHeight ?? 72,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: widget.attachments.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = widget.attachments[index];
          final imageIndex = imageIndices[index];
          if (imageIndex >= 0) {
            return _buildImageAttachmentTile(
              item,
              imageSources,
              imageIndex,
              heroTags,
            );
          }
          if (widget.attachmentTileBuilder != null) {
            return widget.attachmentTileBuilder!(
              context,
              item,
              () => widget.onRemoveAttachment?.call(item.id),
            );
          }
          return _buildFileAttachmentTile(item);
        },
      ),
    );
  }

  Widget _buildImageAttachmentTile(
    ChatInputAttachment item,
    List<ImagePreviewSource> allSources,
    int tappedIndex,
    List<String> heroTags,
  ) {
    final heroTag = heroTags[tappedIndex];
    final palette = context.omniPalette;
    return GestureDetector(
      onTap: () => ImagePreviewOverlay.showAll(
        context,
        sources: allSources,
        initialIndex: tappedIndex.clamp(0, allSources.length - 1),
        heroTags: heroTags,
      ),
      child: Stack(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.borderSubtle, width: 1),
              color: palette.surfaceSecondary,
            ),
            clipBehavior: Clip.antiAlias,
            child: Hero(
              tag: heroTag,
              child: Image(
                image: allSources[tappedIndex].thumbnail(context, 72),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Center(
                  child: Icon(
                    Icons.image_not_supported_outlined,
                    size: 20,
                    color: palette.textTertiary,
                  ),
                ),
              ),
            ),
          ),
          _buildAttachmentRemoveButton(item.id),
        ],
      ),
    );
  }

  Widget _buildFileAttachmentTile(ChatInputAttachment item) {
    final sizeText = formatChatAttachmentSize(item.size);
    final palette = context.omniPalette;
    final tileColor = palette.surfaceSecondary;
    final tileBorderColor = palette.borderSubtle;
    final textColor = palette.textSecondary;
    final iconColor = palette.textPrimary;
    return Stack(
      children: [
        Container(
          width: 160,
          height: 72,
          padding: const EdgeInsets.fromLTRB(10, 8, 28, 8),
          decoration: BoxDecoration(
            color: tileColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tileBorderColor, width: 1),
          ),
          child: Row(
            children: [
              Icon(
                Icons.insert_drive_file_outlined,
                size: 18,
                color: iconColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  sizeText.isEmpty ? item.name : '${item.name}\n$sizeText',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: textColor,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ),
        _buildAttachmentRemoveButton(item.id),
      ],
    );
  }

  Widget _buildAttachmentRemoveButton(String attachmentId) {
    if (widget.onRemoveAttachment == null) {
      return const SizedBox.shrink();
    }
    return Positioned(
      right: 4,
      top: 4,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onRemoveAttachment?.call(attachmentId),
        child: Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.62),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.close_rounded, size: 12, color: Colors.white),
        ),
      ),
    );
  }
}
