import 'package:flutter/material.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/l10n/l10n.dart';
import 'package:ui/core/mixins/page_lifecycle_mixin.dart';
import 'package:ui/features/memory/models/mem0_memory_item.dart';
import 'package:ui/features/memory/pages/memory_center/widgets/mem0_memory_editor_sheet.dart';
import 'package:ui/features/memory/pages/memory_center/widgets/mem0_memory_section.dart';

import 'package:ui/features/memory/pages/memory_center/widgets/memory_card.dart';
import 'package:ui/features/memory/pages/memory_center/widgets/tag_section.dart';
import 'package:ui/features/memory/services/mem0_memory_service.dart';
import 'package:ui/theme/app_colors.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/selection_bottom_bar.dart';
import 'package:ui/services/workspace_memory_service.dart' as workspace_memory;

import '../../models/memory_model.dart';

import 'package:ui/utils/ui.dart';
import 'package:ui/features/memory/pages/memory_center/widgets/memory_card_list.dart';
import 'package:ui/theme/app_text_styles.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/widgets/common_app_bar.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';

/// 记忆建议的前三条记录ID存储key
const String kMemorySuggestionTopThreeIdsKey =
    'memory_suggestion_top_three_ids';

/// 记忆建议的存储key
const String kMemorySuggestionKey = 'memory_suggestion';

class MemoryCenterPage extends StatefulWidget {
  const MemoryCenterPage({super.key});

  @override
  State<MemoryCenterPage> createState() => MemoryCenterPageState();
}

