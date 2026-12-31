import 'dart:async';

import 'package:dotted_border/dotted_border.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:ui/chat/messages/chat_attachments.dart';
import 'package:ui/features/artifacts/omnibot_artifact_preview_page.dart';
import 'package:ui/l10n/l10n.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_link_preview.dart';
import 'package:ui/services/omnibot_resource_service.dart';
import 'package:ui/widgets/chat_link_scope.dart';
import 'package:ui/widgets/image_preview_overlay.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/voice_playback_coordinator.dart';
import 'package:ui/services/voice_playback_channel_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/streaming_text.dart';

import 'thinking_dots_indicator.dart';
import 'history_payload_attachments.dart';

import 'package:ui/chat/cards/card_widget_factory.dart';

import 'package:flutter_svg/flutter_svg.dart';

export 'package:ui/widgets/streaming_text.dart'
    show kThinkingText, kSummarizingText, kSummaryCompleteText;

/// Lets a timeline row place its own controls alongside the reply metrics.
class MessageFooterScope extends InheritedWidget {
  const MessageFooterScope({
    super.key,
    required this.builder,
    required super.child,
  });

  final Widget Function(
    ChatMessageModel message,
    int? input,
    int? output,
    List<Widget> details,
  )
  builder;

  @override
  bool updateShouldNotify(MessageFooterScope oldWidget) =>
      builder != oldWidget.builder;
}

/// 消息气泡组件
///
/// 根据消息类型渲染不同样式的气泡
/// - 用户消息：右侧深色气泡
/// - AI消息：左侧浅色气泡，使用StreamingText组件渲染流式内容
/// - 卡片消息（预留）：自定义卡片组件
class MessageBubble extends StatelessWidget {
  final ChatMessageModel message;

  /// 取消任务回调，参数为 taskId
  final void Function(String taskId)? onCancelTask;

  /// 是否允许深度思考卡片折叠
  final bool enableThinkingCollapse;

  /// 思考卡片完成后是否自动折叠
  final bool thinkingAutoCollapseOnComplete;

  /// 是否允许使用 ACP Agent 的行内工具调用样式。
  final bool useAgentToolPresentation;

  /// 强制覆盖深度思考卡片的头像显示
  final bool? showThinkingAvatarOverride;

  /// Treat persisted text in a completed run as fully rendered even when an
  /// old intermediate snapshot still carries `isFinal:false`.
  final bool forceTextFinal;

  /// 外层消息列表滚动控制器，用于卡片内嵌滚动与父列表联动
  final ScrollController? parentScrollController;
  final VoidCallback? onParentScrollHandoff;
  final OnRequestAuthorize? onRequestAuthorize;
  final void Function(ChatMessageModel message, LongPressStartDetails details)?
  onUserMessageLongPressStart;
  final VoidCallback? onRetryAgentMessage;
  final VoidCallback? onUserMessageEditTap;
  final VoidCallback? onStreamingTextLayoutChanged;
  final bool allowSpeechProvider;
  final AppBackgroundVisualProfile visualProfile;
  final AppBackgroundConfig appearanceConfig;

  const MessageBubble({
    super.key,
    required this.message,
    this.onCancelTask,
    this.enableThinkingCollapse = false,
    this.thinkingAutoCollapseOnComplete = true,
    this.useAgentToolPresentation = true,
    this.showThinkingAvatarOverride,
    this.forceTextFinal = false,
    this.parentScrollController,
    this.onParentScrollHandoff,
    this.onRequestAuthorize,
    this.onUserMessageLongPressStart,
    this.onRetryAgentMessage,
    this.onUserMessageEditTap,
    this.onStreamingTextLayoutChanged,
    this.allowSpeechProvider = false,
    this.visualProfile = AppBackgroundVisualProfile.defaultProfile,
    this.appearanceConfig = AppBackgroundConfig.defaults,
  });

  double get _chatTextSize => appearanceConfig.chatTextSize;
  double get _chatTextScale => resolvedChatTextScale(appearanceConfig);

  bool _usesThemeDrivenText() {
    return !appearanceConfig.isActive && !visualProfile.usesCustomTextColor;
  }

  Color _resolvedAiPrimaryTextColor(BuildContext context) {
    return _usesThemeDrivenText()
        ? context.omniPalette.textPrimary
        : visualProfile.primaryTextColor;
  }

  Color _resolvedAiSecondaryTextColor(BuildContext context) {
    return _usesThemeDrivenText()
        ? context.omniPalette.textSecondary
        : visualProfile.secondaryTextColor;
  }

  Color _resolvedUserPrimaryTextColor(BuildContext context) {
    return _usesThemeDrivenText()
        ? context.omniPalette.textPrimary
        : visualProfile.primaryTextColor;
  }