class MemoryCenterPageState extends State<MemoryCenterPage>
    with
        WidgetsBindingObserver,
        PageLifecycleMixin<MemoryCenterPage> {
  Set<String> selectedTagIds = {}; // 支持多选（all/type/app）

  List<AppTag> localMemoryTags = [];
  List<MemoryCardModel> localMemoryCards = [];

  bool _isLoading = true;
  bool _hasLoadedOnce = false;
  bool _isBlurred = false;
  MemoryCardModel? _longPressedCard;
  Rect? _longPressedCardRect;
  String? _longPressedCardTime;

  // 选择模式状态
  bool _isSelectionMode = false;
  Set<int> _selectedCardIds = {};
  final Map<int, workspace_memory.WorkspaceShortMemoryItem> _shortMemoryItems =
      {};
  int _nextShortMemoryCardId = 0;
  int _shortMemoryLoadGeneration = 0;
  bool _isShortMemoryDeleting = false;

  Mem0MemorySnapshot _mem0Snapshot = Mem0MemorySnapshot.unconfigured();
  bool _isMem0Loading = false;
  bool _isMem0Mutating = false;
  static const int _localMemoryTab = 0;
  static const int _cloudMemoryTab = 1;
  int _currentMemoryTab = _localMemoryTab;
  late PageController _memoryPageController;

  void _safeSetState(void Function() fn) {
    if (!mounted) {
      return;
    }
    setState(fn);
  }

  // ignore: unused_element
  void _onTagSelectionChanged(Set<String> next, String triggerId) {
    _safeSetState(() {
      if (next.contains('all')) {
        if (triggerId != 'all' && next.length > 1) {
          next.remove('all');
        } else if (triggerId == 'all') {
          next = {'all'};
        }
      } else if (next.isEmpty) {
        next = {'all'};
      }
      selectedTagIds = next;
    });
  }

  @override
  void initState() {
    super.initState();

    _memoryPageController = PageController(initialPage: _currentMemoryTab);

    _loadData();
  }

  @override
  void dispose() {
    _memoryPageController.dispose();
    super.dispose();
  }

  @override
  void onPageResumed() {
    if (_hasLoadedOnce) {
      // 应用从后台返回前台，静默刷新
      print('MemoryCenterPage resumed - reloading data silently');
      _loadData(silent: true);
    }
  }

  Future<void> refreshData() async {
    print('Refreshing memory center data...');
    await _loadData(forceMem0Refresh: true);
  }

  // 从数据库加载数据
  /// [silent] 是否静默刷新（不显示loading）
  Future<void> _loadData({
    bool silent = false,
    bool forceMem0Refresh = false,
  }) async {
    print('MemoryCenterPage loading data... (silent: $silent)');

    if (!silent) {
      _safeSetState(() {
        _isLoading = true;
      });
    }

    try {
      await _loadShortMemories();
      await _loadMem0Memories(forceRefresh: forceMem0Refresh);
      await _clearLegacyGreetingCache();

      _safeSetState(() {
        if (!silent) {
          _isLoading = false;
        }
        selectedTagIds = localMemoryTags.isNotEmpty
            ? {localMemoryTags[0].id}
            : {};
      });
      _hasLoadedOnce = true;
    } catch (e) {
      print('Error loading data: $e');
      if (!silent) {
        _safeSetState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _loadMem0Memories({bool forceRefresh = false}) async {
    if (_isMem0Loading) {
      return;
    }

    final shouldShowLoading = !_mem0Snapshot.hasData || forceRefresh;
    if (shouldShowLoading) {
      _safeSetState(() {
        _isMem0Loading = true;
      });
    }

    try {
      final snapshot = await Mem0MemoryService.getMemories(
        forceRefresh: forceRefresh,
      );
      _safeSetState(() {
        _mem0Snapshot = snapshot;
      });
    } catch (e) {
      _safeSetState(() {
        _mem0Snapshot = Mem0MemorySnapshot(
          configured: true,
          errorMessage: 'Long-term memory load failed: $e',
        );
      });
    } finally {
      _safeSetState(() {
        _isMem0Loading = false;
      });
    }
  }

  Future<void> _clearLegacyGreetingCache() async {
    await StorageService.remove(kMemorySuggestionKey);
    await StorageService.remove(kMemorySuggestionTopThreeIdsKey);
  }

  Future<void> _loadShortMemories() async {
    final generation = ++_shortMemoryLoadGeneration;
    try {
      final items =
          await workspace_memory.WorkspaceMemoryService.getShortMemories();
      if (!mounted || generation != _shortMemoryLoadGeneration) return;
      final entries = <int, workspace_memory.WorkspaceShortMemoryItem>{};
      final cards = items.map((item) {
        final cardId = ++_nextShortMemoryCardId;
        entries[cardId] = item;
        final text = _normalizeShortMemoryText(item.content);
        final isTruncated = text.length > 26;
        final title = isTruncated ? '${text.substring(0, 26)}...' : text;
        final timestamp = item.timestampMillis > 0
            ? item.timestampMillis
            : DateTime.now().millisecondsSinceEpoch;
        return MemoryCardModel(
          id: cardId,
          title: title,
          description: isTruncated ? text : null,
          createdAt: timestamp,
          updatedAt: timestamp,
          appName: context.l10n.memoryShortTermTitle,
          appSvgPath: 'assets/memory/memory_context_icon.svg',
          tags: const [],
        );
      }).toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

      _safeSetState(() {
        localMemoryCards = cards;
        _shortMemoryItems
          ..clear()
          ..addAll(entries);
        _selectedCardIds.clear();
        localMemoryTags = [
          AppTag(
            id: 'all',
            label: context.trLegacy('全部'),
            count: 0,
            svgPath: 'assets/common/all_icon.svg',
            iconBgColor: Colors.black,
            iconColor: Colors.white,
          ),
        ];
        selectedTagIds = {'all'};
      });
    } catch (e) {
      print('Error loading short memories: $e');
    }
  }

  String _normalizeShortMemoryText(String raw) {
    final text = raw.trim();
    if (LegacyTextLocalizer.isEnglish) {
      return text;
    }
    final quickLogPrefix = RegExp(r'^Quick log[:：]?\s*');
    if (quickLogPrefix.hasMatch(text)) {
      final content = text.replaceFirst(quickLogPrefix, '');
      return content.isEmpty ? '日志速记' : '日志速记：$content';
    }
    return text;
  }

  void _enterSelectionMode(MemoryCardModel vm) async {
    // 进入选择模式，选中当前卡片
    _safeSetState(() {
      _isSelectionMode = true;
      _selectedCardIds.add(vm.id);
    });
  }

  // 切换卡片选中状态
  void _toggleCardSelection(int cardId) {
    _safeSetState(() {
      if (_selectedCardIds.contains(cardId)) {
        _selectedCardIds.remove(cardId);
      } else {
        _selectedCardIds.add(cardId);
      }
    });
  }

  // 退出选择模式
  void _exitSelectionMode() {
    _safeSetState(() {
      _isSelectionMode = false;
      _selectedCardIds.clear();
    });
  }

  // 全选/全不选
  void _toggleSelectAll(List<MemoryCardModel> cards) {
    _safeSetState(() {
      if (_selectedCardIds.length == cards.length) {
        // 已全选，取消全选
        _selectedCardIds.clear();
      } else {
        // 未全选，全选
        _selectedCardIds = cards.map((c) => c.id).toSet();
      }
    });
  }

  Future<void> _batchDeleteSelectedCards() async {
    if (_selectedCardIds.isEmpty) return;
    if (await _deleteShortMemories(_selectedCardIds.toList()) && mounted) {
      _exitSelectionMode();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    // 若selectedId对应tag为空，则显示全部
    // 清理不存在的 tag 选择
    selectedTagIds = selectedTagIds
        .where((id) => localMemoryTags.any((t) => t.id == id))
        .toSet();

    final filteredCards = localMemoryCards;
    final hasMem0Section = _mem0Snapshot.shouldShowSection || _isMem0Loading;

    return Scaffold(
      backgroundColor: palette.pageBackground,
      appBar: _isSelectionMode
          ? _buildSelectionAppBar(filteredCards)
          : CommonAppBar(title: context.l10n.memoryCenterTitle, primary: true),
      body: Stack(
        children: [
          // 主内容区域
          Positioned.fill(
            child: Opacity(
              opacity: _isBlurred ? 0.4 : 1,
              child: Stack(
                children: [
                  // Positioned(
                  //   top: 0,
                  //   left: 0,
                  //   right: 0,
                  //   height: 344,
                  //   child: Image.asset(
                  //     'assets/memory/bg.png',
                  //     alignment: Alignment.center,
                  //     height: 344,
                  //     width: double.infinity,
                  //     fit: BoxFit.cover,
                  //   ),
                  // ),
                  SafeArea(
                    top: false,
                    child: OmniContentWidth(
                      key: const ValueKey('memory-content-column'),
                      child: Column(
                        children: [
                          // 主内容
                          Expanded(
                            child: _isLoading
                                ? _buildLoadingIndicator()
                                : localMemoryCards.isEmpty && !hasMem0Section
                                ? _buildEmptyState()
                                : _buildContent(filteredCards),
                          ),
                          // 选择模式下的底部删除按钮栏
                          SelectionBottomBar(
                            isActive: _isSelectionMode,
                            onDeletePressed: _selectedCardIds.isNotEmpty
                                ? _batchDeleteSelectedCards
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 模糊时的半透明遮罩层
          if (_isBlurred)
            Positioned.fill(
              child: GestureDetector(
                onTap: () {
                  // 点击遮罩层取消模糊
                  Navigator.of(context).pop();
                },
                child: Container(color: palette.overlayScrim),
              ),
            ),
          // 被长按的卡片（不模糊，显示在遮罩层上方）
          if (_isBlurred &&
              _longPressedCard != null &&
              _longPressedCardRect != null)
            Positioned(
              left: _longPressedCardRect!.left,
              top: _longPressedCardRect!.top,
              width: _longPressedCardRect!.width,
              child: IgnorePointer(
                child: MemoryCard(
                  title: _longPressedCard!.title,
                  description: _longPressedCard!.description,
                  time: _longPressedCardTime ?? '',
                  isFavorite: _longPressedCard!.isFavorite,
                  imagePath: _longPressedCard!.imagePath,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMemoryGreeting() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          context.l10n.memoryGreeting,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            height: 1.5,
            color: context.omniPalette.textPrimary,
          ),
        ),
      ),
    );
  }

  // 选择模式下的 AppBar
  PreferredSizeWidget _buildSelectionAppBar(
    List<MemoryCardModel> filteredCards,
  ) {
    final palette = context.omniPalette;
    final isAllSelected =
        _selectedCardIds.length == filteredCards.length &&
        filteredCards.isNotEmpty;
    return CommonAppBar(
      primary: true,
      title: context.l10n.memorySelectedCount(_selectedCardIds.length),
      titleStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: palette.textPrimary,
        fontFamily: 'SF Pro',
      ),
      leadingWidth: 64,
      leading: TextButton(
        onPressed: _exitSelectionMode,
        child: Text(
          context.trLegacy('取消'),
          style: TextStyle(
            color: palette.accentPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w400,
          ),
        ),
      ),
      actions: [
        SizedBox(
          width: 72,
          child: TextButton(
            onPressed: () => _toggleSelectAll(filteredCards),
            child: Text(
              isAllSelected
                  ? context.l10n.memoryDeselectAll
                  : context.trLegacy('全选'),
              style: TextStyle(
                color: palette.accentPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _switchMemoryTab(int tabIndex) {
    if (_isSelectionMode || _currentMemoryTab == tabIndex) {
      return;
    }
    _safeSetState(() {
      _currentMemoryTab = tabIndex;
    });
    _memoryPageController.animateToPage(
      tabIndex,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _buildMemoryTabSwitcher() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: OmniSegmentedSlider<int>(
      value: _currentMemoryTab,
      keyPrefix: 'memory-view',
      options: [
        OmniSegmentedOption(
          value: _localMemoryTab,
          label: LegacyTextLocalizer.localize('短期记忆'),
        ),
        OmniSegmentedOption(
          value: _cloudMemoryTab,
          label: LegacyTextLocalizer.localize('长期记忆'),
        ),
      ],
      onChanged: _isSelectionMode ? null : _switchMemoryTab,
    ),
  );

  Widget _buildLocalMemoryPage(
    List<MemoryCardModel> filteredCards,
    bool hasLocalMemories,
  ) {
    return MemoryCardList(
      cards: filteredCards,
      header: Column(
        children: [
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
            child: Text(
              context.l10n.memoryShortRetention,
              style: TextStyle(color: context.omniPalette.textSecondary),
            ),
          ),
          if (hasLocalMemories)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
              child: Row(
                children: [
                  Text(
                    LegacyTextLocalizer.localize('短期记忆'),
                    style: TextStyle(
                      color: context.omniPalette.textPrimary,
                      fontSize: 15,
                      fontWeight: AppTextStyles.fontWeightSemiBold,
                      height: AppTextStyles.lineHeightH2,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${filteredCards.length}',
                    style: TextStyle(
                      color: context.omniPalette.textSecondary,
                      fontSize: AppTextStyles.fontSizeSmall,
                      height: AppTextStyles.lineHeightH2,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      emptyState: _buildLocalMemoryPlaceholder(),
      onRefresh: () => _loadData(silent: true, forceMem0Refresh: true),
      onEdit: _editShortMemoryUnsupported,
      onDelete: (id) => _deleteShortMemories([id]),
      isSelectionMode: _isSelectionMode,
      selectedCardIds: _selectedCardIds,
      onToggleSelection: _toggleCardSelection,
      onLongPress: _enterSelectionMode,
    );
  }

  Widget _buildCloudMemoryPage(bool hasMem0Section) {
    if (!hasMem0Section) {
      return RefreshIndicator(
        onRefresh: () => _loadMem0Memories(forceRefresh: true),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
            child: _buildCloudMemoryPlaceholder(),
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadMem0Memories(forceRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Mem0MemorySection(
              isLoading: _isMem0Loading,
              isMutating: _isMem0Mutating,
              snapshot: _mem0Snapshot,
              onRefresh: () => _loadMem0Memories(forceRefresh: true),
              onAddTap: _createMem0Memory,
              onMemoryTap: _showMem0MemoryDetail,
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(List<MemoryCardModel> filteredCards) {
    final hasLocalMemories = localMemoryCards.isNotEmpty;
    final hasMem0Section = _mem0Snapshot.shouldShowSection || _isMem0Loading;

    return Column(
      children: [
        Opacity(
          opacity: _isSelectionMode ? 0.4 : 1,
          child: Container(
            width: double.infinity,
            color: context.omniPalette.pageBackground,
            child: Column(
              children: [
                const SizedBox(height: 12),
                _buildMemoryGreeting(),
                const SizedBox(height: 12),
                _buildMemoryTabSwitcher(),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
        Expanded(
          child: ClipRect(
            child: PageView(
              controller: _memoryPageController,
              physics: _isSelectionMode
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              onPageChanged: (index) {
                _safeSetState(() {
                  _currentMemoryTab = index;
                });
              },
              children: [
                _buildLocalMemoryPage(filteredCards, hasLocalMemories),
                _buildCloudMemoryPage(hasMem0Section),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCloudMemoryPlaceholder() {
    final palette = context.omniPalette;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: palette.surfacePrimary,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: palette.shadowColor.withValues(
              alpha: context.isDarkTheme ? 0.30 : 0.08,
            ),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.memoryNoLongTerm,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 15,
              fontWeight: AppTextStyles.fontWeightMedium,
            ),
          ),
          SizedBox(height: 6),
          Text(
            context.l10n.memoryNoLongTermDesc,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: AppTextStyles.fontSizeSmall,
              height: AppTextStyles.lineHeightH2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalMemoryPlaceholder() {
    final palette = context.omniPalette;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: palette.surfacePrimary,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: palette.shadowColor.withValues(
              alpha: context.isDarkTheme ? 0.30 : 0.08,
            ),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.memoryNoShortTerm,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 15,
              fontWeight: AppTextStyles.fontWeightMedium,
            ),
          ),
          SizedBox(height: 6),
          Text(
            context.l10n.memoryNoShortTermDesc,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: AppTextStyles.fontSizeSmall,
              height: AppTextStyles.lineHeightH2,
            ),
          ),
        ],
      ),
    );
  }

  // ignore: unused_element
  Widget _buildLocalFilterEmptyState() {
    final palette = context.omniPalette;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: palette.surfacePrimary,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: palette.shadowColor.withValues(
              alpha: context.isDarkTheme ? 0.30 : 0.08,
            ),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.memoryFilteredNoShortTerm,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 15,
              fontWeight: AppTextStyles.fontWeightMedium,
            ),
          ),
          SizedBox(height: 6),
          Text(
            context.l10n.memoryFilteredNoShortTermDesc,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: AppTextStyles.fontSizeSmall,
              height: AppTextStyles.lineHeightH2,
            ),
          ),
        ],
      ),
    );
  }

  void _showMem0MemoryDetail(Mem0MemoryItem item) {
    showOmniGlassBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        final palette = context.omniPalette;
        final metadataEntries = item.metadata.entries
            .where((entry) => entry.key != 'categories')
            .where((entry) => entry.value != null)
            .toList();

        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.78,
          ),
          child: OmniGlassSheet(
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color: palette.borderStrong,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            LegacyTextLocalizer.localize('长期记忆'),
                            style: TextStyle(
                              color: palette.accentPrimary,
                              fontSize: AppTextStyles.fontSizeSmall,
                              fontWeight: AppTextStyles.fontWeightMedium,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            item.memory,
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: AppTextStyles.fontSizeH3,
                              fontWeight: AppTextStyles.fontWeightSemiBold,
                              height: AppTextStyles.lineHeightH2,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _isMem0Mutating
                                    ? null
                                    : () async {
                                        Navigator.of(context).pop();
                                        await Future<void>.delayed(
                                          const Duration(milliseconds: 120),
                                        );
                                        await _editMem0Memory(item);
                                      },
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: palette.accentPrimary,
                                  side: BorderSide(color: palette.borderStrong),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                ),
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: Text(context.l10n.memoryEditTitle),
                              ),
                              TextButton.icon(
                                onPressed: _isMem0Mutating
                                    ? null
                                    : () async {
                                        Navigator.of(context).pop();
                                        await Future<void>.delayed(
                                          const Duration(milliseconds: 120),
                                        );
                                        await _deleteMem0Memory(item);
                                      },
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.alertRed,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 8,
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 16,
                                ),
                                label: Text(context.trLegacy('删除')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          if (item.categories.isNotEmpty)
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: item.categories
                                  .map(_buildMem0DetailPill)
                                  .toList(),
                            ),
                          if (item.categories.isNotEmpty)
                            const SizedBox(height: 18),
                          _buildMem0DetailRow(
                            context.l10n.memoryIdLabel,
                            item.id,
                          ),
                          if ((item.userId ?? '').isNotEmpty)
                            _buildMem0DetailRow(
                              context.l10n.skillUser,
                              item.userId!,
                            ),
                          if ((item.agentId ?? '').isNotEmpty)
                            _buildMem0DetailRow('Agent', item.agentId!),
                          if (item.score != null)
                            _buildMem0DetailRow(
                              context.l10n.memoryMatchScore,
                              '${(item.score! * 100).round()}%',
                            ),
                          if (metadataEntries.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            Text(
                              context.l10n.memoryAdditionalInfo,
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 15,
                                fontWeight: AppTextStyles.fontWeightSemiBold,
                              ),
                            ),
                            const SizedBox(height: 10),
                            ...metadataEntries.map((entry) {
                              final value =
                                  entry.value is List || entry.value is Map
                                  ? entry.value.toString()
                                  : '${entry.value}';
                              return _buildMem0DetailRow(entry.key, value);
                            }),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildMem0DetailPill(String label) {
    final palette = context.omniPalette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: palette.segmentThumb.withValues(
          alpha: context.isDarkTheme ? 0.72 : 0.9,
        ),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: palette.accentPrimary,
          fontSize: AppTextStyles.fontSizeSmall,
          fontWeight: AppTextStyles.fontWeightMedium,
        ),
      ),
    );
  }

  Future<Mem0MemoryEditorResult?> _showMem0MemoryEditor({
    Mem0MemoryItem? initialItem,
  }) async {
    return showOmniGlassBottomSheet<Mem0MemoryEditorResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Mem0MemoryEditorSheet(
          title: initialItem == null
              ? context.l10n.memoryAddLongTerm
              : context.l10n.memoryEditLongTerm,
          submitLabel: initialItem == null
              ? context.l10n.memorySaveToLongTerm
              : context.l10n.memorySaveChanges,
          initialMemory: initialItem?.memory,
          initialCategories: initialItem?.categories ?? const [],
        );
      },
    );
  }

  Future<void> _createMem0Memory() async {
    if (_isMem0Mutating) {
      return;
    }
    final result = await _showMem0MemoryEditor();
    if (result == null) {
      return;
    }
    await _runMem0Mutation(
      action: () async {
        await Mem0MemoryService.createMemory(
          memory: result.memory,
          categories: result.categories,
        );
      },
      successMessage: context.l10n.memoryLongTermAdded,
    );
  }

  Future<void> _editMem0Memory(Mem0MemoryItem item) async {
    if (_isMem0Mutating) {
      return;
    }
    final result = await _showMem0MemoryEditor(initialItem: item);
    if (result == null) {
      return;
    }
    await _runMem0Mutation(
      action: () async {
        await Mem0MemoryService.updateMemory(
          memoryId: item.id,
          memory: result.memory,
          categories: result.categories,
        );
      },
      successMessage: context.l10n.memorySaveChanges,
    );
  }

  Future<void> _deleteMem0Memory(Mem0MemoryItem item) async {
    if (_isMem0Mutating) {
      return;
    }
    final confirmed = await AppDialog.confirm(
      context,
      title: context.l10n.memoryDeleteLongTermConfirm,
      content:
          '${context.l10n.memoryDeleteWarning}:\n${_clipMem0Memory(item.memory)}',
      confirmText: context.trLegacy('删除'),
      confirmButtonColor: AppColors.alertRed,
    );
    if (confirmed != true) {
      return;
    }
    await _runMem0Mutation(
      action: () async {
        await Mem0MemoryService.deleteMemory(memoryId: item.id);
      },
      successMessage: context.l10n.memoryLongTermDeleted,
    );
  }

  Future<void> _runMem0Mutation({
    required Future<void> Function() action,
    required String successMessage,
  }) async {
    _safeSetState(() {
      _isMem0Mutating = true;
    });
    try {
      await action();
      await _loadMem0Memories(forceRefresh: true);
      showToast(successMessage, type: ToastType.success);
    } catch (e) {
      showToast(
        context.l10n.memoryLongTermFailed(
          e.toString().replaceFirst('Exception: ', ''),
        ),
        type: ToastType.error,
      );
    } finally {
      _safeSetState(() {
        _isMem0Mutating = false;
      });
    }
  }

  void _editShortMemoryUnsupported(String cardTitle, int cardId) {
    showToast(context.l10n.memoryEditDisabled, type: ToastType.warning);
  }

  Future<bool> _deleteShortMemories(List<int> cardIds) async {
    if (_isShortMemoryDeleting || cardIds.isEmpty) return false;
    final items = cardIds.map((id) => _shortMemoryItems[id]).toList();
    if (items.any((item) => item == null)) {
      await _loadShortMemories();
      if (!mounted) return false;
      showToast(context.l10n.memoryShortDeleteFailed, type: ToastType.warning);
      return false;
    }
    _isShortMemoryDeleting = true;
    try {
      final confirmed = await AppDialog.confirm(
        context,
        title: context.l10n.memoryShortDeleteConfirm,
        content:
            '${context.l10n.memoryShortDeleteScope}\n\n${items.length == 1 ? _clipMem0Memory(items.single!.content, maxLength: 120) : context.l10n.memorySelectedCount(items.length)}',
        confirmText: context.trLegacy('删除'),
        confirmButtonColor: AppColors.alertRed,
      );
      if (confirmed != true || !mounted) return false;
      final count =
          await workspace_memory.WorkspaceMemoryService.deleteShortMemories(
            items.cast<workspace_memory.WorkspaceShortMemoryItem>(),
          );
      await _loadShortMemories();
      if (!mounted) return false;
      if (count != items.length) throw StateError('Incomplete deletion');
      showToast(context.l10n.memoryShortDeleted, type: ToastType.success);
      return true;
    } catch (_) {
      await _loadShortMemories();
      if (mounted) {
        showToast(context.l10n.memoryShortDeleteFailed, type: ToastType.error);
      }
      return false;
    } finally {
      _isShortMemoryDeleting = false;
    }
  }

  String _clipMem0Memory(String memory, {int maxLength = 36}) {
    final text = memory.trim();
    if (text.length <= maxLength) {
      return text;
    }
    return '${text.substring(0, maxLength)}...';
  }

  Widget _buildMem0DetailRow(String label, String value) {
    final palette = context.omniPalette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: AppTextStyles.fontSizeSmall,
                height: AppTextStyles.lineHeightH2,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 15,
                height: AppTextStyles.lineHeightH2,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SvgPicture.asset(
            'assets/common/empty_record.svg',
            fit: BoxFit.contain,
            errorBuilder: (ctx, err, stack) => Icon(
              Icons.favorite_border,
              size: 72,
              color: Colors.grey.shade400,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.l10n.memoryNoMemories,
            style: TextStyle(
              fontSize: AppTextStyles.fontSizeH3,
              fontWeight: AppTextStyles.fontWeightMedium,
              color: context.omniPalette.textPrimary,
              height: AppTextStyles.lineHeightH1,
              letterSpacing: AppTextStyles.letterSpacingWide,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            context.l10n.memoryNoMemoriesDesc,
            style: TextStyle(
              fontSize: 15,
              fontWeight: AppTextStyles.fontWeightRegular,
              color: context.omniPalette.textSecondary,
              height: AppTextStyles.lineHeightH3,
              letterSpacing: AppTextStyles.letterSpacingWide,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingIndicator() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24.0),
        child: SizedBox(
          width: 32,
          height: 32,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      ),
    );
  }
}