  Color _resolvedUserBubbleColor(BuildContext context) {
    if (!_usesThemeDrivenText()) {
      return visualProfile.userBubbleColor;
    }
    return context.omniPalette.surfaceElevated;
  }

  Color _resolvedAttachmentSurfaceColor(BuildContext context) {
    if (!_usesThemeDrivenText()) {
      return visualProfile.attachmentSurfaceColor;
    }
    return context.isDarkTheme
        ? context.omniPalette.surfaceElevated
        : visualProfile.attachmentSurfaceColor;
  }

  Color _resolvedAttachmentBorderColor(BuildContext context) {
    if (!_usesThemeDrivenText()) {
      return visualProfile.attachmentBorderColor;
    }
    return context.isDarkTheme
        ? context.omniPalette.borderSubtle
        : visualProfile.attachmentBorderColor;
  }

  Color _resolvedAttachmentIconColor(BuildContext context) {
    if (!_usesThemeDrivenText()) {
      return visualProfile.attachmentIconColor;
    }
    return context.isDarkTheme
        ? context.omniPalette.textSecondary
        : visualProfile.attachmentIconColor;
  }

  Color _resolvedAttachmentTextColor(BuildContext context) {
    if (!_usesThemeDrivenText()) {
      return visualProfile.attachmentTextColor;
    }
    return context.isDarkTheme
        ? context.omniPalette.textPrimary
        : visualProfile.attachmentTextColor;
  }

  @override
  Widget build(BuildContext context) {
    // user: 1=用户, 2=AI, 3=系统
    final isUserMessage = message.user == 1;
    final isCardMessage = message.type == 2; // 卡片消息

    // 卡片消息特殊布局：撑满整个聊天框宽度
    if (isCardMessage) {
      return Container(
        margin: const EdgeInsets.only(top: 8, bottom: 0),
        child: _buildMessageContent(context, isUserMessage),
      );
    }

    return Container(
      margin: EdgeInsets.only(
        top: isUserMessage ? 24 : 8,
        bottom: isUserMessage ? 16 : 0,
        right: isUserMessage ? 0 : 18.34,
      ),
      child: Row(
        mainAxisAlignment: isUserMessage
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          isUserMessage
              ? Flexible(child: _buildMessageContent(context, isUserMessage))
              : Expanded(child: _buildMessageContent(context, isUserMessage)),
        ],
      ),
    );
  }

  /// 构建消息内容
  Widget _buildMessageContent(BuildContext context, bool isUserMessage) {
    // 根据消息类型渲染不同内容
    // type: 1=普通消息, 2=卡片消息
    switch (message.type) {
      case 1: // 普通消息
        return _buildTextMessage(context, isUserMessage);

      case 2: // 卡片消息
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildCardMessage(context),
            HistoryPayloadAttachments(message: message),
          ],
        );

      default:
        return _buildTextMessage(context, isUserMessage);
    }
  }

  /// 构建文本消息
  Widget _buildTextMessage(BuildContext context, bool isUserMessage) {
    final text = message.text ?? '';
    final attachments = _extractAttachments();
    final linkPreviews = message.linkPreviews;

    if (isUserMessage) {
      // 用户消息：整块气泡长按触发快捷操作。
      return LayoutBuilder(
        builder: (context, constraints) {
          final fallbackMaxWidth = MediaQuery.sizeOf(context).width * 0.75;
          final availableWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : fallbackMaxWidth;
          final maxBubbleWidth = availableWidth * 0.78;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPressStart: onUserMessageLongPressStart == null
                ? null
                : (details) => onUserMessageLongPressStart!(message, details),
            child: Container(
              key: ValueKey('user-message-bubble-${message.id}'),
              constraints: BoxConstraints(maxWidth: maxBubbleWidth),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: ShapeDecoration(
                color: _resolvedUserBubbleColor(context),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (text.isNotEmpty)
                    _buildUserText(
                      context,
                      text,
                      onEditTap: onUserMessageEditTap,
                    ),
                  if (attachments.isNotEmpty) ...[
                    if (text.isNotEmpty) const SizedBox(height: 8),
                    _buildUserAttachmentList(context, attachments),
                  ],
                  if (linkPreviews.isNotEmpty) ...[
                    if (text.isNotEmpty || attachments.isNotEmpty)
                      const SizedBox(height: 8),
                    _buildLinkPreviewList(
                      context,
                      linkPreviews,
                      isUserMessage: true,
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );
    }

    if (attachments.isEmpty && linkPreviews.isEmpty) {
      // AI消息：简单文本样式，无背景
      return _buildAiTextWithSpeed(context, text, includeTurnUsageFooter: true);
    }

    // AI 消息按“正文 -> 附件 -> 链接预览”顺序分块展示。
    final hasContentAbove =
        text.isNotEmpty || attachments.isNotEmpty || linkPreviews.isNotEmpty;
    final turnUsageFooter = _buildTurnUsageFooter(
      context,
      voiceText: text,
      topSpacing: hasContentAbove ? 8 : 0,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (text.isNotEmpty)
          _buildAiTextWithSpeed(context, text, includeTurnUsageFooter: false),
        if (attachments.isNotEmpty) ...[
          if (text.isNotEmpty) const SizedBox(height: 8),
          _buildUserAttachmentList(context, attachments),
        ],
        if (linkPreviews.isNotEmpty) ...[
          if (text.isNotEmpty || attachments.isNotEmpty)
            const SizedBox(height: 8),
          _buildLinkPreviewList(context, linkPreviews, isUserMessage: false),
        ],
        ?turnUsageFooter,
      ],
    );
  }

  List<Map<String, dynamic>> _extractAttachments() {
    final raw = message.content?['attachments'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  Widget _buildUserAttachmentList(
    BuildContext context,
    List<Map<String, dynamic>> attachments,
  ) {
    final imageSources = <ImagePreviewSource>[];
    final imageIndices = List<int>.filled(attachments.length, -1);
    for (var i = 0; i < attachments.length; i++) {
      final item = attachments[i];
      if (item['historyPayloadOffloaded'] == true ||
          !isChatImageAttachment(item)) {
        continue;
      }
      final source = _resolveImageSource(item);
      if (source == null) continue;
      imageIndices[i] = imageSources.length;
      imageSources.add(source);
    }
    final heroTags = List.generate(
      imageSources.length,
      (i) => 'img_preview_${message.id}_$i',
    );

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: List.generate(attachments.length, (index) {
        final item = attachments[index];
        if (kIsWeb && item['historyPayloadOffloaded'] == true) {
          return _buildFileAttachmentChip(context, item);
        }
        if (item['historyPayloadOffloaded'] == true) {
          return HistoryPayloadAttachment(attachment: item);
        }
        final imageIndex = imageIndices[index];
        if (imageIndex >= 0) {
          return _buildImageAttachmentTile(
            context,
            imageSources,
            imageIndex,
            heroTags,
          );
        }
        final chip = _buildFileAttachmentChip(context, item);
        final reference = kIsWeb ? _workspaceAttachment(item) : null;
        if (reference == null) return chip;
        return InkWell(
          onTap: () => OmnibotResourceService.downloadWebResource(
            reference,
            fileName: _resolveAttachmentDisplayName(item),
          ),
          child: chip,
        );
      }),
    );
  }

  Widget _buildImageAttachmentTile(
    BuildContext context,
    List<ImagePreviewSource> allSources,
    int tappedIndex,
    List<String> heroTags,
  ) {
    final heroTag = heroTags[tappedIndex];
    return GestureDetector(
      onTap: () {
        if (allSources.isNotEmpty) {
          ImagePreviewOverlay.showAll(
            context,
            sources: allSources,
            initialIndex: tappedIndex.clamp(0, allSources.length - 1),
            heroTags: heroTags,
          );
        }
      },
      child: Container(
        width: 84,
        height: 84,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: _resolvedAttachmentSurfaceColor(context),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _resolvedAttachmentBorderColor(context),
            width: 1,
          ),
        ),
        child: Hero(
          tag: heroTag,
          child: Image(
            image: allSources[tappedIndex].thumbnail(context, 84),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _buildImageFallback(context),
          ),
        ),
      ),
    );
  }

  String? _workspaceAttachment(Map<String, dynamic> item) {
    if (item['deleted'] == true) return null;
    for (final key in ['path', 'url', 'uri']) {
      final value = item[key]?.toString().trim();
      if (value != null &&
          OmnibotResourceService.webDownloadUri(value) != null) {
        return value;
      }
    }
    return null;
  }

  ImagePreviewSource? _resolveImageSource(Map<String, dynamic> item) {
    final dataUrl = (item['dataUrl'] as String? ?? '').trim();
    if (dataUrl.startsWith('data:')) {
      final source = ImagePreviewSource.fromDataUrl(dataUrl);
      if (source != null) return source;
    }
    final url = (item['url'] as String? ?? '').trim();
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return NetworkImageSource(url);
    }
    if (url.startsWith('data:')) {
      final source = ImagePreviewSource.fromDataUrl(url);
      if (source != null) return source;
    }
    if (kIsWeb) {
      final uri = OmnibotResourceService.webDownloadUri(
        _workspaceAttachment(item) ?? '',
      );
      return uri == null ? null : NetworkImageSource(uri.toString());
    }
    final path = (item['path'] as String? ?? '').trim();
    if (path.isNotEmpty && !path.startsWith('http')) {
      return FileImageSource(path);
    }
    return null;
  }

  Widget _buildImageFallback(BuildContext context) {
    return Center(
      child: Icon(
        Icons.image_not_supported_outlined,
        size: 20,
        color: _resolvedAttachmentIconColor(context),
      ),
    );
  }

  Widget _buildFileAttachmentChip(
    BuildContext context,
    Map<String, dynamic> item,
  ) {
    final displayName = _resolveAttachmentDisplayName(item);
    final sizeText = item['deleted'] == true
        ? (Localizations.localeOf(context).languageCode == 'en'
              ? 'Deleted'
              : '已删除')
        : formatChatAttachmentSize(item['size']);

    return Container(
      constraints: const BoxConstraints(maxWidth: 220, minHeight: 40),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _resolvedAttachmentSurfaceColor(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _resolvedAttachmentBorderColor(context),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.insert_drive_file_outlined,
            size: 15,
            color: _resolvedAttachmentIconColor(context),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              sizeText.isEmpty ? displayName : '$displayName\n$sizeText',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _resolvedAttachmentTextColor(context),
                fontSize: 12,
                fontWeight: FontWeight.w500,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 链接预览独立成块，便于保持引用式层级和轻量点击反馈。
  Widget _buildLinkPreviewList(
    BuildContext context,
    List<ChatLinkPreview> previews, {
    required bool isUserMessage,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: previews.asMap().entries.map((entry) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: entry.key == previews.length - 1 ? 0 : 8,
          ),
          child: _buildLinkPreviewCard(
            context,
            entry.value,
            entry.key,
            isUserMessage: isUserMessage,
          ),
        );
      }).toList(),
    );
  }

  Widget _buildLinkPreviewCard(
    BuildContext context,
    ChatLinkPreview preview,
    int index, {
    required bool isUserMessage,
  }) {
    final isEnglish =
        Localizations.maybeLocaleOf(context)?.languageCode == 'en';
    final title = preview.title.trim();
    final description = preview.description.trim();
    final siteName = preview.displaySiteName.trim();
    final hasImage =
        preview.imageUrl.startsWith('http://') ||
        preview.imageUrl.startsWith('https://');
    final primaryColor = isUserMessage
        ? _resolvedUserPrimaryTextColor(context)
        : _resolvedAiPrimaryTextColor(context);
    final secondaryBaseColor = isUserMessage
        ? _resolvedUserPrimaryTextColor(context)
        : _resolvedAiSecondaryTextColor(context);
    final lineColor = secondaryBaseColor.withValues(alpha: 0.42);
    final metaColor = secondaryBaseColor.withValues(alpha: 0.82);
    final secondaryColor = secondaryBaseColor.withValues(alpha: 0.94);
    final statusLabel = switch (preview.status) {
      ChatLinkPreview.statusLoading => isEnglish ? 'Loading preview' : '加载预览中',
      ChatLinkPreview.statusFailed =>
        isEnglish ? 'Preview unavailable' : '预览暂不可用',
      _ => '',
    };

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('link-preview-card-$index'),
        onTap: () {
          if (preview.url.isEmpty) {
            return;
          }
          _handleChatLinkTap(context, preview.url);
        },
        borderRadius: BorderRadius.circular(8),
        child: Container(
          key: ValueKey('link-preview-quote-$index'),
          constraints: BoxConstraints(maxWidth: isUserMessage ? 320 : 360),
          padding: const EdgeInsets.only(left: 10, top: 2, right: 2, bottom: 2),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: lineColor, width: 3)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (siteName.isNotEmpty)
                        Text(
                          siteName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: metaColor,
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                            height: 1.2,
                          ),
                        ),
                      if (title.isNotEmpty) ...[
                        if (siteName.isNotEmpty) const SizedBox(height: 2),
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: primaryColor,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            height: 1.22,
                          ),
                        ),
                      ],
                      if (description.isNotEmpty) ...[
                        if (title.isNotEmpty || siteName.isNotEmpty)
                          const SizedBox(height: 2),
                        Text(
                          description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: secondaryColor,
                            fontSize: 10.5,
                            height: 1.25,
                          ),
                        ),
                      ],
                      if (statusLabel.isNotEmpty &&
                          preview.status != ChatLinkPreview.statusReady) ...[
                        if (title.isNotEmpty ||
                            description.isNotEmpty ||
                            siteName.isNotEmpty)
                          const SizedBox(height: 2),
                        Text(
                          statusLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: metaColor,
                            fontSize: 10,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (hasImage) ...[
                const SizedBox(width: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image(
                    image: NetworkImageSource(preview.imageUrl)
                        .thumbnail(context, 40),
                    width: 40,
                    height: 40,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        _buildLinkPreviewImageFallback(context),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLinkPreviewImageFallback(BuildContext context) {
    final color = _resolvedAttachmentIconColor(context);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      color: color.withValues(alpha: 0.08),
      child: Icon(
        Icons.link_outlined,
        size: 14,
        color: color.withValues(alpha: 0.72),
      ),
    );
  }

  Future<void> _handleChatLinkTap(BuildContext context, String url) async {
    if (!kIsWeb && url.startsWith('omnibot://')) {
      await OmnibotResourceService.ensureWorkspacePathsLoaded();
      if (!context.mounted) return;
      final metadata = OmnibotResourceService.resolveUri(url);
      if (metadata != null) {
        await showOmnibotArtifactPreviewSheet(context, metadata);
        return;
      }
    }
    if (context.mounted) await ChatLinkScope.open(context, url);
  }

  String _resolveAttachmentDisplayName(Map<String, dynamic> item) {
    final name = chatAttachmentName(item);
    if (name.isNotEmpty) return name;
    final url = (item['url'] as String? ?? '').trim();
    if (url.isNotEmpty) {
      final normalizedUrl = url.split('?').first;
      final segments = normalizedUrl.split('/');
      if (segments.isNotEmpty && segments.last.isNotEmpty) {
        return segments.last;
      }
    }
    return '附件';
  }

  /// 构建用户文本（不使用流式效果）
  Widget _buildUserText(
    BuildContext context,
    String text, {
    VoidCallback? onEditTap,
  }) {
    final textWidget = Text(
      text,
      style: TextStyle(
        color: _resolvedUserPrimaryTextColor(context),
        fontSize: _chatTextSize,
        fontWeight: FontWeight.w400,
        height: 1.43,
        letterSpacing: 0.33,
      ),
      textAlign: TextAlign.left,
    );
    if (onEditTap == null || message.isHistoryPayloadOffloaded) {
      return textWidget;
    }
    final underlineColor = _resolvedUserPrimaryTextColor(context)
        .withValues(alpha: 0.52);
    return Semantics(
      button: true,
      label: context.trLegacy('编辑消息'),
      child: GestureDetector(
        key: ValueKey('user-message-edit-trigger-${message.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: onEditTap,
        child: DottedBorder(
          options: CustomPathDottedBorderOptions(
            padding: const EdgeInsets.only(bottom: 2),
            color: underlineColor,
            strokeWidth: 1,
            dashPattern: const <double>[3, 3],
            strokeCap: StrokeCap.round,
            customPath: (size) => Path()
              ..moveTo(0, size.height)
              ..lineTo(size.width, size.height),
          ),
          child: textWidget,
        ),
      ),
    );
  }

  /// 构建AI文本（使用StreamingText组件）
  Widget _buildAiText(BuildContext context, String text, {Widget? trailing}) {
    final aiPrimaryTextColor = _resolvedAiPrimaryTextColor(context);
    final aiSecondaryTextColor = _resolvedAiSecondaryTextColor(context);
    final enableMarkdown = _shouldRenderMarkdown();
    // 如果是 loading 状态，显示浮动三个点动画（左对齐，与回复文本位置一致）
    if (message.isLoading) {
      return Align(
        alignment: Alignment.centerLeft,
        child: ThinkingDotsIndicator(dotColor: aiSecondaryTextColor),
      );
    }

    // 如果是总结中状态，显示"总结中"提示
    if (message.isSummarizing) {
      return _buildSummarizingIndicator();
    }

    // 如果有内容且之前是总结状态（通过taskId判断），显示"总结如下"前缀
    final bool isSummaryContent = message.id.startsWith('task-summary-');

    if (isSummaryContent && text.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSummaryCompleteHeader(),
          const SizedBox(height: 8),
          StreamingText(
            enableMarkdown: enableMarkdown,
            markdownRenderedLength: _markdownRenderedLength(),
            isFinal: !_isStreamingMarkdown(),
            fullText: text,
            selectable: true,
            onDisplayedTextChanged: onStreamingTextLayoutChanged,
            onResourceOpen: showOmnibotArtifactPreviewSheet,
            trailing: trailing,
            style: TextStyle(
              fontSize: _chatTextSize,
              color: aiPrimaryTextColor,
              height: 1.57,
            ),
          ),
        ],
      );
    }

    return StreamingText(
      enableMarkdown: enableMarkdown,
      markdownRenderedLength: _markdownRenderedLength(),
      isFinal: !_isStreamingMarkdown(),
      fullText: text,
      selectable: true,
      onDisplayedTextChanged: onStreamingTextLayoutChanged,
      onResourceOpen: showOmnibotArtifactPreviewSheet,
      trailing: trailing,
      style: TextStyle(
        fontSize: _chatTextSize,
        color: aiPrimaryTextColor,
        height: 1.57,
      ),
    );
  }

  bool _shouldRenderMarkdown() {
    final raw = message.content?['renderMarkdown'];
    return raw is bool ? raw : true;
  }

  int? _markdownRenderedLength() {
    final raw = message.content?['markdownRenderedLength'];
    return raw is int ? raw : null;
  }

  bool _isStreamingMarkdown() {
    if (forceTextFinal) {
      return false;
    }
    if (message.content?['isStreamingMarkdown'] == true) {
      return true;
    }
    return message.streamMeta?['isFinal'] == false;
  }

  /// AI text with optional inference speed label
  Widget _buildAiTextWithSpeed(
    BuildContext context,
    String text, {
    required bool includeTurnUsageFooter,
  }) {
    final speed = _decodeTokensPerSecond;
    final aiText = _buildAiText(context, text);
    final retryingStatus = _buildAgentRetryingStatus(context);
    final errorFooter = _buildAgentErrorFooter(context, text);
    final showPrimaryText =
        text.isNotEmpty || message.isLoading || message.isSummarizing;
    final hasContentAbove =
        showPrimaryText ||
        speed != null ||
        retryingStatus != null ||
        errorFooter != null;
    final turnUsageFooter = includeTurnUsageFooter
        ? _buildTurnUsageFooter(
            context,
            voiceText: text,
            topSpacing: hasContentAbove ? 8 : 0,
          )
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showPrimaryText) aiText,
        if (speed != null) ...[
          const SizedBox(height: 4),
          Text(
            '${speed.toStringAsFixed(1)} tok/s',
            style: TextStyle(
              fontSize: 11,
              color: _resolvedAiSecondaryTextColor(context)
                  .withValues(alpha: 0.6),
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
        if (retryingStatus != null) ...[
          if (showPrimaryText || speed != null) const SizedBox(height: 8),
          retryingStatus,
        ],
        if (errorFooter != null) ...[
          if (showPrimaryText || speed != null || retryingStatus != null)
            const SizedBox(height: 8),
          errorFooter,
        ],
        ?turnUsageFooter,
      ],
    );
  }

  /// Icon-only voice playback control placed inline with the turn metadata row.
  Widget _buildVoiceActionIcon(BuildContext context, String text) {
    final coordinator = VoicePlaybackCoordinator.instance;
    final english = Localizations.maybeLocaleOf(context)?.languageCode == 'en';
    final palette = context.omniPalette;
    final colorScheme = Theme.of(context).colorScheme;
    final state = coordinator.stateFor(message.id);
    final isPlaying = state.status == VoicePlaybackStatus.playing;
    final isBusy = state.status == VoicePlaybackStatus.synthesizing;
    final isPaused = state.status == VoicePlaybackStatus.paused;
    final hasError = state.status == VoicePlaybackStatus.error;
    final showStop = isPlaying || isPaused;

    final tooltip = isBusy
        ? (english ? 'Preparing speech' : '语音生成中')
        : hasError && state.error.isNotEmpty
        ? state.error
        : hasError
        ? (english ? 'Playback failed · Retry' : '播放失败 · 点击重试')
        : isPlaying
        ? (english ? 'Pause speech' : '暂停朗读')
        : isPaused
        ? (english ? 'Resume speech' : '继续朗读')
        : (english ? 'Read aloud' : '朗读回复');

    final secondaryText = _resolvedAiSecondaryTextColor(context);
    final useCustomSurface = !_usesThemeDrivenText();
    final Color backgroundColor;
    final Color borderColor;
    final Color foregroundColor;
    if (hasError) {
      backgroundColor = colorScheme.error.withValues(alpha: 0.10);
      borderColor = colorScheme.error.withValues(alpha: 0.22);
      foregroundColor = colorScheme.error;
    } else if (isPlaying) {
      backgroundColor = useCustomSurface
          ? palette.brandPrimary.withValues(alpha: 0.18)
          : palette.brandSurface;
      borderColor = palette.brandPrimary.withValues(alpha: 0.26);
      foregroundColor = palette.brandPrimary;
    } else if (isPaused) {
      backgroundColor = useCustomSurface
          ? _resolvedAttachmentSurfaceColor(context)
          : palette.surfaceSecondary;
      borderColor = useCustomSurface
          ? _resolvedAttachmentBorderColor(context)
          : palette.borderSubtle;
      foregroundColor = _resolvedAiPrimaryTextColor(context);
    } else {
      backgroundColor = Colors.transparent;
      borderColor = Colors.transparent;
      foregroundColor = secondaryText.withValues(alpha: 0.78);
    }

    final animationDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);

    return AnimatedContainer(
      duration: animationDuration,
      curve: Curves.easeOutCubic,
      height: 24,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: tooltip,
            child: Semantics(
              label: tooltip,
              button: true,
              enabled: !isBusy,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: ValueKey('voice-playback-${message.id}'),
                  borderRadius: BorderRadius.horizontal(
                    left: const Radius.circular(999),
                    right: Radius.circular(showStop ? 4 : 999),
                  ),
                  onTap: isBusy
                      ? null
                      : () => coordinator.togglePlayback(
                          messageId: message.id,
                          text: text,
                        ),
                  child: SizedBox(
                    width: showStop ? 24 : 26,
                    height: 24,
                    child: Center(
                      child: isBusy
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.6,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  palette.brandPrimary,
                                ),
                              ),
                            )
                          : Icon(
                              hasError
                                  ? LucideIcons.circleAlert
                                  : isPlaying
                                  ? LucideIcons.pause
                                  : isPaused
                                  ? LucideIcons.play
                                  : LucideIcons.volume2,
                              size: showStop ? 12.5 : 14,
                              color: foregroundColor,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (showStop) ...[
            Container(
              width: 0.8,
              height: 11,
              color: foregroundColor.withValues(alpha: 0.22),
            ),
            Tooltip(
              message: english ? 'Stop' : '停止朗读',
              child: Semantics(
                label: english ? 'Stop' : '停止朗读',
                button: true,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: ValueKey('voice-playback-stop-${message.id}'),
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(999),
                    ),
                    onTap: () => coordinator.stopPlayback(message.id),
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Center(
                        child: Icon(
                          LucideIcons.x,
                          size: 12,
                          color: foregroundColor.withValues(alpha: 0.72),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget? _buildAgentRetryingStatus(BuildContext context) {
    if (message.content?['agentRetrying'] != true) {
      return null;
    }
    final statusText = (message.content?['agentRetryStatusText'] ?? '')
        .toString()
        .trim();
    if (statusText.isEmpty) {
      return null;
    }
    final secondaryColor = _resolvedAiSecondaryTextColor(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            valueColor: AlwaysStoppedAnimation<Color>(secondaryColor),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            statusText,
            style: TextStyle(
              fontSize: 12 * _chatTextScale,
              color: secondaryColor,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }

  Widget? _buildAgentErrorFooter(BuildContext context, String text) {
    final errorText = (message.content?['agentErrorText'] ?? '')
        .toString()
        .trim();
    final retryable = message.content?['agentRetryable'] == true;
    final showRetryButton =
        retryable &&
        !message.isHistoryPayloadOffloaded &&
        onRetryAgentMessage != null;
    final showErrorText = errorText.isNotEmpty && errorText != text.trim();
    if (!showErrorText && !showRetryButton) {
      return null;
    }
    final warningColor = Theme.of(context).colorScheme.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showErrorText)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: warningColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              errorText,
              style: TextStyle(
                fontSize: 12 * _chatTextScale,
                color: warningColor,
                height: 1.4,
              ),
            ),
          ),
        if (showRetryButton)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onRetryAgentMessage,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(LegacyTextLocalizer.isEnglish ? 'Retry' : '重试本轮'),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                foregroundColor: warningColor,
              ),
            ),
          ),
      ],
    );
  }

  Widget? _buildTurnUsageFooter(
    BuildContext context, {
    String? voiceText,
    double topSpacing = 0,
  }) {
    final footer = context
        .dependOnInheritedWidgetOfExactType<MessageFooterScope>();
    final usage = message.turnUsage;
    final input = usage == null ? null : _readIntValue(usage['in']);
    final output = usage == null ? null : _readIntValue(usage['out']);
    final cache = usage == null ? null : _readIntValue(usage['cache']);
    final endedAt = usage == null ? null : _readIntValue(usage['endedAt']);
    final durationMs = usage == null
        ? null
        : _readIntValue(usage['durationMs']);
    final hasUsage = input != null || output != null || cache != null;
    final hasUsageMetrics = hasUsage || endedAt != null;
    final canHostVoice =
        !kIsWeb &&
        voiceText != null &&
        voiceText.trim().isNotEmpty &&
        message.user == 2 &&
        message.type == 1 &&
        !message.isLoading &&
        !message.isSummarizing;
    if (footer == null && !hasUsageMetrics && !canHostVoice) return null;

    Widget buildRow({Widget? voiceAction}) {
      if (footer == null && !hasUsageMetrics && voiceAction == null) {
        return const SizedBox.shrink();
      }
      final textColor = _resolvedAiSecondaryTextColor(context)
          .withValues(alpha: 0.72);
      final ended = endedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(endedAt).toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      final seconds = durationMs == null ? null : durationMs ~/ 1000;
      final duration = seconds == null
          ? null
          : seconds < 60
          ? '${(durationMs! / 1000).toStringAsFixed(1)}s'
          : '${seconds ~/ 60}m ${seconds % 60}s';
      final details = <Widget>[
        if (cache != null)
          _buildTurnUsageMetric(
            icon: LucideIcons.databaseZap,
            value: cache,
            color: textColor,
          ),
        if (ended != null && duration != null && durationMs! >= 0)
          _buildTurnUsageMetric(
            icon: LucideIcons.timer,
            text: duration,
            color: textColor,
          ),
        if (ended != null)
          Tooltip(
            message: ended.toString(),
            child: _buildTurnUsageMetric(
              icon: LucideIcons.circleCheck,
              text:
                  '${two(ended.hour)}:${two(ended.minute)}:${two(ended.second)}',
              color: textColor,
            ),
          ),
        ?voiceAction,
      ];
      if (footer != null) {
        return footer.builder(message, input, output, details);
      }
      return Padding(
        padding: EdgeInsets.only(top: topSpacing + 4, bottom: 4),
        child: Wrap(
          spacing: 9,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (input != null)
              _buildTurnUsageMetric(
                icon: Icons.arrow_downward_rounded,
                value: input,
                color: textColor,
              ),
            if (output != null)
              _buildTurnUsageMetric(
                icon: Icons.arrow_upward_rounded,
                value: output,
                color: textColor,
              ),
            ...details,
          ],
        ),
      );
    }

    if (!canHostVoice) {
      return buildRow();
    }
    final coordinator = VoicePlaybackCoordinator.instance;
    return AnimatedBuilder(
      animation: coordinator,
      builder: (context, _) {
        final showVoice = coordinator.shouldShowVoiceButton(
          user: message.user,
          type: message.type,
          text: voiceText,
          allowSpeechProvider: allowSpeechProvider,
        );
        return buildRow(
          voiceAction: showVoice
              ? _buildVoiceActionIcon(context, voiceText)
              : null,
        );
      },
    );
  }

  Widget _buildTurnUsageMetric({
    required IconData icon,
    int? value,
    String? text,
    required Color color,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 3),
        Text(
          text ?? _formatUsageValue(value),
          style: TextStyle(
            fontSize: 11 * _chatTextScale,
            color: color,
            height: 1.1,
          ),
        ),
      ],
    );
  }

  int? _readIntValue(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  String _formatUsageValue(int? value) {
    if (value == null || value <= 0) {
      return '0';
    }
    if (value >= 1000000) {
      final formatted = (value / 1000000).toStringAsFixed(
        value % 1000000 == 0 ? 0 : 1,
      );
      return '${formatted.replaceAll(RegExp(r'\.0$'), '')}m';
    }
    if (value >= 1000) {
      final formatted = (value / 1000).toStringAsFixed(
        value % 1000 == 0 ? 0 : 1,
      );
      return '${formatted.replaceAll(RegExp(r'\.0$'), '')}k';
    }
    return value.toString();
  }

  double? get _decodeTokensPerSecond {
    final raw = message.content?['decodeTokensPerSecond'];
    if (raw is double) return raw;
    if (raw is num) return raw.toDouble();
    if (raw is String) return double.tryParse(raw);
    return null;
  }

  /// 构建"总结中"指示器
  Widget _buildSummarizingIndicator() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SvgPicture.asset(
          'assets/common/summary_loading.svg',
          width: 16,
          height: 16,
          colorFilter: ColorFilter.mode(
            visualProfile.accentBlue,
            BlendMode.srcIn,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          kSummarizingText,
          style: TextStyle(
            fontSize: 14 * _chatTextScale,
            color: visualProfile.accentBlue,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        ThinkingDotsIndicator(
          dotColor: visualProfile.accentBlue,
          dotSize: 6.0,
          spacing: 3.0,
        ),
      ],
    );
  }

  /// 构建"总结如下"标题
  Widget _buildSummaryCompleteHeader() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SvgPicture.asset(
          'assets/common/summary_complete.svg',
          width: 16,
          height: 16,
          colorFilter: ColorFilter.mode(
            visualProfile.accentGreen,
            BlendMode.srcIn,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          kSummaryCompleteText,
          style: TextStyle(
            fontSize: 14 * _chatTextScale,
            color: visualProfile.accentGreen,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  /// 构建卡片消息
  Widget _buildCardMessage(BuildContext context) {
    final cardData = Map<String, dynamic>.from(message.cardData ?? {});
    cardData.putIfAbsent('cardId', () => message.contentId ?? message.id);

    // 卡片消息撑满聊天框宽度，减去头像和间距的宽度
    return SizedBox(
      width: double.infinity,
      child: CardWidgetFactory.createCard(
        cardData,
        onRequestAuthorize: onRequestAuthorize,
        onCancelTask: onCancelTask,
        enableThinkingCollapse: enableThinkingCollapse,
        thinkingAutoCollapseOnComplete: thinkingAutoCollapseOnComplete,
        useAgentToolPresentation: useAgentToolPresentation,
        showThinkingAvatarOverride: showThinkingAvatarOverride,
        parentScrollController: parentScrollController,
        onParentScrollHandoff: onParentScrollHandoff,
        onStreamingTextLayoutChanged: onStreamingTextLayoutChanged,
        appearanceConfig: appearanceConfig,
        visualProfile: visualProfile,
      ),
    );
  }
}
