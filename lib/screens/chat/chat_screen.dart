import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/services/api_service.dart';
import '../../core/services/clipboard_service.dart';
import '../../core/services/native_ssh_service.dart';
import '../../core/services/pdf_export_service.dart';
import '../../core/services/remote_file_download_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/attachment_hover_preview.dart';
import '../../core/widgets/tadu_dialog.dart';
import '../../core/widgets/chat_avatar.dart';
import 'widgets/model_picker_dialog.dart';
import 'widgets/remote_files_browser_dialog.dart';
import 'widgets/work_schedule_dialog.dart';
import '../../models/attachment_item.dart';
import '../../models/chat_message.dart';
import '../../models/chat_session.dart';
import '../../models/server_model.dart';
import '../../providers/chat_provider.dart';
import '../../providers/gateway_provider.dart';
import '../../providers/server_provider.dart';
import '../terminal/terminal_screen.dart';

class ChatScreen extends StatefulWidget {
  final VoidCallback? onNavigateToServers;
  final VoidCallback? onOpenSessionsDrawer;
  final bool embedTerminalPanel;

  const ChatScreen({
    super.key,
    this.onNavigateToServers,
    this.onOpenSessionsDrawer,
    this.embedTerminalPanel = true,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final ApiService _apiService = ApiService();
  ApiService get _api => _apiService;
  final TextEditingController _textController = TextEditingController();
  final ScrollController _promptInputScrollController = ScrollController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _inputFocusNode = FocusNode();
  final List<AttachmentItem> _attachedFiles = [];
  double? _promptTextareaHeight;
  bool _isResizingPrompt = false;

  // Prompt history navigation state
  int _promptHistoryIndex = -1;
  String _draftPrompt = '';

  // Terminal split side panel visibility
  bool _showTerminalPanel = true;
  double _lastTerminalPanelWidth = 520.0;
  double _lastTerminalPanelHeight = 600.0;

  /// Dieu khien TerminalScreen trong panel chat: mo tab moi tai Scope
  /// "chay ngay" se mo tab terminal moi va thi hanh lenh tai Scope hoi thoai.
  final GlobalKey<TerminalScreenState> _terminalPanelKey = GlobalKey<TerminalScreenState>();

  // Doc viewer split side panel visibility
  bool _showDocViewerPanel = false;
  String? _selectedViewerDocPath;

  // Công việc từ Lịch làm việc đang được chọn giải quyết trong khung chat
  List<ScheduleTask> _activeScheduleTasks = [];
  int _pendingScheduleTaskCount = 0;

  // Inline slash autocomplete state
  List<String> _inlineDirSuggestions = [];
  bool _isInlineDirLoading = false;
  String _currentSlashWord = '';
  int _inlineActiveIndex = 0;
  Timer? _dirDebounceTimer;

  String? _lastSessionId;
  bool _isLoadingOlder = false;
  bool _wasGenerating = false;
  final Map<String, GlobalKey> _messageKeys = {};
  String? _highlightedMessageKey;
  Timer? _highlightTimer;
  Timer? _stickyScrollThrottleTimer;
  ChatMessageModel? _stickyUserQuestion;
  final Set<String> _expandedMessageKeys = {};
  bool _showAllTools = false;

  static final MarkdownStyleSheet _sharedMarkdownStyle = MarkdownStyleSheet(
    p: const TextStyle(fontSize: 13.5, color: AppColors.textWhite, height: 1.55),
    pPadding: const EdgeInsets.only(bottom: 6),
    strong: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.textWhite),
    em: const TextStyle(fontStyle: FontStyle.italic, color: AppColors.textBody),
    h1: const TextStyle(fontSize: 15.0, fontWeight: FontWeight.bold, color: AppColors.textWhite, height: 1.35),
    h1Padding: const EdgeInsets.only(top: 10, bottom: 5),
    h2: const TextStyle(fontSize: 14.0, fontWeight: FontWeight.bold, color: AppColors.textWhite, height: 1.35),
    h2Padding: const EdgeInsets.only(top: 9, bottom: 4),
    h3: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: AppColors.primaryLight, height: 1.3),
    h3Padding: const EdgeInsets.only(top: 7, bottom: 4),
    h4: const TextStyle(fontSize: 13.0, fontWeight: FontWeight.w600, color: AppColors.textWhite, height: 1.3),
    h4Padding: const EdgeInsets.only(top: 6, bottom: 3),
    h5: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.textWhite, height: 1.3),
    h5Padding: const EdgeInsets.only(top: 4, bottom: 2),
    h6: const TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600, color: AppColors.textMuted, height: 1.3),
    h6Padding: const EdgeInsets.only(top: 4, bottom: 2),
    blockSpacing: 6.0,
    listBullet: const TextStyle(fontSize: 10.0, color: AppColors.textMuted),
    listBulletPadding: const EdgeInsets.only(right: 8, top: 4),
    listIndent: 16.0,
    code: const TextStyle(
      fontFamily: 'monospace',
      backgroundColor: AppColors.codeBg,
      color: AppColors.terminalGreen,
      fontSize: 12,
    ),
    codeblockPadding: EdgeInsets.zero,
    codeblockDecoration: const BoxDecoration(),
    blockquote: const TextStyle(fontSize: 13, color: AppColors.textBody, fontStyle: FontStyle.italic),
    blockquotePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    blockquoteDecoration: BoxDecoration(
      color: AppColors.inputBg,
      borderRadius: BorderRadius.circular(4),
      border: const Border(
        left: BorderSide(color: AppColors.primaryLight, width: 3),
      ),
    ),
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: AppColors.borderDark, width: 1)),
    ),
    tableBorder: TableBorder.all(
      color: AppColors.borderDark,
      width: 1.0,
      borderRadius: BorderRadius.circular(4),
    ),
    tableHead: const TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.bold,
      color: AppColors.textWhite,
    ),
    tableBody: const TextStyle(
      fontSize: 12,
      color: AppColors.textBody,
    ),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    tableCellsDecoration: const BoxDecoration(
      color: AppColors.inputBg,
    ),
  );

  String _getMessageKey(ChatMessageModel msg, [int? index]) {
    if (msg.id != null) return 'msg_id_${msg.id}';
    return 'msg_${msg.createdAt.millisecondsSinceEpoch}_${msg.role}';
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _textController.addListener(_onTextChanged);
    _inputFocusNode.onKeyEvent = _handleInputKeyEvent;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chat = context.read<ChatProvider>();
      final server = context.read<ServerProvider>();
      server.loadServers().then((_) {
        chat.loadSessions().then((_) {
          if (chat.currentSession != null) {
            chat.selectSession(chat.currentSession!).then((_) {
              server.selectServerByTarget(chat.currentSession!.targetServer);
              _safeScrollToBottom(instant: true);
            });
          } else if (chat.sessions.isNotEmpty) {
            chat.selectSession(chat.sessions.first).then((_) {
              server.selectServerByTarget(chat.sessions.first.targetServer);
              _safeScrollToBottom(instant: true);
            });
          }
        });
      });
    });
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _dirDebounceTimer?.cancel();
    _stickyScrollThrottleTimer?.cancel();
    _messageKeys.clear();
    _textController.removeListener(_onTextChanged);
    _scrollController.removeListener(_onScroll);
    _inputFocusNode.dispose();
    _textController.dispose();
    _promptInputScrollController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool _isPastingImage = false;
  DateTime _lastPasteTime = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _checkAndPasteClipboardImage({bool manualTrigger = false}) async {
    final now = DateTime.now();
    if (_isPastingImage || now.difference(_lastPasteTime).inMilliseconds < 800) {
      return;
    }
    _isPastingImage = true;
    _lastPasteTime = now;
    try {
      final img = await ClipboardService.getClipboardImage();
      if (img != null && mounted) {
        // Prevent duplicate addition if already attached
        final isDuplicate = _attachedFiles.any((a) =>
            a.name == img.name ||
            (a.rawBytes != null &&
                img.rawBytes != null &&
                listEquals(a.rawBytes, img.rawBytes)));
        if (!isDuplicate) {
          final targetIdx = _attachedFiles.length;
          setState(() {
            _attachedFiles.add(img);
          });
          AppToast.success(context, 'Đã đính kèm ảnh chụp màn hình (${img.name})');
          _uploadAttachment(targetIdx);
        } else {
          AppToast.info(context, 'Ảnh chụp màn hình này đã có trong danh sách đính kèm');
        }
      } else if (mounted && manualTrigger) {
        AppToast.warning(context, 'Không tìm thấy ảnh chụp màn hình trong Clipboard (hãy chụp hoặc copy ảnh trước)');
      }
    } finally {
      _isPastingImage = false;
    }
  }

  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final isCtrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
      if (isCtrl && event.logicalKey == LogicalKeyboardKey.keyV) {
        _checkAndPasteClipboardImage();
      }
    }
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      if (_inlineDirSuggestions.isNotEmpty) {
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          setState(() {
            _inlineActiveIndex = (_inlineActiveIndex + 1) % _inlineDirSuggestions.length;
          });
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          setState(() {
            _inlineActiveIndex = (_inlineActiveIndex - 1 + _inlineDirSuggestions.length) % _inlineDirSuggestions.length;
          });
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          if (_inlineActiveIndex >= 0 && _inlineActiveIndex < _inlineDirSuggestions.length) {
            final selectedDir = _inlineDirSuggestions[_inlineActiveIndex];
            _applyInlineDirAsScope(selectedDir);
            return KeyEventResult.handled;
          }
        } else if (event.logicalKey == LogicalKeyboardKey.tab) {
          if (_inlineActiveIndex >= 0 && _inlineActiveIndex < _inlineDirSuggestions.length) {
            final selectedDir = _inlineDirSuggestions[_inlineActiveIndex];
            _insertInlineDirIntoText(selectedDir);
            return KeyEventResult.handled;
          }
        } else if (event.logicalKey == LogicalKeyboardKey.escape) {
          setState(() {
            _inlineDirSuggestions.clear();
            _currentSlashWord = '';
          });
          return KeyEventResult.handled;
        }
      } else {
        // Lấy danh sách lịch sử câu hỏi của session hiện tại từ provider
        final chat = context.read<ChatProvider>();
        final currentMessages = chat.messages;
        final history = <String>[];
        for (final m in currentMessages) {
          if (m.role == 'user' && m.content.trim().isNotEmpty) {
            final trimmed = m.content.trim();
            if (history.isEmpty || history.last != trimmed) {
              history.add(trimmed);
            }
          }
        }

        if (history.isNotEmpty) {
          if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
            final selection = _textController.selection;
            final isCursorAtStart = selection.baseOffset <= 0 || _textController.text.isEmpty || !_textController.text.contains('\n');
            if (isCursorAtStart || _promptHistoryIndex != -1) {
              if (_promptHistoryIndex == -1) {
                _draftPrompt = _textController.text;
                _promptHistoryIndex = history.length - 1;
              } else if (_promptHistoryIndex > 0) {
                _promptHistoryIndex--;
              }

              final targetText = history[_promptHistoryIndex];
              _textController.value = TextEditingValue(
                text: targetText,
                selection: TextSelection.collapsed(offset: targetText.length),
              );
              return KeyEventResult.handled;
            }
          } else if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
            if (_promptHistoryIndex != -1) {
              if (_promptHistoryIndex < history.length - 1) {
                _promptHistoryIndex++;
                final targetText = history[_promptHistoryIndex];
                _textController.value = TextEditingValue(
                  text: targetText,
                  selection: TextSelection.collapsed(offset: targetText.length),
                );
              } else {
                _promptHistoryIndex = -1;
                _textController.value = TextEditingValue(
                  text: _draftPrompt,
                  selection: TextSelection.collapsed(offset: _draftPrompt.length),
                );
              }
              return KeyEventResult.handled;
            }
          }
        }
      }
    }
    return KeyEventResult.ignored;
  }

  void _onTextChanged() {
    final text = _textController.text;
    final selection = _textController.selection;
    if (selection.baseOffset < 0 || text.length > 50000) {
      if (_inlineDirSuggestions.isNotEmpty || _isInlineDirLoading) {
        _dirDebounceTimer?.cancel();
        setState(() {
          _inlineDirSuggestions.clear();
          _isInlineDirLoading = false;
          _currentSlashWord = '';
        });
      }
      return;
    }

    final cursor = selection.baseOffset.clamp(0, text.length);
    // Chỉ kiểm tra tối đa 200 ký tự trước con trỏ để tránh lag regex khi text dài
    final startIdx = (cursor - 200).clamp(0, cursor);
    final textNearCursor = text.substring(startIdx, cursor);
    final match = RegExp(r'(?:^|\s)(/[^\s]*)$').firstMatch(textNearCursor);

    if (match != null) {
      final word = match.group(1) ?? '/';
      _currentSlashWord = word;
      _dirDebounceTimer?.cancel();
      _dirDebounceTimer = Timer(const Duration(milliseconds: 180), () async {
        if (!mounted) return;
        setState(() => _isInlineDirLoading = true);
        final dirs = await _apiService.listDirectories(prefix: word);
        if (mounted && _currentSlashWord == word) {
          setState(() {
            _inlineDirSuggestions = dirs;
            _inlineActiveIndex = 0;
            _isInlineDirLoading = false;
          });
        }
      });
    } else {
      if (_inlineDirSuggestions.isNotEmpty || _isInlineDirLoading) {
        _dirDebounceTimer?.cancel();
        setState(() {
          _inlineDirSuggestions.clear();
          _inlineActiveIndex = 0;
          _isInlineDirLoading = false;
          _currentSlashWord = '';
        });
      }
    }
  }

  void _applyInlineDirAsScope(String dir) {
    context.read<ChatProvider>().setScopeForCurrentSession(dir);
    final text = _textController.text;
    final idx = text.lastIndexOf(_currentSlashWord);
    if (idx != -1) {
      _textController.text = (text.substring(0, idx) + text.substring(idx + _currentSlashWord.length)).trim();
    }
    setState(() {
      _inlineDirSuggestions.clear();
      _currentSlashWord = '';
    });
    AppToast.success(context, 'Đã gán Scope cho cuộc hội thoại này: $dir');
  }

  void _insertInlineDirIntoText(String dir) {
    final text = _textController.text;
    final idx = text.lastIndexOf(_currentSlashWord);
    if (idx != -1) {
      final newText = '${text.substring(0, idx)}$dir ${text.substring(idx + _currentSlashWord.length)}';
      _textController.text = newText;
      _textController.selection = TextSelection.fromPosition(TextPosition(offset: idx + dir.length + 1));
    }
    setState(() {
      _inlineDirSuggestions.clear();
      _currentSlashWord = '';
    });
  }

  Future<void> _handleLoadMore(ChatProvider chat) async {
    if (_isLoadingOlder || !chat.hasMoreMessages || chat.isLoadingMore || chat.isLoading) return;
    _isLoadingOlder = true;
    try {
      await chat.loadMoreMessages();
    } finally {
      _isLoadingOlder = false;
    }
  }

  void _updateStickyQuestion() {
    if (!_scrollController.hasClients || !mounted) return;
    final chat = context.read<ChatProvider>();
    if (chat.messages.isEmpty) {
      if (_stickyUserQuestion != null) {
        setState(() => _stickyUserQuestion = null);
      }
      return;
    }

    // Nếu đang ở gần cuối (scroll offset <= 30px), người dùng đang nhìn thấy tin nhắn mới nhất
    final currentPixels = _scrollController.position.pixels;
    if (currentPixels <= 30.0) {
      if (_stickyUserQuestion != null) {
        setState(() => _stickyUserQuestion = null);
      }
      return;
    }

    // Duyệt tìm câu hỏi người dùng gần nhất ở vị trí phía trên
    // Chỉ cần kiểm tra tối đa 20 tin nhắn gần nhất để tránh lag danh sách dài
    ChatMessageModel? targetStickyQuestion;
    final checkLimit = chat.messages.length > 20 ? 20 : chat.messages.length;
    for (int i = 0; i < checkLimit; i++) {
      final msg = chat.messages[chat.messages.length - 1 - i];
      if (msg.role == 'user') {
        final keyStr = _getMessageKey(msg, chat.messages.length - 1 - i);
        final gKey = _messageKeys[keyStr];
        if (gKey?.currentContext != null) {
          final renderBox = gKey!.currentContext!.findRenderObject() as RenderBox?;
          if (renderBox != null && renderBox.hasSize) {
            final position = renderBox.localToGlobal(Offset.zero);
            // Header topbar cao 66px. Nếu bubble câu hỏi đã cuộn vượt qua đỉnh màn hình:
            if (position.dy + renderBox.size.height <= 80) {
              targetStickyQuestion = msg;
              break;
            }
          }
        } else {
          // Nếu RenderBox chưa sẵn sàng nhưng scroll đã vượt qua khá nhiều
          if (currentPixels > 100.0 && targetStickyQuestion == null) {
            targetStickyQuestion = msg;
            break;
          }
        }
      }
    }

    // Fallback: nếu scroll sâu mà không tính được vị trí, lấy user message gần nhất trước tin nhắn cuối
    if (targetStickyQuestion == null && currentPixels > 120.0) {
      final fallbackLimit = chat.messages.length > 30 ? chat.messages.length - 30 : 0;
      for (int i = chat.messages.length - 1; i >= fallbackLimit; i--) {
        if (chat.messages[i].role == 'user') {
          targetStickyQuestion = chat.messages[i];
          break;
        }
      }
    }

    if (_stickyUserQuestion?.id != targetStickyQuestion?.id ||
        _stickyUserQuestion?.content != targetStickyQuestion?.content) {
      setState(() {
        _stickyUserQuestion = targetStickyQuestion;
      });
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _isLoadingOlder) return;
    
    // Throttle _updateStickyQuestion để tránh tính toán RenderBox liên tục trên từng pixel scroll
    if (_stickyScrollThrottleTimer == null || !_stickyScrollThrottleTimer!.isActive) {
      _stickyScrollThrottleTimer = Timer(const Duration(milliseconds: 60), () {
        if (mounted) _updateStickyQuestion();
      });
    }

    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 80) {
      final chat = context.read<ChatProvider>();
      if (chat.hasMoreMessages && !chat.isLoadingMore && !chat.isLoading) {
        _handleLoadMore(chat);
      }
    }
  }

  void _scrollToBottom({bool instant = false}) {
    if (!_scrollController.hasClients) return;
    try {
      if (instant) {
        _scrollController.jumpTo(0.0);
      } else {
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
        );
      }
    } catch (_) {}
  }

  void _safeScrollToBottom({bool instant = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollToBottom(instant: instant);
        Future.delayed(const Duration(milliseconds: 60), () {
          if (_scrollController.hasClients) {
            _scrollToBottom(instant: instant);
          }
        });
      }
    });
  }


  Future<void> _pickFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
      );

      if (result != null && result.files.isNotEmpty) {
        final startIdx = _attachedFiles.length;
        for (final f in result.files) {
          AttachmentItem? item;
          if (f.bytes != null) {
            item = AttachmentItem.fromBytes(
              name: f.name,
              bytes: f.bytes!,
              path: f.path,
            );
          } else if (f.path != null) {
            final file = File(f.path!);
            if (file.existsSync()) {
              item = await AttachmentItem.fromFile(file, fileName: f.name);
            }
          }
          if (item != null) {
            _attachedFiles.add(item);
          }
        }
        if (mounted) {
          setState(() {});
          // Trigger background upload to VPS with progress tracking
          for (int i = startIdx; i < _attachedFiles.length; i++) {
            _uploadAttachment(i);
          }
        }
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'Lỗi chọn tệp: $e');
      }
    }
  }

  Future<void> _uploadAttachment(int index) async {
    if (index >= _attachedFiles.length) return;
    final item = _attachedFiles[index];
    if (item.isUploaded || item.isUploading) return;

    setState(() {
      _attachedFiles[index] = item.copyWith(isUploading: true, uploadProgress: 0.01);
    });

    try {
      Uint8List? fileBytes = item.rawBytes;
      if (fileBytes == null && item.path != null) {
        final f = File(item.path!);
        if (f.existsSync()) {
          fileBytes = await f.readAsBytes();
        }
      }

      if (fileBytes == null || fileBytes.isEmpty) {
        if (mounted) {
          final idx = _attachedFiles.indexWhere((x) => x.name == item.name);
          if (idx != -1) {
            setState(() {
              _attachedFiles[idx] = _attachedFiles[idx].copyWith(
                isUploading: false,
                isUploaded: false,
                error: 'Không đọc được dữ liệu',
              );
            });
          }
        }
        return;
      }

      if (!mounted) return;
      final chatProv = context.read<ChatProvider>();
      final serverProv = context.read<ServerProvider>();
      final currentScope = chatProv.currentSessionScope;
      final sessionTarget = chatProv.currentSession?.targetServer;
      ServerModel? currentServer = serverProv.selectedServer;
      if (sessionTarget != null && sessionTarget.isNotEmpty) {
        if (sessionTarget == 'Local Machine' ||
            sessionTarget == 'Local' ||
            sessionTarget == 'localhost' ||
            sessionTarget == '127.0.0.1') {
          currentServer = null;
        } else {
          final matched = serverProv.servers.where((s) => s.name == sessionTarget || s.serverIp == sessionTarget || s.id == sessionTarget);
          if (matched.isNotEmpty) {
            currentServer = matched.first;
          }
        }
      }
      final res = await _api.uploadFile(
        fileName: item.name,
        bytes: fileBytes,
        targetDir: currentScope,
        sourcePath: item.path,
        server: currentServer,
        onProgress: (sent, total, prog) {
          if (!mounted) return;
          final idx = _attachedFiles.indexWhere((x) => x.name == item.name);
          if (idx != -1) {
            setState(() {
              _attachedFiles[idx] = _attachedFiles[idx].copyWith(
                uploadProgress: prog,
                isUploading: prog < 1.0,
                isUploaded: prog >= 1.0,
              );
            });
          }
        },
      );

      if (mounted) {
        final idx = _attachedFiles.indexWhere((x) => x.name == item.name);
        if (idx != -1) {
          if (res['status'] == 'success') {
            final isDirectLocal = res['direct_local'] == true;
            setState(() {
              _attachedFiles[idx] = _attachedFiles[idx].copyWith(
                isUploading: false,
                isUploaded: true,
                uploadProgress: 1.0,
                remotePath: isDirectLocal ? null : res['remote_path']?.toString(),
              );
            });
          } else {
            setState(() {
              _attachedFiles[idx] = _attachedFiles[idx].copyWith(
                isUploading: false,
                isUploaded: false,
                error: res['message']?.toString() ?? 'Lỗi tải lên',
              );
            });
          }
        }
      }
    } catch (e) {
      if (mounted) {
        final idx = _attachedFiles.indexWhere((x) => x.name == item.name);
        if (idx != -1) {
          setState(() {
            _attachedFiles[idx] = _attachedFiles[idx].copyWith(
              isUploading: false,
              isUploaded: false,
              error: e.toString(),
            );
          });
        }
      }
    }
  }

  Future<void> _openRemoteFilesBrowser(ChatProvider chat, GatewayProvider? gateway) async {
    final isSecondary = gateway?.isSecondary == true;
    final initialPath = (chat.currentSessionScope != null && chat.currentSessionScope!.trim().isNotEmpty)
        ? chat.currentSessionScope!.trim()
        : (isSecondary ? (gateway?.remoteClientWorkspaceDir ?? '') : '');
    await showDialog<void>(
      context: context,
      builder: (_) => RemoteFilesBrowserDialog(
        initialPath: initialPath,
        isSecondaryMode: isSecondary,
        apiService: _api,
      ),
    );
  }

  Future<void> _downloadAttachment(AttachmentItem att) async {
    final remotePath = (att.remotePath != null && att.remotePath!.isNotEmpty)
        ? att.remotePath!
        : ((att.path != null && att.path!.isNotEmpty)
            ? att.path!
            : '/opt/ai_agent/uploads/${att.name}');
    final currentSid = context.read<ChatProvider>().currentSession?.id;
    await showStreamingDownloadDialog(
      context: context,
      apiService: _api,
      remotePath: remotePath,
      fileName: att.name,
      sessionId: currentSid,
    );
  }

  Future<void> _handleSend(ChatProvider chat, ServerProvider serverProvider) async {
    final text = _textController.text.trim();
    if ((text.isEmpty && _attachedFiles.isEmpty) || chat.isGenerating) return;

    // Await any in-flight uploads if necessary
    if (_attachedFiles.any((a) => a.isUploading)) {
      int waitMs = 0;
      while (_attachedFiles.any((a) => a.isUploading) && waitMs < 12000 && mounted) {
        await Future.delayed(const Duration(milliseconds: 250));
        waitMs += 250;
      }
    }

    final attachmentsToSend = _attachedFiles.isNotEmpty ? List<AttachmentItem>.from(_attachedFiles) : null;
    _textController.clear();
    _promptHistoryIndex = -1;
    _draftPrompt = '';
    setState(() {
      _attachedFiles.clear();
    });

    final sessionServer = chat.currentSession?.targetServer;
    final activeServerName = (sessionServer != null && sessionServer.isNotEmpty)
        ? sessionServer
        : (serverProvider.selectedServer?.name ?? 'Local Machine');
    // Ưu tiên danh sách nhiều server của phiên; fallback theo server chính.
    final sessionServers = chat.currentSession?.targetServers;
    final activeServers = (sessionServers != null && sessionServers.isNotEmpty)
        ? sessionServers
        : [if (activeServerName != 'Local Machine') activeServerName];
    chat.sendMessage(
      text,
      model: serverProvider.currentAiModel,
      attachments: attachmentsToSend,
      workingDir: chat.currentSessionScope,
      targetServer: activeServerName,
      targetServers: activeServers,
    );
    _safeScrollToBottom();
  }

  Future<void> _refreshPendingScheduleTaskCount([String? sessionId]) async {
    final sid = sessionId ?? context.read<ChatProvider>().currentSession?.id;
    if (sid == null || sid.isEmpty) return;
    final count = await _api.getPendingWorkScheduleCount(sid);
    if (mounted && context.read<ChatProvider>().currentSession?.id == sid) {
      setState(() {
        _pendingScheduleTaskCount = count;
      });
    }
  }

  Future<void> _openWorkScheduleDialog(ChatProvider chat, ServerProvider serverProvider) async {
    final session = chat.currentSession;
    if (session == null) return;
    final recentMsgs = chat.messages.length > 6
        ? chat.messages.sublist(chat.messages.length - 6)
        : chat.messages;
    await WorkScheduleDialog.show(
      context,
      sessionId: session.id,
      sessionTitle: session.title,
      workingDir: chat.currentSessionScope,
      docFiles: List<String>.from(chat.currentSessionDocFiles),
      recentMessages: List<ChatMessageModel>.from(recentMsgs),
      model: serverProvider.currentAiModel,
      onDispatchToPrompt: (tasks, {required sendImmediately}) {
        _applyScheduleTasksToProjectPrompt(
          tasks,
          chat,
          serverProvider,
          sendImmediately: sendImmediately,
        );
      },
    );
    await _refreshPendingScheduleTaskCount(session.id);
  }

  Future<void> _openQuickTaskPicker(ChatProvider chat, ServerProvider serverProvider) async {
    final session = chat.currentSession;
    if (session == null) return;
    await ProjectTaskPickerDialog.show(
      context,
      sessionId: session.id,
      sessionTitle: session.title,
      onOpenFullSchedule: () => _openWorkScheduleDialog(chat, serverProvider),
      onDispatch: (tasks, {required sendImmediately}) {
        _applyScheduleTasksToProjectPrompt(
          tasks,
          chat,
          serverProvider,
          sendImmediately: sendImmediately,
        );
      },
    );
    await _refreshPendingScheduleTaskCount(session.id);
  }

  void _applyScheduleTasksToProjectPrompt(
    List<ScheduleTask> tasks,
    ChatProvider chat,
    ServerProvider serverProvider, {
    required bool sendImmediately,
  }) {
    if (tasks.isEmpty) return;
    final builtPrompt = ScheduleTask.buildProjectPrompt(
      tasks,
      sessionDocFiles: chat.currentSessionDocFiles,
    );
    final currentDraft = _textController.text.trim();
    final combined = currentDraft.isEmpty ? builtPrompt : '$currentDraft\n\n$builtPrompt';

    setState(() {
      _activeScheduleTasks = List<ScheduleTask>.from(tasks);
      _textController.text = combined;
      _textController.selection = TextSelection.fromPosition(
        TextPosition(offset: _textController.text.length),
      );
    });

    if (sendImmediately) {
      _handleSend(chat, serverProvider);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _inputFocusNode.requestFocus();
      });
      AppToast.info(
        context,
        tasks.length == 1
            ? 'Đã đưa công việc ${tasks.first.id} vào khung Prompt của dự án'
            : 'Đã đưa ${tasks.length} công việc vào khung Prompt của dự án',
      );
    }
  }

  Future<void> _markActiveTasksCompleted(ChatProvider chat) async {
    final session = chat.currentSession;
    if (session == null || _activeScheduleTasks.isEmpty) return;
    final codes = _activeScheduleTasks.map((t) => t.id).toList();
    final ok = await _api.markWorkScheduleTasksDone(session.id, codes, done: true);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _activeScheduleTasks = [];
      });
      await _refreshPendingScheduleTaskCount(session.id);
      if (mounted) {
        AppToast.success(
          context,
          codes.length == 1
              ? 'Đã đánh dấu hoàn thành công việc ${codes.first} trong Lịch làm việc'
              : 'Đã đánh dấu hoàn thành ${codes.length} công việc (${codes.join(', ')})',
        );
      }
    }
  }

  void _triggerScopePicker() async {
    final chat = context.read<ChatProvider>();
    showDialog(
      context: context,
      builder: (ctx) => _ScopePickerDialog(
        currentScope: chat.currentSessionScope,
        currentDocFiles: chat.currentSessionDocFiles,
        onSelect: (val, docs) {
          chat.setScopeForCurrentSession(val, docFiles: docs);
          if (val != null) {
            final docCount = docs.length;
            final docNote = docCount > 0 ? ' (Kèm $docCount file tài liệu)' : '';
            AppToast.success(context, 'Đã gán Scope cho cuộc hội thoại này: $val$docNote');
          } else {
            AppToast.info(context, 'Đã xóa giới hạn Scope của cuộc hội thoại');
          }
        },
      ),
    );
  }

  void _handleServerSelected(ServerProvider serverProvider, ServerModel srv) async {
    final chat = context.read<ChatProvider>();
    if (srv.id == '__manage_servers__') {
      widget.onNavigateToServers?.call();
    } else if (srv.id == 'local' || srv.serverIp == '127.0.0.1' || srv.serverIp == 'localhost') {
      await serverProvider.selectServer(ServerModel(
        id: 'local',
        name: 'Local Machine',
        serverIp: '127.0.0.1',
      ));
      await chat.setServerForCurrentSession('Local Machine', targetServers: const []);
      if (mounted) {
        AppToast.success(context, 'Agent chuyển sang thực thi trên Local Machine');
      }
    } else {
      await serverProvider.selectServer(srv);
      await chat.setServerForCurrentSession(srv.name);
      if (mounted) {
        final currentScope = chat.currentSessionScope;
        if (currentScope != null && currentScope.isNotEmpty) {
          AppToast.success(context, 'Đã bổ sung máy chủ SSH "${srv.name}" cho Scope này (Scope vẫn là ưu tiên chính)');
        } else {
          AppToast.success(context, 'Agent chuyển sang kết nối máy chủ SSH: ${srv.name}');
        }
      }
    }
  }

  bool _isRemoteServerActive(ServerProvider serverProvider) {
    final s = serverProvider.selectedServer;
    return s != null && s.serverIp != '127.0.0.1' && s.serverIp != 'localhost';
  }

  /// Xây dựng danh sách mục chọn máy chủ (Local Machine / VPS / Quản lý) dùng chung
  /// cho dropdown trên đầu trang và nút Server cạnh nút Scope dưới ô nhập liệu.
  List<PopupMenuEntry<ServerModel>> _buildServerMenuItems(ServerProvider serverProvider, bool isLocal) {
    final list = <PopupMenuEntry<ServerModel>>[];

    // 1. Local Machine item
    list.add(
      PopupMenuItem<ServerModel>(
        value: ServerModel(id: 'local', name: 'Local Machine', serverIp: '127.0.0.1'),
        child: Row(
          children: [
            const Icon(Icons.laptop_chromebook_rounded, size: 16, color: AppColors.accent),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Local Machine', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                  Text('Thực thi trực tiếp trên máy cục bộ', style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                ],
              ),
            ),
            if (isLocal) const Icon(Icons.check_rounded, size: 16, color: AppColors.accent),
          ],
        ),
      ),
    );

    // 2. VPS Servers list
    if (serverProvider.servers.isNotEmpty) {
      list.add(const PopupMenuDivider());
      for (final s in serverProvider.servers) {
        final isSel = !isLocal &&
            (s.id == serverProvider.selectedServer?.id || s.serverIp == serverProvider.selectedServer?.serverIp);
        list.add(
          PopupMenuItem<ServerModel>(
            value: s,
            child: Row(
              children: [
                const Icon(Icons.dns_rounded, size: 16, color: AppColors.primaryLight),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(s.name, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                      Text('${s.sshUser}@${s.serverIp}:${s.sshPort}', style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
                    ],
                  ),
                ),
                if (isSel) const Icon(Icons.check_rounded, size: 16, color: AppColors.primaryLight),
              ],
            ),
          ),
        );
      }
    }

    // 3. Manage Servers item
    if (widget.onNavigateToServers != null) {
      list.add(const PopupMenuDivider());
      list.add(
        PopupMenuItem<ServerModel>(
          value: ServerModel(id: '__manage_servers__', name: 'Quản lý máy chủ', serverIp: ''),
          child: const Row(
            children: [
              Icon(Icons.settings_suggest_outlined, size: 16, color: AppColors.textDim),
              SizedBox(width: 10),
              Text(
                'Quản lý máy chủ & Thêm mới...',
                style: TextStyle(fontSize: 11.5, color: AppColors.textDim),
              ),
            ],
          ),
        ),
      );
    }

    return list;
  }

  /// Mở dialog CHỌN NHIỀU MÁY CHỦ (multi-select) ngay tại vị trí nút Server.
  /// Các server được tick sẽ đồng thời liên kết với phiên chat: Agent nhận đủ
  /// công cụ SSH riêng cho từng máy để kết nối dự án local với các server đó.
  Future<void> _showQuickServerMenu(BuildContext btnContext, ServerProvider serverProvider) async {
    final chat = context.read<ChatProvider>();
    final current = chat.currentSession;
    bool isLocalServerName(String? name) => name == null ||
        name.isEmpty ||
        name == 'Local Machine' ||
        name == 'Local' ||
        name == 'localhost' ||
        name == '127.0.0.1';
    final List<String> preSelected = (current?.targetServers.isNotEmpty ?? false)
        ? current!.targetServers.where((e) => !isLocalServerName(e)).toList()
        : (current?.targetServer != null && !isLocalServerName(current!.targetServer)
            ? [current.targetServer!]
            : <String>[]);

    final result = await showDialog<List<String>>(
      context: btnContext,
      builder: (ctx) => _MultiServerPickerDialog(
        servers: serverProvider.servers,
        initialSelected: preSelected,
      ),
    );

    if (!mounted || result == null) return;
    final chatProv = context.read<ChatProvider>();
    if (result.isEmpty) {
      await chatProv.setServerForCurrentSession('Local Machine', targetServers: const []);
      await serverProvider.selectServer(ServerModel(id: 'local', name: 'Local Machine', serverIp: '127.0.0.1'));
      if (mounted) AppToast.success(context, 'Agent chuyển sang thực thi trên Local Machine');
    } else {
      await chatProv.setServersForCurrentSession(result);
      await serverProvider.selectServerByTarget(result.first);
      if (mounted) {
        AppToast.success(context, result.length == 1
            ? 'Đã liên kết máy chủ SSH: ${result.first}'
            : 'Đã liên kết ${result.length} máy chủ SSH cho phiên này');
      }
    }
  }

  Widget _buildServerDropdown(ServerProvider serverProvider) {
    final isLocal = serverProvider.selectedServer == null ||
        serverProvider.selectedServer!.serverIp == '127.0.0.1' ||
        serverProvider.selectedServer!.serverIp == 'localhost';
    final currentServerName = isLocal ? 'Local Machine' : serverProvider.selectedServer!.name;
    final currentServerIp = isLocal
        ? '${Platform.operatingSystem.toUpperCase()} (Cục bộ)'
        : serverProvider.selectedServer!.serverIp;

    return PopupMenuButton<ServerModel>(
      tooltip: 'Chuyển đổi Máy chủ SSH / Local Machine cho Agent',
      offset: const Offset(0, 44),
      color: AppColors.cardBg,
      constraints: const BoxConstraints(minWidth: 250, maxWidth: 300),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: const BorderSide(color: AppColors.borderDark),
      ),
      onSelected: (srv) => _handleServerSelected(serverProvider, srv),
      itemBuilder: (ctx) => _buildServerMenuItems(serverProvider, isLocal),
      child: Container(
              height: 36,
              constraints: const BoxConstraints(minWidth: 100, maxWidth: 150),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.cardBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.borderDark),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: isLocal
                          ? AppColors.accent.withValues(alpha: 0.15)
                          : AppColors.primary.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Center(
                      child: Icon(
                        isLocal ? Icons.laptop_chromebook_rounded : Icons.dns_rounded,
                        size: 14,
                        color: isLocal ? AppColors.accent : AppColors.primaryLight,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          currentServerName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: AppColors.textWhite, height: 1.1),
                        ),
                        Text(
                          currentServerIp,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 9.5, color: AppColors.textMuted, height: 1.1),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.unfold_more_rounded, size: 14, color: AppColors.textDim),
                ],
              ),
            ),
    );
  }


  @override
  Widget build(BuildContext context) {
    final chat = context.watch<ChatProvider>();
    final serverProvider = context.watch<ServerProvider>();

    // 1. Chỉ cuộn xuống cuối và nạp lịch sử câu hỏi gần đây khi lần đầu chọn/mở Hộp hội thoại
    if (_lastSessionId != chat.currentSession?.id) {
      _lastSessionId = chat.currentSession?.id;
      _messageKeys.clear();
      _promptHistoryIndex = -1;
      _draftPrompt = '';
      _stickyUserQuestion = null;
      _activeScheduleTasks = [];
      _pendingScheduleTaskCount = 0;
      _wasGenerating = chat.isGenerating;
      _safeScrollToBottom(instant: true);
      if (chat.currentSession != null) {
        final sid = chat.currentSession!.id;
        _refreshPendingScheduleTaskCount(sid);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            serverProvider.selectServerByTarget(chat.currentSession!.targetServer);
          }
        });
      }
    }
    // 2. Tự cuộn xuống cuối khi Agent bắt đầu phản hồi từ App Phụ hoặc vừa hoàn tất câu trả lời
    else if ((!_wasGenerating && chat.isRemoteGenerating) || (_wasGenerating && !chat.isGenerating)) {
      _wasGenerating = chat.isGenerating;
      _safeScrollToBottom();
    } else {
      _wasGenerating = chat.isGenerating;
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyV, control: true): _checkAndPasteClipboardImage,
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true): _checkAndPasteClipboardImage,
      },
      child: Focus(
        autofocus: false,
        child: Scaffold(
          backgroundColor: AppColors.bgDark,
          body: Column(
            children: [
          // 1. Topbar Header (Height 56px mobile / 66px desktop)
          Builder(
            builder: (context) {
              final isCompactMobile = MediaQuery.sizeOf(context).width < 600;
              return Container(
                height: isCompactMobile ? 56 : 66,
                padding: EdgeInsets.symmetric(horizontal: isCompactMobile ? 12 : 20),
                decoration: const BoxDecoration(
                  color: AppColors.bgDark,
                  border: Border(bottom: BorderSide(color: AppColors.borderDark, width: 1)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Left: Session & Server Info
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.onOpenSessionsDrawer != null) ...[
                            IconButton(
                              tooltip: 'Danh sách hội thoại & menu',
                              style: IconButton.styleFrom(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(34, 34),
                                fixedSize: const Size(34, 34),
                                maximumSize: const Size(34, 34),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.standard,
                              ),
                              constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                              onPressed: widget.onOpenSessionsDrawer,
                              icon: const Icon(Icons.menu_rounded, size: 20, color: AppColors.textWhite),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Builder(
                            builder: (context) {
                              final currentServerName = (chat.currentSession?.targetServer != null && chat.currentSession!.targetServer!.isNotEmpty)
                                  ? chat.currentSession!.targetServer!
                                  : (serverProvider.selectedServer?.name ?? 'Local Machine');
                              return Stack(
                                children: [
                                  ChatAvatar(
                                    serverName: currentServerName,
                                    server: serverProvider.selectedServer,
                                    size: isCompactMobile ? 32 : 34,
                                  ),
                                  Positioned(
                                    top: 0,
                                    right: 0,
                                    child: Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: AppColors.accent,
                                        shape: BoxShape.circle,
                                        border: Border.all(color: AppColors.bgDark, width: 1.5),
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          SizedBox(width: isCompactMobile ? 10 : 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        chat.currentSession?.title ?? 'AI Type Agent',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppColors.primary.withValues(alpha: 0.2),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        serverProvider.currentAiModel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                                      ),
                                    ),
                                  ],
                                ),
                                Builder(
                                  builder: (context) {
                                    final currentServerName = (chat.currentSession?.targetServer != null && chat.currentSession!.targetServer!.isNotEmpty)
                                        ? chat.currentSession!.targetServer!
                                        : (serverProvider.selectedServer?.name ?? 'Local Machine');
                                    final isLocal = currentServerName == 'Local Machine' ||
                                        currentServerName == 'Local' ||
                                        currentServerName == 'localhost' ||
                                        currentServerName == '127.0.0.1';
                                    final scope = chat.currentSessionScope;
                                    final hasScope = scope != null && scope.isNotEmpty;
                                    final remoteServers = <String>{
                                      if (chat.currentSession?.targetServers != null) ...chat.currentSession!.targetServers,
                                      if (serverProvider.selectedServer != null &&
                                          serverProvider.selectedServer!.serverIp != '127.0.0.1' &&
                                          serverProvider.selectedServer!.serverIp != 'localhost')
                                        serverProvider.selectedServer!.name,
                                    }..remove('Local Machine');

                                    // Uu tien: neu hoi thoai co Scope tro ve du an local thi
                                    // noi thuc thi chinh luon la du an local, server SSH chi la
                                    // ket noi bo sung (Agent SSH len khi can dieu khien).
                                    if (hasScope) {
                                      if (remoteServers.isEmpty) {
                                        return Text(
                                          'Gắn với dự án: $scope • Thực thi trực tiếp trên máy cục bộ',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                                        );
                                      }
                                      final extra = remoteServers.length == 1
                                          ? remoteServers.first
                                          : '${remoteServers.length} máy chủ';
                                      return Text(
                                        'Gắn với dự án: $scope • Máy chủ bổ sung: $extra (SSH khi cần)',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                                      );
                                    }

                                    if (isLocal) {
                                      return Text(
                                        'Gắn với: Local Machine (${Platform.operatingSystem}) • Thực thi an toàn trên shell cục bộ',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                                      );
                                    } else {
                                      return Text(
                                        'Gắn với Máy chủ: $currentServerName • Mọi lệnh terminal được gửi qua SSH tới máy chủ này',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11, color: AppColors.primaryLight),
                                      );
                                    }
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    SizedBox(width: isCompactMobile ? 8 : 12),

                    // Server Selector Dropdown (Desktop/Tablet; trên mobile đã có nút Server ngay thanh nhập)
                    if (!isCompactMobile) _buildServerDropdown(serverProvider),

                    if (chat.currentSessionDocFiles.isNotEmpty) ...[
                      if (!isCompactMobile) const SizedBox(width: 8),
                      Tooltip(
                        message: 'Tài liệu (${chat.currentSessionDocFiles.length})',
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              if (_showDocViewerPanel) {
                                _showDocViewerPanel = false;
                              } else {
                                _showDocViewerPanel = true;
                                _showTerminalPanel = false;
                                if (_selectedViewerDocPath == null || !chat.currentSessionDocFiles.contains(_selectedViewerDocPath)) {
                                  _selectedViewerDocPath = chat.currentSessionDocFiles.first;
                                }
                              }
                            });
                          },
                          borderRadius: BorderRadius.circular(4),
                          child: Container(
                            height: 36,
                            padding: EdgeInsets.symmetric(horizontal: isCompactMobile ? 6 : 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: _showDocViewerPanel
                                  ? AppColors.accentCyan.withValues(alpha: 0.18)
                                  : AppColors.cardBg,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: _showDocViewerPanel ? AppColors.accentCyan : AppColors.borderDark,
                                width: _showDocViewerPanel ? 1.2 : 0.8,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: AppColors.accentCyan.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Center(
                                    child: Icon(
                                      Icons.description_rounded,
                                      size: 14,
                                      color: AppColors.accentCyan,
                                    ),
                                  ),
                                ),
                                if (!isCompactMobile) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    'Tài liệu (${chat.currentSessionDocFiles.length})',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: _showDocViewerPanel ? AppColors.accentCyan : AppColors.textWhite,
                                      height: 1.1,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (chat.currentSession != null) ...[
                      Builder(
                        builder: (ctx) {
                          GatewayProvider? gw;
                          try {
                            gw = ctx.watch<GatewayProvider>();
                          } catch (_) {}
                          final isSecondary = gw?.isSecondary == true;
                          if (!isSecondary) return const SizedBox.shrink();
                          return Padding(
                            padding: EdgeInsets.only(left: isCompactMobile ? 6 : 8),
                            child: Tooltip(
                              message: 'Duyệt & tải ảnh, video, tệp từ App Chính',
                              child: InkWell(
                                key: const ValueKey('open_remote_files_browser_button'),
                                onTap: () => _openRemoteFilesBrowser(chat, gw),
                                borderRadius: BorderRadius.circular(4),
                                child: Container(
                                  height: 36,
                                  padding: EdgeInsets.symmetric(horizontal: isCompactMobile ? 6 : 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: AppColors.cardBg,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: AppColors.accentCyan.withValues(alpha: 0.55),
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 24,
                                        height: 24,
                                        decoration: BoxDecoration(
                                          color: AppColors.accentCyan.withValues(alpha: 0.15),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: const Center(
                                          child: Icon(
                                            Icons.cloud_download_rounded,
                                            size: 14,
                                            color: AppColors.accentCyan,
                                          ),
                                        ),
                                      ),
                                      if (!isCompactMobile) ...[
                                        const SizedBox(width: 8),
                                        const Text(
                                          'Tệp máy chính',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.bold,
                                            color: AppColors.textWhite,
                                            height: 1.1,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      SizedBox(width: isCompactMobile ? 6 : 8),
                      Tooltip(
                        message: 'Lịch làm việc',
                        child: InkWell(
                          onTap: () => _openWorkScheduleDialog(chat, serverProvider),
                          borderRadius: BorderRadius.circular(4),
                          child: Container(
                            height: 36,
                            padding: EdgeInsets.symmetric(horizontal: isCompactMobile ? 6 : 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppColors.cardBg,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AppColors.borderDark, width: 0.8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: AppColors.primaryLight.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Center(
                                    child: Icon(
                                      Icons.calendar_month_rounded,
                                      size: 14,
                                      color: AppColors.primaryLight,
                                    ),
                                  ),
                                ),
                                if (!isCompactMobile) ...[
                                  const SizedBox(width: 8),
                                  const Text(
                                    'Lịch làm việc',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.textWhite,
                                      height: 1.1,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),

          // 2. Main Content Split 50-50: Left is Chat Feed, Right is Terminal Screen
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxWidth >= 300) {
                        _lastTerminalPanelWidth = constraints.maxWidth * 0.5;
                      }
                      if (constraints.maxHeight >= 200) {
                        _lastTerminalPanelHeight = constraints.maxHeight;
                      }

                      final bool hasDocViewer = _showDocViewerPanel && chat.currentSessionDocFiles.isNotEmpty;
                      final bool isRightPanelOpen = widget.embedTerminalPanel
                          ? (_showTerminalPanel || hasDocViewer)
                          : hasDocViewer;
                      final double panelWidth = (isRightPanelOpen && constraints.maxWidth >= 300)
                          ? (constraints.maxWidth * 0.5)
                          : _lastTerminalPanelWidth;
                      final double panelHeight = constraints.maxHeight >= 200
                          ? constraints.maxHeight
                          : _lastTerminalPanelHeight;
                      final double occupiedWidth = isRightPanelOpen
                          ? (panelWidth <= constraints.maxWidth * 0.5 ? panelWidth : constraints.maxWidth * 0.5)
                          : 0.0;
                      final double occupiedHeight = isRightPanelOpen ? constraints.maxHeight : 0.0;

                      return Row(
                        children: [
                          // Left Column (50% or 100% when right is closed): Chat Center Feed View & Input Bar
                          Expanded(
                            child: Column(
                          children: [
                            // Message Stream & Sticky Question Header
                            Expanded(
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    child: chat.isLoading
                                        ? const Center(child: CircularProgressIndicator())
                                        : ListView.builder(
                                            controller: _scrollController,
                                            reverse: true,
                                            cacheExtent: 250.0,
                                            addRepaintBoundaries: true,
                                            addAutomaticKeepAlives: false,
                                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                                            itemCount: chat.messages.isEmpty
                                                ? 1
                                                : chat.messages.length + (chat.hasMoreMessages ? 1 : 1),
                                            itemBuilder: (context, idx) {
                                              if (chat.messages.isEmpty) {
                                                return _buildGreetingBubble(chat, serverProvider);
                                              }
                                              if (idx == chat.messages.length) {
                                                if (chat.hasMoreMessages) {
                                                  return _buildLoadMoreBanner(chat);
                                                }
                                                return _buildGreetingBubble(chat, serverProvider);
                                              }
                                              final msgIndex = chat.messages.length - 1 - idx;
                                              final msg = chat.messages[msgIndex];
                                              return RepaintBoundary(
                                                child: _buildMessageItem(msg, chat, msgIndex),
                                              );
                                            },
                                          ),
                                  ),

                                  // Sticky Question Header
                                  if (_stickyUserQuestion != null)
                                    Positioned(
                                      top: 8,
                                      left: 20,
                                      right: 20,
                                      child: _buildStickyQuestionHeader(_stickyUserQuestion!, chat),
                                    ),
                                ],
                              ),
                            ),

                            // Input Bar
                            _buildInputBar(chat, serverProvider),
                          ],
                        ),
                      ),

                      // Vertical Divider and Right Column (Terminal Screen or Doc Viewer Panel)
                      if (isRightPanelOpen)
                        const VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: AppColors.borderDark,
                        ),

                      // Đặt Offstage bao ngoài vùng chứa có kích thước cố định (panelWidth x panelHeight)
                      // để khi ẩn Terminal, Row nhường 100% chiều rộng cho khung Chat nhưng RenderTerminal
                      // không bao giờ bị ép về width = 0 (tránh reflow vỡ chữ hoặc gửi SIGWINCH cols=1 làm mới các tab).
                      Offstage(
                        offstage: !isRightPanelOpen,
                        child: TickerMode(
                          enabled: isRightPanelOpen,
                          child: ClipRect(
                            child: SizedBox(
                              width: occupiedWidth,
                              height: occupiedHeight,
                              child: OverflowBox(
                                alignment: Alignment.topLeft,
                                minWidth: panelWidth,
                                maxWidth: panelWidth,
                                minHeight: panelHeight,
                                maxHeight: panelHeight,
                                child: Stack(
                                  children: [
                                    if (widget.embedTerminalPanel)
                                      Positioned.fill(
                                        child: Offstage(
                                          offstage: !_showTerminalPanel,
                                          child: TickerMode(
                                            enabled: _showTerminalPanel,
                                            child: TerminalScreen(
                                              key: _terminalPanelKey,
                                              onHidePanel: () {
                                                setState(() {
                                                  _showTerminalPanel = false;
                                                });
                                              },
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (chat.currentSessionDocFiles.isNotEmpty)
                                      Positioned.fill(
                                        child: Offstage(
                                          offstage: !_showDocViewerPanel || (widget.embedTerminalPanel && _showTerminalPanel),
                                          child: TickerMode(
                                            enabled: _showDocViewerPanel && !(widget.embedTerminalPanel && _showTerminalPanel),
                                            child: _ScopeDocViewerPanel(
                                              chat: chat,
                                              selectedDocPath: _selectedViewerDocPath ?? chat.currentSessionDocFiles.first,
                                              onSelectDoc: (path) {
                                                setState(() {
                                                  _selectedViewerDocPath = path;
                                                });
                                              },
                                              onClose: () {
                                                setState(() {
                                                  _showDocViewerPanel = false;
                                                });
                                              },
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),

                // Nút icon Terminal nằm xoay ngang sát mép màn hình bên phải khi Terminal đang ẩn
                if (widget.embedTerminalPanel && !_showTerminalPanel)
                  Positioned(
                    right: 0,
                    top: 140,
                    child: Tooltip(
                      message: 'Mở Terminal',
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _showTerminalPanel = true;
                            _showDocViewerPanel = false;
                          });
                        },
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(8),
                          bottomLeft: Radius.circular(8),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                          decoration: BoxDecoration(
                            color: AppColors.cardBg,
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(8),
                              bottomLeft: Radius.circular(8),
                            ),
                            border: Border(
                              left: BorderSide(color: AppColors.accentCyan.withValues(alpha: 0.6), width: 1),
                              top: BorderSide(color: AppColors.accentCyan.withValues(alpha: 0.6), width: 1),
                              bottom: BorderSide(color: AppColors.accentCyan.withValues(alpha: 0.6), width: 1),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.35),
                                blurRadius: 8,
                                offset: const Offset(-2, 2),
                              ),
                            ],
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 26,
                                height: 26,
                                decoration: BoxDecoration(
                                  color: AppColors.accentCyan.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Center(
                                  child: Icon(
                                    Icons.terminal_rounded,
                                    size: 15,
                                    color: AppColors.accentCyan,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              RotatedBox(
                                quarterTurns: 1,
                                child: const Text(
                                  'TERMINAL',
                                  style: TextStyle(
                                    fontSize: 10,
                                    letterSpacing: 1.2,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.primaryLight,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
    ),
    );
  }

  Widget _buildStickyQuestionHeader(ChatMessageModel question, ChatProvider chat) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF131920).withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.55), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            offset: const Offset(0, 4),
            blurRadius: 14,
            spreadRadius: 1,
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Icon(Icons.help_outline_rounded, size: 14, color: AppColors.primaryLight),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Text(
                      'CÂU HỎI ĐANG XEM',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.6,
                        color: AppColors.primaryLight,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatSessionTime(question.createdAt),
                      style: const TextStyle(
                        fontSize: 9.5,
                        color: AppColors.textDim,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  question.cleanContent.replaceAll('\n', ' ').trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textWhite,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          // Nút đóng sticky
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            icon: const Icon(Icons.close_rounded, size: 14, color: AppColors.textMuted),
            tooltip: 'Ẩn thanh ghim',
            onPressed: () {
              setState(() {
                _stickyUserQuestion = null;
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLoadMoreBanner(ChatProvider chat) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      alignment: Alignment.center,
      child: chat.isLoadingMore
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.sidebarBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.borderDark),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primaryLight),
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Đang tải thêm 3 tin nhắn trước đó...',
                    style: TextStyle(fontSize: 11.5, color: AppColors.primaryLight),
                  ),
                ],
              ),
            )
          : InkWell(
              onTap: () => _handleLoadMore(chat),
              borderRadius: BorderRadius.circular(4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.cardBg,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.borderDark),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.arrow_upward_rounded, size: 13, color: AppColors.textMuted),
                    SizedBox(width: 6),
                    Text(
                      'Cuộn lên hoặc bấm để tải thêm 3 tin nhắn cũ',
                      style: TextStyle(fontSize: 11, color: AppColors.textMuted),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildGreetingBubble(ChatProvider chat, ServerProvider serverProvider) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppColors.borderDark),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Xin chào! Tôi là AI Type Agent (${serverProvider.currentAiModel})',
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: AppColors.textWhite),
          ),
          const SizedBox(height: 6),
          const Text(
            'Tôi có thể giải đáp thắc mắc, phân tích hệ thống và tự động chạy lệnh Terminal khi bạn yêu cầu!',
            style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
          ),
          const Divider(height: 20),
          const Text(
            'GỢI Ý CÂU LỆNH MẪU:',
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: AppColors.textDim, letterSpacing: 0.5),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildPromptChip(
                label: 'Kiểm tra RAM & Ổ đĩa',
                prompt: 'Kiểm tra dung lượng ổ đĩa và RAM hiện tại',
                chat: chat,
                serverProvider: serverProvider,
              ),
              _buildPromptChip(
                label: 'Top tiến trình CPU',
                prompt: 'Xem danh sách tiến trình đang chạy và chiếm nhiều CPU nhất',
                chat: chat,
                serverProvider: serverProvider,
              ),
              _buildPromptChip(
                label: 'Cổng đang mở',
                prompt: 'Kiểm tra các cổng mạng đang mở (listening ports)',
                chat: chat,
                serverProvider: serverProvider,
              ),
              _buildPromptChip(
                label: 'Trạng thái Services',
                prompt: 'Kiểm tra trạng thái service nginx và uvicorn',
                chat: chat,
                serverProvider: serverProvider,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPromptChip({
    required String label,
    required String prompt,
    required ChatProvider chat,
    required ServerProvider serverProvider,
  }) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        side: const BorderSide(color: AppColors.borderDark),
        backgroundColor: AppColors.inputBg,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      onPressed: chat.isGenerating
          ? null
          : () {
              final activeServerName = serverProvider.selectedServer?.name ?? 'Local Machine';
              final sessServers = chat.currentSession?.targetServers;
              chat.sendMessage(
                prompt,
                model: serverProvider.currentAiModel,
                workingDir: chat.currentSessionScope,
                targetServer: activeServerName,
                targetServers: (sessServers != null && sessServers.isNotEmpty) ? sessServers : null,
              );
              _safeScrollToBottom();
            },
      child: Text(label, style: const TextStyle(fontSize: 11.5, color: AppColors.textBody)),
    );
  }

  static Future<void> _openExternalUrl(BuildContext context, String url) async {
    if (url.trim().isEmpty) return;
    var rawUrl = url.trim();
    if (!rawUrl.startsWith(RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://'))) {
      rawUrl = 'https://$rawUrl';
    }
    final uri = Uri.tryParse(rawUrl);
    bool launched = false;
    if (uri != null) {
      try {
        launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        try {
          launched = await launchUrl(uri, mode: LaunchMode.platformDefault);
        } catch (_) {}
      }
    }
    if (!launched) {
      try {
        if (Platform.isLinux) {
          final res = await Process.run('xdg-open', [rawUrl]);
          if (res.exitCode == 0) launched = true;
        } else if (Platform.isMacOS) {
          final res = await Process.run('open', [rawUrl]);
          if (res.exitCode == 0) launched = true;
        } else if (Platform.isWindows) {
          final res = await Process.run('cmd', ['/c', 'start', '', rawUrl]);
          if (res.exitCode == 0) launched = true;
        }
      } catch (_) {}
    }
    if (!launched) {
      await Clipboard.setData(ClipboardData(text: rawUrl));
      if (context.mounted) {
        AppToast.info(context, 'Đã sao chép liên kết vào bộ nhớ tạm: $rawUrl');
      }
    }
  }

  Widget _buildMessageItem(ChatMessageModel msg, ChatProvider chat, int index) {
    final isUser = msg.role == 'user';
    final keyStr = _getMessageKey(msg, index);
    final isTargetHighlighted = _highlightedMessageKey == keyStr;

    if (isUser && !_messageKeys.containsKey(keyStr)) {
      if (_messageKeys.length >= 25) {
        _messageKeys.remove(_messageKeys.keys.first);
      }
      _messageKeys[keyStr] = GlobalKey();
    }

    return Padding(
      key: isUser ? _messageKeys[keyStr] : ValueKey(keyStr),
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (!isUser)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 10),
              child: ChatAvatar(
                isUser: false,
                serverName: chat.currentSession?.targetServer,
                size: 30,
              ),
            ),
          Flexible(
            child: Column(
              crossAxisAlignment: isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: isTargetHighlighted
                        ? AppColors.primary.withValues(alpha: 0.35)
                        : (isUser
                            ? AppColors.primary.withValues(alpha: 0.12)
                            : AppColors.cardBg),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: isTargetHighlighted
                          ? AppColors.accentCyan
                          : (isUser
                              ? AppColors.primary.withValues(alpha: 0.4)
                              : AppColors.borderDark),
                      width: isTargetHighlighted ? 1.8 : 1,
                    ),
                    boxShadow: isTargetHighlighted
                        ? [
                            BoxShadow(
                              color: AppColors.accentCyan.withValues(alpha: 0.3),
                              blurRadius: 10,
                              spreadRadius: 2,
                            ),
                          ]
                        : null,
                  ),
                  child: SelectionArea(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (msg.attachments.isNotEmpty) ...[
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: msg.attachments.map((att) {
                              return AttachmentHoverPreview(
                                item: att,
                                child: Material(
                                  color: AppColors.bgDark,
                                  borderRadius: BorderRadius.circular(4),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(4),
                                    onTap: () => _downloadAttachment(att),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(color: AppColors.borderLight.withValues(alpha: 0.3)),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          ConstrainedBox(
                                            constraints: const BoxConstraints(maxWidth: 160),
                                            child: Text(
                                              att.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 11.5, color: AppColors.textWhite, fontWeight: FontWeight.w500),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            '(${att.formattedSize})',
                                            style: const TextStyle(fontSize: 10, color: AppColors.textMuted),
                                          ),
                                          const SizedBox(width: 6),
                                          const Text(
                                            'Tải xuống',
                                            style: TextStyle(fontSize: 10, color: AppColors.accentCyan, fontWeight: FontWeight.w500),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 8),
                        ],

                        // 1. Tool Executions (Terminal actions & commands) rendered first
                        if (msg.toolExecutions.isNotEmpty) ...[
                          if (msg.toolExecutions.length > 4 && !_showAllTools)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(4),
                                onTap: () => setState(() => _showAllTools = true),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF161B22),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: const Color(0xFF30363D)),
                                  ),
                                  child: Text(
                                    'Đã ẩn ${msg.toolExecutions.length - 3} bước thực thi trước đó (Nhấn để xem tất cả ${msg.toolExecutions.length} bước)',
                                    style: const TextStyle(fontSize: 11, color: AppColors.accentCyan, fontFamily: 'monospace'),
                                  ),
                                ),
                              ),
                            ),
                          ...(msg.toolExecutions.length > 4 && !_showAllTools
                                  ? msg.toolExecutions.sublist(msg.toolExecutions.length - 3)
                                  : msg.toolExecutions)
                              .map((tool) => _buildToolCard(tool)),
                          if (msg.content.isNotEmpty || (msg.content.isEmpty && msg.isStreaming))
                            const SizedBox(height: 10),
                        ],

                        // 2. Reply Answer Content rendered below tool executions
                        if (msg.cleanContent.isNotEmpty)
                          _buildOptimizedMessageContent(msg, keyStr),

                        // 2b. Chỉ hiển thị xem trước + tải về trên App Phụ khi người dùng yêu cầu tạo/xuất hình ảnh, video hoặc tệp
                        if (!isUser && !msg.isStreaming && msg.cleanContent.isNotEmpty)
                          Builder(
                            builder: (ctx) {
                              GatewayProvider? gw;
                              try {
                                gw = ctx.watch<GatewayProvider>();
                              } catch (_) {}
                              if (gw?.isSecondary != true) return const SizedBox.shrink();

                              String triggeringPrompt = '';
                              String? previousPrompt;
                              final messages = chat.messages;
                              final startIdx = (index - 1).clamp(-1, messages.length - 1);
                              for (int i = startIdx; i >= 0; i--) {
                                if (messages[i].role == 'user') {
                                  if (triggeringPrompt.isEmpty) {
                                    triggeringPrompt = messages[i].cleanContent;
                                  } else {
                                    previousPrompt = messages[i].cleanContent;
                                    break;
                                  }
                                }
                              }

                              if (!RemoteFileDownloadService.shouldShowRemotePreviewAndDownload(
                                isSecondaryMode: true,
                                userPrompt: triggeringPrompt,
                                previousUserPrompt: previousPrompt,
                                assistantText: msg.cleanContent,
                              )) {
                                return const SizedBox.shrink();
                              }

                              final detected = RemoteFileDownloadService.extractDownloadablePathsFromText(
                                msg.cleanContent,
                              );
                              if (detected.isEmpty) return const SizedBox.shrink();
                              final effectiveSessionId =
                                  msg.sessionId.trim().isNotEmpty ? msg.sessionId : chat.currentSession?.id;
                              return RemoteChatDetectedFilesBar(
                                paths: detected,
                                isSecondaryMode: true,
                                apiService: _api,
                                sessionId: effectiveSessionId,
                              );
                            },
                          ),

                      if (msg.isStreaming) ...[
                        const SizedBox(height: 6),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 1.5, color: AppColors.primaryLight),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                chat.getSessionStatus(msg.sessionId).isNotEmpty
                                    ? chat.getSessionStatus(msg.sessionId)
                                    : (msg.content.isEmpty
                                        ? 'Đang kết nối API...'
                                        : 'Agent vẫn đang làm việc, vui lòng chờ...'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),

                // Message Action Bar (Timestamp, Copy, Retry, PDF)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 2, right: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _formatSessionTime(msg.createdAt),
                        style: const TextStyle(fontSize: 10.5, color: AppColors.textDim, fontFamily: 'monospace'),
                      ),
                      const SizedBox(width: 8),
                      const Text('•', style: TextStyle(fontSize: 10.5, color: AppColors.textDim)),
                      const SizedBox(width: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: msg.cleanContent));
                          AppToast.success(context, 'Đã sao chép nội dung vào bộ nhớ tạm!');
                        },
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: Text('Sao chép', style: TextStyle(fontSize: 10.5, color: AppColors.textDim)),
                        ),
                      ),
                      if (!isUser) ...[
                        const SizedBox(width: 6),
                        const Text('•', style: TextStyle(fontSize: 10.5, color: AppColors.textDim)),
                        const SizedBox(width: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(4),
                          onTap: () async {
                            final server = context.read<ServerProvider>().selectedServer;
                            final srvInfo = server != null ? '${server.sshUser}@${server.serverIp}' : null;
                            AppToast.info(context, 'Đang tạo và lưu tài liệu PDF chuẩn A4...');
                            try {
                              final path = await PdfExportService.exportMessageToPdf(msg, serverInfo: srvInfo);
                              if (mounted) {
                                AppToast.success(context, 'Đã lưu PDF tại Downloads: ${path?.split('/').last ?? ''}');
                              }
                            } catch (e) {
                              if (mounted) {
                                AppToast.error(context, 'Lỗi xuất PDF: $e');
                              }
                            }
                          },
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Text('Tải PDF A4', style: TextStyle(fontSize: 10.5, color: AppColors.primaryLight, fontWeight: FontWeight.w500)),
                          ),
                        ),
                      ],
                      if (isUser) ...[
                        const SizedBox(width: 6),
                        const Text('•', style: TextStyle(fontSize: 10.5, color: AppColors.textDim)),
                        const SizedBox(width: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(4),
                          onTap: () {
                            final serverProvider = context.read<ServerProvider>();
                            final activeServerName = serverProvider.selectedServer?.name ?? 'Local Machine';
                            final sessServers = chat.currentSession?.targetServers;
                            chat.sendMessage(
                              msg.cleanContent,
                              model: serverProvider.currentAiModel,
                              workingDir: chat.currentSessionScope,
                              targetServer: activeServerName,
                              targetServers: (sessServers != null && sessServers.isNotEmpty) ? sessServers : null,
                            );
                            _safeScrollToBottom();
                          },
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Text('Hỏi lại', style: TextStyle(fontSize: 10.5, color: AppColors.primaryLight, fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOptimizedMessageContent(ChatMessageModel msg, String keyStr) {
    final raw = msg.cleanContent;
    final isExpanded = _expandedMessageKeys.contains(keyStr);
    const int maxStreamingChars = 3500;
    const int maxStaticChars = 6000;

    // Khi đang stream text dài: chỉ render phần đuôi mới nhất bằng Text nhẹ để tránh parse lại Markdown AST hàng chục nghìn ký tự trên mỗi frame
    if (msg.isStreaming && raw.length > maxStreamingChars) {
      final tail = raw.substring(raw.length - maxStreamingChars);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              'Đang thu gọn ${raw.length - maxStreamingChars} ký tự phía trên trong lúc Agent đang viết để chống giật lag...',
              style: const TextStyle(fontSize: 11, color: AppColors.accentCyan),
            ),
          ),
          Text(
            tail,
            style: const TextStyle(fontSize: 13.5, color: AppColors.textWhite, height: 1.5),
          ),
        ],
      );
    }

    final bool isTooLong = !isExpanded && raw.length > maxStaticChars;
    final String displayData = isTooLong
        ? '${raw.substring(0, maxStaticChars)}\n\n... *(Nội dung phản hồi dài ${raw.length} ký tự — đã thu gọn bớt để giao diện mượt mà)*'
        : raw;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarkdownBody(
          data: displayData,
          selectable: false,
          onTapLink: (text, href, title) {
            if (href != null && href.trim().isNotEmpty) {
              _openExternalUrl(context, href);
            }
          },
          builders: {
            'code': CodeElementBuilder(context),
          },
          styleSheet: _sharedMarkdownStyle,
        ),
        if (raw.length > maxStaticChars)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () {
                setState(() {
                  if (isExpanded) {
                    _expandedMessageKeys.remove(keyStr);
                  } else {
                    _expandedMessageKeys.add(keyStr);
                  }
                });
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.primary.withValues(alpha: 0.4)),
                ),
                child: Text(
                  isExpanded
                      ? 'Thu gọn bớt nội dung'
                      : 'Xem toàn bộ nội dung (${raw.length} ký tự)',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accentCyan,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildToolCard(ToolExecutionItem tool) {
    IconData icon = Icons.terminal_rounded;
    Color iconColor = AppColors.primaryLight;
    final cleanTool = tool.tool.toLowerCase();
    if (cleanTool.contains('file') || cleanTool.contains('read') || cleanTool.contains('view')) {
      icon = Icons.description_outlined;
      iconColor = AppColors.accentCyan;
    } else if (cleanTool.contains('edit') || cleanTool.contains('write') || cleanTool.contains('replace')) {
      icon = Icons.edit_note_rounded;
      iconColor = Colors.amber;
    } else if (cleanTool.contains('search') || cleanTool.contains('grep') || cleanTool.contains('find')) {
      icon = Icons.search_rounded;
      iconColor = Colors.purpleAccent;
    }

    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: const BoxDecoration(
              color: Color(0xFF161B22),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(4),
                topRight: Radius.circular(4),
              ),
              border: Border(bottom: BorderSide(color: Color(0xFF30363D))),
            ),
            child: Row(
              children: [
                Icon(icon, size: 13, color: iconColor),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    tool.tool.isNotEmpty ? tool.tool : 'command',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: iconColor,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: tool.command,
                    waitDuration: const Duration(milliseconds: 300),
                    child: Text(
                      tool.command,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textWhite,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Command body / Output (Giới hạn chiều cao & độ dài để không gây đơ UI)
          if (tool.output.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
              child: Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 140),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF090D13),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: const Color(0xFF21262D)),
                ),
                child: SingleChildScrollView(
                  physics: const ClampingScrollPhysics(),
                  child: Text(
                    tool.output.trim().length > 1500
                        ? '${tool.output.trim().substring(0, 1500)}\n... [Đã thu gọn bớt log dài]'
                        : tool.output.trim(),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                      color: AppColors.textMuted,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInputBar(ChatProvider chat, ServerProvider serverProvider) {
    final isCompactMobile = MediaQuery.sizeOf(context).width < 600;
    final hasDocs = chat.currentSessionDocFiles.isNotEmpty;
    final hasRemoteServer = serverProvider.selectedServer != null &&
        serverProvider.selectedServer!.serverIp != '127.0.0.1' &&
        serverProvider.selectedServer!.serverIp != 'localhost';

    Widget buildDocBadge() {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.accentCyan.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: AppColors.accentCyan.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.description_rounded, size: 11, color: AppColors.accentCyan),
            const SizedBox(width: 4),
            Text(
              '${chat.currentSessionDocFiles.length} tài liệu',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10,
                color: AppColors.accentCyan,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    Widget buildServerBadge() {
      return Builder(
        builder: (chipCtx) => Tooltip(
          message: 'Server bổ sung: Agent SSH lên máy chủ này khi cần điều khiển (Scope vẫn ưu tiên chính). Bấm để đổi máy chủ',
          child: InkWell(
            borderRadius: BorderRadius.circular(3),
            onTap: () => _showQuickServerMenu(chipCtx, serverProvider),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.accentCyan.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: AppColors.accentCyan.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.sync_alt_rounded, size: 11, color: AppColors.accentCyan),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: isCompactMobile ? 210 : 180),
                    child: Text(
                      'Server: ${serverProvider.selectedServer!.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        color: AppColors.accentCyan,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget buildCloseScopeBtn() {
      return Tooltip(
        message: 'Xóa Scope',
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          hoverColor: AppColors.danger.withValues(alpha: 0.2),
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          onTap: () {
            chat.setScopeForCurrentSession(null);
            AppToast.info(context, 'Đã xóa giới hạn Scope của cuộc hội thoại');
          },
          child: const Padding(
            padding: EdgeInsets.all(2),
            child: Icon(Icons.close_rounded, size: 14, color: AppColors.danger),
          ),
        ),
      );
    }

    final screenHeight = MediaQuery.sizeOf(context).height;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final availableHeight = (screenHeight - keyboardInset).clamp(240.0, screenHeight);
    final minPromptHeight = isCompactMobile ? 48.0 : 56.0;
    final maxPromptHeight = isCompactMobile
        ? (availableHeight * 0.42).clamp(96.0, 320.0)
        : (availableHeight * 0.48).clamp(160.0, 420.0);
    final defaultPromptHeight = isCompactMobile ? 54.0 : 64.0;
    final effectivePromptHeight = (_promptTextareaHeight ?? defaultPromptHeight)
        .clamp(minPromptHeight, maxPromptHeight);

    return Container(
      padding: EdgeInsets.fromLTRB(
        isCompactMobile ? 10 : 16,
        0,
        isCompactMobile ? 10 : 16,
        isCompactMobile ? 10 : 16,
      ),
      decoration: const BoxDecoration(
        color: AppColors.bgDark,
        border: Border(top: BorderSide(color: AppColors.borderDark, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Thanh kéo thả điều chỉnh chiều cao ô nhập prompt (như bên Lịch làm việc)
          MouseRegion(
            cursor: SystemMouseCursors.resizeUpDown,
            child: GestureDetector(
              key: const ValueKey('chat_prompt_resize_handle'),
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (_) {
                setState(() {
                  _isResizingPrompt = true;
                  _promptTextareaHeight = effectivePromptHeight;
                });
              },
              onVerticalDragUpdate: (details) {
                setState(() {
                  _promptTextareaHeight = ((_promptTextareaHeight ?? effectivePromptHeight) - details.delta.dy)
                      .clamp(minPromptHeight, maxPromptHeight);
                });
              },
              onVerticalDragEnd: (_) => setState(() => _isResizingPrompt = false),
              onVerticalDragCancel: () => setState(() => _isResizingPrompt = false),
              onDoubleTap: () => setState(() => _promptTextareaHeight = null),
              child: Container(
                width: double.infinity,
                height: isCompactMobile ? 16 : 12,
                alignment: Alignment.center,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: _isResizingPrompt ? 52 : 40,
                  height: _isResizingPrompt ? 3.5 : 3,
                  decoration: BoxDecoration(
                    color: _isResizingPrompt ? AppColors.primaryLight : AppColors.borderLight,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
          Container(
            padding: EdgeInsets.all(isCompactMobile ? 10 : 12),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: _isResizingPrompt ? AppColors.primaryLight.withValues(alpha: 0.7) : AppColors.borderDark,
              ),
            ),
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (chat.currentSessionScope != null && chat.currentSessionScope!.isNotEmpty) ...[
              Container(
                width: isCompactMobile ? double.infinity : null,
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(4),
                    hoverColor: AppColors.primary.withValues(alpha: 0.22),
                    splashColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    onTap: _triggerScopePicker,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: isCompactMobile ? 6 : 4,
                      ),
                      child: isCompactMobile
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    const Icon(Icons.folder_open_rounded, size: 13, color: AppColors.primaryLight),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        chat.currentSessionScope!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: AppColors.primaryLight,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    buildCloseScopeBtn(),
                                  ],
                                ),
                                if (hasDocs || hasRemoteServer) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      if (hasDocs) buildDocBadge(),
                                      if (hasRemoteServer) buildServerBadge(),
                                    ],
                                  ),
                                ],
                              ],
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.folder_open_rounded, size: 14, color: AppColors.primaryLight),
                                const SizedBox(width: 6),
                                const Text('Scope Hội Thoại: ', style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
                                Flexible(
                                  child: Text(
                                    chat.currentSessionScope!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primaryLight,
                                    ),
                                  ),
                                ),
                                if (hasDocs) ...[
                                  const SizedBox(width: 8),
                                  buildDocBadge(),
                                ],
                                if (hasRemoteServer) ...[
                                  const SizedBox(width: 8),
                                  buildServerBadge(),
                                ],
                                const SizedBox(width: 8),
                                buildCloseScopeBtn(),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ],
            if (_activeScheduleTasks.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.accent.withValues(alpha: 0.55)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.assignment_turned_in_outlined, size: 15, color: AppColors.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _activeScheduleTasks.length == 1
                            ? 'Đang giải quyết công việc [${_activeScheduleTasks.first.id}]: ${_activeScheduleTasks.first.title}'
                            : 'Đang giải quyết ${_activeScheduleTasks.length} công việc: ${_activeScheduleTasks.map((t) => '${t.id}. ${t.title}').join(' | ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textWhite,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    InkWell(
                      onTap: () => _markActiveTasksCompleted(chat),
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.accent.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: AppColors.accent, width: 0.8),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_rounded, size: 12, color: AppColors.accent),
                            SizedBox(width: 4),
                            Text(
                              'Đánh dấu Hoàn thành',
                              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: AppColors.accent),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () => setState(() => _activeScheduleTasks = []),
                      borderRadius: BorderRadius.circular(4),
                      child: const Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(Icons.close_rounded, size: 14, color: AppColors.textMuted),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_attachedFiles.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _attachedFiles.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final att = entry.value;
                      final Color chipBorderColor = att.error != null
                          ? AppColors.danger.withValues(alpha: 0.5)
                          : (att.isUploaded
                              ? AppColors.accent.withValues(alpha: 0.5)
                              : AppColors.accentCyan.withValues(alpha: 0.5));
                      final Color chipBgColor = att.error != null
                          ? AppColors.danger.withValues(alpha: 0.12)
                          : (att.isUploaded
                              ? AppColors.accent.withValues(alpha: 0.12)
                              : AppColors.accentCyan.withValues(alpha: 0.12));

                      return AttachmentHoverPreview(
                        item: att,
                        child: Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: chipBgColor,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: chipBorderColor),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    att.isImage ? Icons.image_rounded : Icons.insert_drive_file_rounded,
                                    size: 14,
                                    color: att.isImage ? AppColors.accentCyan : AppColors.warning,
                                  ),
                                  const SizedBox(width: 6),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 160),
                                    child: Text(
                                      att.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppColors.textWhite),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '(${att.formattedSize})',
                                    style: const TextStyle(fontSize: 10, color: AppColors.textMuted),
                                  ),
                                  const SizedBox(width: 6),
                                  if (att.isUploading) ...[
                                    SizedBox(
                                      width: 10,
                                      height: 10,
                                      child: CircularProgressIndicator(
                                        value: att.uploadProgress > 0 ? att.uploadProgress : null,
                                        strokeWidth: 1.5,
                                        valueColor: const AlwaysStoppedAnimation<Color>(AppColors.accentCyan),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '${(att.uploadProgress * 100).toInt()}%',
                                      style: const TextStyle(
                                        fontSize: 9.5,
                                        color: AppColors.accentCyan,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                  ] else if (att.isUploaded) ...[
                                    Tooltip(
                                      message: (att.remotePath != null && att.remotePath!.isNotEmpty)
                                          ? 'Đã lưu trên VPS'
                                          : 'Đọc trực tiếp từ đường dẫn cục bộ',
                                      child: const Icon(Icons.check_circle_rounded, size: 14, color: AppColors.accent),
                                    ),
                                    const SizedBox(width: 6),
                                  ] else if (att.error != null) ...[
                                    Tooltip(
                                      message: att.error!,
                                      child: const Icon(Icons.error_outline_rounded, size: 14, color: AppColors.danger),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  GestureDetector(
                                    onTap: () {
                                      setState(() {
                                        _attachedFiles.removeAt(idx);
                                      });
                                    },
                                    child: const Icon(Icons.close_rounded, size: 14, color: AppColors.danger),
                                  ),
                                ],
                              ),
                              if (att.isUploading) ...[
                                const SizedBox(height: 4),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: SizedBox(
                                    width: 160,
                                    child: LinearProgressIndicator(
                                      value: att.uploadProgress > 0 ? att.uploadProgress : null,
                                      minHeight: 2.5,
                                      backgroundColor: AppColors.bgDark,
                                      valueColor: const AlwaysStoppedAnimation<Color>(AppColors.accentCyan),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
            if (_inlineDirSuggestions.isNotEmpty || _isInlineDirLoading) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.bgDark,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Gợi ý thư mục (${_currentSlashWord.isNotEmpty ? _currentSlashWord : '/'}):',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                        ),
                        if (_isInlineDirLoading)
                          const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 1.5, color: AppColors.primaryLight),
                          )
                        else
                          GestureDetector(
                            onTap: () {
                              setState(() {
                                _inlineDirSuggestions.clear();
                                _currentSlashWord = '';
                              });
                            },
                            child: const Icon(Icons.close_rounded, size: 14, color: AppColors.textMuted),
                          ),
                      ],
                    ),
                    if (_inlineDirSuggestions.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 150),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: _inlineDirSuggestions.length,
                          itemBuilder: (ctx, idx) {
                            final dir = _inlineDirSuggestions[idx];
                            final isHighlighted = idx == _inlineActiveIndex;
                            return MouseRegion(
                              onEnter: (_) => setState(() => _inlineActiveIndex = idx),
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 4),
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                decoration: BoxDecoration(
                                  color: isHighlighted
                                      ? AppColors.primary.withValues(alpha: 0.25)
                                      : AppColors.cardBg,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                    color: isHighlighted
                                        ? AppColors.primaryLight
                                        : AppColors.borderDark,
                                    width: isHighlighted ? 1.2 : 1.0,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.folder_rounded,
                                      size: 14,
                                      color: isHighlighted ? AppColors.primaryLight : AppColors.warning,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        dir,
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11.5,
                                          color: isHighlighted ? AppColors.primaryLight : AppColors.textWhite,
                                          fontWeight: isHighlighted ? FontWeight.bold : FontWeight.normal,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    InkWell(
                                      onTap: () => _applyInlineDirAsScope(dir),
                                      borderRadius: BorderRadius.circular(4),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: AppColors.primary,
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          isHighlighted ? '⏎ Đặt Scope' : 'Đặt Scope',
                                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    InkWell(
                                      onTap: () => _insertInlineDirIntoText(dir),
                                      borderRadius: BorderRadius.circular(4),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: AppColors.inputBg,
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: AppColors.borderDark),
                                        ),
                                        child: const Text('Tab: Chèn', style: TextStyle(fontSize: 10, color: AppColors.textBody)),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (chat.isRemoteGenerating) ...[
              Container(
                key: const ValueKey('chat_remote_generating_banner'),
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.accentCyan.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.accentCyan.withValues(alpha: 0.45)),
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        valueColor: AlwaysStoppedAnimation<Color>(AppColors.accentCyan),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        chat.currentStatus.isNotEmpty
                            ? '${chat.remoteGeneratingSourceLabel} đang hỏi Agent: ${chat.currentStatus}'
                            : '${chat.remoteGeneratingSourceLabel} đang hỏi Agent trong hộp hội thoại này — tạm khóa gửi trùng...',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.accentCyan,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            SizedBox(
              key: const ValueKey('chat_prompt_textarea_box'),
              height: effectivePromptHeight,
              child: Scrollbar(
                controller: _promptInputScrollController,
                thumbVisibility: !isCompactMobile,
                child: TextField(
                  controller: _textController,
                  scrollController: _promptInputScrollController,
                  focusNode: _inputFocusNode,
                  readOnly: chat.isRemoteGenerating,
                  expands: true,
                  minLines: null,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _handleSend(chat, serverProvider),
                  decoration: InputDecoration(
                    hintText: chat.isRemoteGenerating
                        ? '${chat.remoteGeneratingSourceLabel} đang hỏi Agent trong hộp hội thoại này — vui lòng đợi hoàn tất...'
                        : "Nhập yêu cầu, gõ '/' để chọn thư mục giới hạn...",
                    hintMaxLines: 2,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final isCompactMobile = MediaQuery.sizeOf(context).width < 600;
                final gap = isCompactMobile ? 6.0 : 8.0;
                final isRemoteActive = _isRemoteServerActive(serverProvider);

                Widget buildCompactIconBtn({
                  required String tooltip,
                  required IconData icon,
                  required Color iconColor,
                  required Color borderColor,
                  Color? backgroundColor,
                  int badgeCount = 0,
                  Color badgeColor = AppColors.accent,
                  required VoidCallback onPressed,
                }) {
                  return Tooltip(
                    message: tooltip,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(32, 32),
                            fixedSize: const Size(32, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            side: BorderSide(color: borderColor),
                            backgroundColor: backgroundColor,
                            padding: EdgeInsets.zero,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                          ),
                          onPressed: onPressed,
                          child: Icon(icon, size: 15, color: iconColor),
                        ),
                        if (badgeCount > 0)
                          Positioned(
                            top: -4,
                            right: -4,
                            child: IgnorePointer(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                constraints: const BoxConstraints(minWidth: 14, minHeight: 14),
                                decoration: BoxDecoration(
                                  color: badgeColor,
                                  borderRadius: BorderRadius.circular(7),
                                  border: Border.all(color: AppColors.inputBg, width: 1),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  badgeCount > 99 ? '99+' : '$badgeCount',
                                  style: const TextStyle(
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.bgDark,
                                    height: 1.0,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                }

                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.none,
                        physics: const BouncingScrollPhysics(),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isCompactMobile)
                              buildCompactIconBtn(
                                tooltip: 'Scope /',
                                icon: Icons.account_tree_rounded,
                                iconColor: AppColors.warning,
                                borderColor: AppColors.borderDark,
                                onPressed: _triggerScopePicker,
                              )
                            else
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 32),
                                  fixedSize: const Size.fromHeight(32),
                                  side: const BorderSide(color: AppColors.borderDark),
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                ),
                                icon: const Icon(Icons.account_tree_rounded, size: 14, color: AppColors.warning),
                                label: const Text('Scope /', style: TextStyle(fontSize: 11, color: AppColors.textBody)),
                                onPressed: _triggerScopePicker,
                              ),
                            SizedBox(width: gap),
                            // Nút kết nối nhanh máy chủ có sẵn (bên cạnh nút Scope)
                            Builder(
                              builder: (btnCtx) => isCompactMobile
                                  ? buildCompactIconBtn(
                                      tooltip: isRemoteActive
                                          ? 'Server: ${serverProvider.selectedServer!.name}'
                                          : 'Server',
                                      icon: Icons.dns_rounded,
                                      iconColor: isRemoteActive ? AppColors.accentCyan : AppColors.textBody,
                                      borderColor: isRemoteActive ? AppColors.accentCyan : AppColors.borderDark,
                                      backgroundColor: isRemoteActive ? AppColors.accentCyan.withValues(alpha: 0.1) : null,
                                      onPressed: () => _showQuickServerMenu(btnCtx, serverProvider),
                                    )
                                  : OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: const Size(0, 32),
                                        fixedSize: const Size.fromHeight(32),
                                        side: BorderSide(
                                          color: isRemoteActive ? AppColors.accentCyan : AppColors.borderDark,
                                        ),
                                        backgroundColor: isRemoteActive ? AppColors.accentCyan.withValues(alpha: 0.1) : null,
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                      ),
                                      icon: Icon(
                                        Icons.dns_rounded,
                                        size: 14,
                                        color: isRemoteActive ? AppColors.accentCyan : AppColors.textBody,
                                      ),
                                      label: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 110),
                                        child: Text(
                                          isRemoteActive ? serverProvider.selectedServer!.name : 'Server',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: isRemoteActive ? AppColors.accentCyan : AppColors.textBody,
                                            fontWeight: isRemoteActive ? FontWeight.bold : FontWeight.normal,
                                          ),
                                        ),
                                      ),
                                      onPressed: () => _showQuickServerMenu(btnCtx, serverProvider),
                                    ),
                            ),
                            SizedBox(width: gap),
                            if (isCompactMobile)
                              buildCompactIconBtn(
                                tooltip: _attachedFiles.isNotEmpty
                                    ? 'Đính kèm (${_attachedFiles.length})'
                                    : 'Đính kèm tệp',
                                icon: Icons.attach_file_rounded,
                                iconColor: AppColors.accentCyan,
                                borderColor: _attachedFiles.isNotEmpty ? AppColors.accentCyan : AppColors.borderDark,
                                backgroundColor: _attachedFiles.isNotEmpty ? AppColors.accentCyan.withValues(alpha: 0.1) : null,
                                badgeCount: _attachedFiles.length,
                                badgeColor: AppColors.accentCyan,
                                onPressed: _pickFiles,
                              )
                            else
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 32),
                                  fixedSize: const Size.fromHeight(32),
                                  side: BorderSide(
                                    color: _attachedFiles.isNotEmpty ? AppColors.accentCyan : AppColors.borderDark,
                                  ),
                                  backgroundColor: _attachedFiles.isNotEmpty ? AppColors.accentCyan.withValues(alpha: 0.1) : null,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                ),
                                icon: Icon(
                                  Icons.attach_file_rounded,
                                  size: 14,
                                  color: _attachedFiles.isNotEmpty ? AppColors.accentCyan : AppColors.accentCyan,
                                ),
                                label: Text(
                                  _attachedFiles.isNotEmpty ? 'Attach (${_attachedFiles.length})' : 'Attach',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: _attachedFiles.isNotEmpty ? AppColors.accentCyan : AppColors.textBody,
                                    fontWeight: _attachedFiles.isNotEmpty ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                                onPressed: _pickFiles,
                              ),
                            if (chat.currentSession != null) ...[
                              SizedBox(width: gap),
                              if (isCompactMobile)
                                buildCompactIconBtn(
                                  tooltip: _pendingScheduleTaskCount > 0
                                      ? 'Công việc ($_pendingScheduleTaskCount)'
                                      : 'Công việc',
                                  icon: Icons.checklist_rtl_rounded,
                                  iconColor: _pendingScheduleTaskCount > 0 ? AppColors.accent : AppColors.primaryLight,
                                  borderColor: _pendingScheduleTaskCount > 0 ? AppColors.accent : AppColors.borderDark,
                                  backgroundColor: _pendingScheduleTaskCount > 0
                                      ? AppColors.accent.withValues(alpha: 0.1)
                                      : null,
                                  badgeCount: _pendingScheduleTaskCount,
                                  badgeColor: AppColors.accent,
                                  onPressed: () => _openQuickTaskPicker(chat, serverProvider),
                                )
                              else
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 32),
                                    fixedSize: const Size.fromHeight(32),
                                    side: BorderSide(
                                      color: _pendingScheduleTaskCount > 0 ? AppColors.accent : AppColors.borderDark,
                                    ),
                                    backgroundColor: _pendingScheduleTaskCount > 0
                                        ? AppColors.accent.withValues(alpha: 0.1)
                                        : null,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                  ),
                                  icon: Icon(
                                    Icons.checklist_rtl_rounded,
                                    size: 14,
                                    color: _pendingScheduleTaskCount > 0 ? AppColors.accent : AppColors.primaryLight,
                                  ),
                                  label: Text(
                                    _pendingScheduleTaskCount > 0
                                        ? 'Công việc ($_pendingScheduleTaskCount)'
                                        : 'Công việc',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _pendingScheduleTaskCount > 0 ? AppColors.accent : AppColors.textBody,
                                      fontWeight: _pendingScheduleTaskCount > 0 ? FontWeight.bold : FontWeight.normal,
                                    ),
                                  ),
                                  onPressed: () => _openQuickTaskPicker(chat, serverProvider),
                                ),
                            ],
                            SizedBox(width: gap),
                            // Model Selector Button
                            if (isCompactMobile)
                              buildCompactIconBtn(
                                tooltip: 'Model AI: ${serverProvider.currentAiModel}',
                                icon: Icons.smart_toy_rounded,
                                iconColor: AppColors.primaryLight,
                                borderColor: AppColors.primaryLight.withValues(alpha: 0.8),
                                backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                                onPressed: () => ModelPickerDialog.show(context, serverProvider),
                              )
                            else
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 32),
                                  fixedSize: const Size.fromHeight(32),
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  side: const BorderSide(color: AppColors.primaryLight, width: 0.8),
                                  backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                ),
                                icon: const Icon(Icons.smart_toy_rounded, size: 14, color: AppColors.primaryLight),
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(maxWidth: 140),
                                      child: Text(
                                        serverProvider.currentAiModel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: AppColors.primaryLight,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    const Icon(Icons.arrow_drop_down_rounded, size: 14, color: AppColors.primaryLight),
                                  ],
                                ),
                                onPressed: () => ModelPickerDialog.show(context, serverProvider),
                              ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: isCompactMobile ? 8 : 10),
                    if (chat.isGenerating)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(64, 32),
                          fixedSize: const Size.fromHeight(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: AppColors.danger,
                          padding: EdgeInsets.symmetric(horizontal: isCompactMobile ? 12 : 14, vertical: 0),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                        ),
                        icon: const Icon(Icons.stop_rounded, size: 14),
                        label: const Text('Dừng', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        onPressed: () => chat.stopGenerating(),
                      )
                    else
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(64, 32),
                          fixedSize: const Size.fromHeight(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: AppColors.primary,
                          padding: EdgeInsets.symmetric(horizontal: isCompactMobile ? 12 : 14, vertical: 0),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                        ),
                        icon: const Icon(Icons.send_rounded, size: 14),
                        label: const Text('Gửi', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        onPressed: () => _handleSend(chat, serverProvider),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
        ],
      ),
    );
  }

  String _formatSessionTime(DateTime? dt) {
    if (dt == null) return '';
    final now = DateTime.now();
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}';
  }



}

class _ScopeDocViewerPanel extends StatefulWidget {
  final ChatProvider chat;
  final String selectedDocPath;
  final ValueChanged<String> onSelectDoc;
  final VoidCallback onClose;

  const _ScopeDocViewerPanel({
    required this.chat,
    required this.selectedDocPath,
    required this.onSelectDoc,
    required this.onClose,
  });

  @override
  State<_ScopeDocViewerPanel> createState() => _ScopeDocViewerPanelState();
}

class _ScopeDocViewerPanelState extends State<_ScopeDocViewerPanel> {
  final ApiService _api = ApiService();
  final TextEditingController _contentController = TextEditingController();
  final TextEditingController _aiPromptController = TextEditingController();
  final ScrollController _docTabsScrollController = ScrollController();

  bool _isLoadingContent = false;
  bool _isSaving = false;
  bool _isAiModifying = false;
  bool _isEditMode = false;
  String? _loadedDocPath;
  String? _errorMessage;
  List<String> _renderedPageImages = [];

  @override
  void initState() {
    super.initState();
    _loadFileContent(widget.selectedDocPath);
  }

  @override
  void didUpdateWidget(covariant _ScopeDocViewerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedDocPath != widget.selectedDocPath) {
      _loadFileContent(widget.selectedDocPath);
    }
  }

  @override
  void dispose() {
    _contentController.dispose();
    _aiPromptController.dispose();
    _docTabsScrollController.dispose();
    super.dispose();
  }

  Future<void> _loadFileContent(String docPath) async {
    setState(() {
      _isLoadingContent = true;
      _loadedDocPath = docPath;
      _errorMessage = null;
    });

    final file = File(docPath);
    if (!file.existsSync()) {
      setState(() {
        _isLoadingContent = false;
        _errorMessage = 'Tệp không tồn tại trên đĩa: $docPath';
      });
      return;
    }
    final ext = p.extension(docPath).toLowerCase();
    try {
      // Tạo thư mục cache ảnh trang cho tài liệu (PDF và DOCX) để hiển thị chuẩn xác tuyệt đối
      _renderedPageImages = [];
      if (ext == '.pdf' || ext == '.docx') {
        try {
          final pathHash = docPath.hashCode.abs().toString();
          final outDir = '/tmp/doc_viewer_$pathHash';
          final dir = Directory(outDir);
          if (dir.existsSync()) {
            try {
              dir.deleteSync(recursive: true);
            } catch (_) {}
          }
          dir.createSync(recursive: true);
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          String pdfTarget = docPath;
          if (ext == '.docx') {
            // Chuyển docx sang PDF qua LibreOffice headless để có định dạng trang in chuẩn xác 100%
            await Process.run('libreoffice', ['--headless', '--convert-to', 'pdf', '--outdir', outDir, docPath]);
            final baseName = p.basenameWithoutExtension(docPath);
            final generatedPdf = p.join(outDir, '$baseName.pdf');
            if (File(generatedPdf).existsSync()) {
              pdfTarget = generatedPdf;
            }
          }
          final pagePrefix = p.join(outDir, 'page');
          final ppmRes = await Process.run('pdftoppm', ['-png', '-r', '150', pdfTarget, pagePrefix]);
          if (ppmRes.exitCode == 0) {
            final pageFiles = dir
                .listSync()
                .whereType<File>()
                .where((f) => p.basename(f.path).startsWith('page-') && f.path.endsWith('.png'))
                .map((f) => f.path)
                .toList();
            pageFiles.sort((a, b) {
              final reg = RegExp(r'page-(\d+)');
              final ma = int.tryParse(reg.firstMatch(p.basename(a))?.group(1) ?? '0') ?? 0;
              final mb = int.tryParse(reg.firstMatch(p.basename(b))?.group(1) ?? '0') ?? 0;
              return ma.compareTo(mb);
            });
            for (final pf in pageFiles) {
              FileImage(File(pf)).evict();
            }
            _renderedPageImages = pageFiles;
          }
        } catch (_) {}
      }

      if (ext == '.pdf') {
        // Trích xuất văn bản từ PDF qua pdftotext có canh lề chuẩn (-layout)
        final res = await Process.run('pdftotext', ['-layout', docPath, '-']);
        if (res.exitCode == 0 && (res.stdout as String).trim().isNotEmpty) {
          final rawPdf = (res.stdout as String).trim();
          _contentController.text = '# ${p.basename(docPath)}\n\n$rawPdf';
        } else {
          _contentController.text = '# Tệp PDF: ${p.basename(docPath)}\n\n*Không thể trích xuất nội dung văn bản từ tệp PDF này hoặc PDF dạng hình ảnh quét.*';
        }
      } else if (ext == '.docx') {
        // Trích xuất cấu trúc văn bản đầy đủ từ DOCX sang Markdown chuẩn (Tiêu đề, In đậm, In nghiêng, Bảng biểu)
        final script = r'''
import sys

def parse_docx(path):
    try:
        from docx import Document
        from docx.text.paragraph import Paragraph
        from docx.table import Table
        doc = Document(path)
        md_blocks = []
        for elem in doc.element.body:
            tag = elem.tag.split('}')[-1]
            if tag == 'p':
                p = Paragraph(elem, doc)
                text = p.text.strip()
                if not text:
                    continue
                style_name = p.style.name.lower() if p.style else ''
                para_runs = []
                for r in p.runs:
                    t = r.text
                    if not t:
                        continue
                    if r.bold and r.italic:
                        t = f"***{t}***"
                    elif r.bold:
                        t = f"**{t}**"
                    elif r.italic:
                        t = f"*{t}*"
                    para_runs.append(t)
                inline_text = "".join(para_runs).strip() if para_runs else text
                if 'title' in style_name:
                    md_blocks.append(f"# {inline_text}")
                elif 'subtitle' in style_name:
                    md_blocks.append(f"*{inline_text}*")
                elif 'heading 1' in style_name:
                    md_blocks.append(f"## {inline_text}")
                elif 'heading 2' in style_name:
                    md_blocks.append(f"### {inline_text}")
                elif 'heading 3' in style_name:
                    md_blocks.append(f"#### {inline_text}")
                elif 'bullet' in style_name or p._p.find('.//{http://schemas.openxmlformats.org/wordprocessingml/2006/main}numPr') is not None:
                    if inline_text.startswith('- ') or inline_text.startswith('* '):
                        md_blocks.append(inline_text)
                    else:
                        md_blocks.append(f"- {inline_text}")
                else:
                    md_blocks.append(inline_text)
            elif tag == 'tbl':
                tbl = Table(elem, doc)
                table_data = []
                for row in tbl.rows:
                    row_cells = []
                    for cell in row.cells:
                        cell_text = cell.text.strip().replace('\n', ' ').replace('|', r'\|')
                        row_cells.append(cell_text)
                    table_data.append(row_cells)
                if table_data:
                    col_count = max(len(r) for r in table_data)
                    header = table_data[0] + [''] * (col_count - len(table_data[0]))
                    tbl_lines = [
                        "| " + " | ".join(header) + " |",
                        "| " + " | ".join(['---'] * col_count) + " |"
                    ]
                    for r in table_data[1:]:
                        r = r + [''] * (col_count - len(r))
                        tbl_lines.append("| " + " | ".join(r) + " |")
                    md_blocks.append("\n".join(tbl_lines))
        return "\n\n".join(md_blocks)
    except Exception as e:
        import zipfile, xml.etree.ElementTree as ET
        try:
            with zipfile.ZipFile(path) as z:
                tree = ET.fromstring(z.read('word/document.xml'))
        except Exception as e2:
            return f"# Lỗi mở file: {e2}"
        namespaces = {
            'w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
            'r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
        }
        body = tree.find('w:body', namespaces)
        if body is None:
            return ""
        md_lines = []
        for elem in body:
            tag = elem.tag.split('}')[-1]
            if tag == 'p':
                pStyle = elem.find('.//w:pStyle', namespaces)
                style_val = pStyle.attrib.get('{http://schemas.openxmlformats.org/wordprocessingml/2006/main}val', '') if pStyle is not None else ''
                para_runs = []
                for r in elem.findall('.//w:r', namespaces):
                    rPr = r.find('w:rPr', namespaces)
                    is_bold = rPr is not None and rPr.find('w:b', namespaces) is not None
                    is_italic = rPr is not None and rPr.find('w:i', namespaces) is not None
                    t = ''.join([node.text for node in r.findall('w:t', namespaces) if node.text])
                    if not t:
                        continue
                    if is_bold and is_italic:
                        t = f"***{t}***"
                    elif is_bold:
                        t = f"**{t}**"
                    elif is_italic:
                        t = f"*{t}*"
                    para_runs.append(t)
                text = ''.join(para_runs).strip()
                if not text:
                    continue
                if 'Heading1' in style_val or style_val == '1':
                    md_lines.append(f"# {text}")
                elif 'Heading2' in style_val or style_val == '2':
                    md_lines.append(f"## {text}")
                elif 'Heading3' in style_val or style_val == '3':
                    md_lines.append(f"### {text}")
                elif 'Title' in style_val:
                    md_lines.append(f"# {text}")
                else:
                    md_lines.append(text)
            elif tag == 'tbl':
                rows = elem.findall('.//w:tr', namespaces)
                if not rows:
                    continue
                table_data = []
                for r in rows:
                    row_cells = []
                    for c in r.findall('.//w:tc', namespaces):
                        cell_text = ' '.join([''.join([t.text for t in p.findall('.//w:t', namespaces) if t.text]).strip() for p in c.findall('.//w:p', namespaces)]).strip()
                        row_cells.append(cell_text.replace('|', r'\|'))
                    table_data.append(row_cells)
                if table_data:
                    col_count = max(len(r) for r in table_data)
                    header = table_data[0] + [''] * (col_count - len(table_data[0]))
                    tbl_lines = [
                        "| " + " | ".join(header) + " |",
                        "| " + " | ".join(['---'] * col_count) + " |"
                    ]
                    for r in table_data[1:]:
                        r = r + [''] * (col_count - len(r))
                        tbl_lines.append("| " + " | ".join(r) + " |")
                    md_lines.append("\n".join(tbl_lines))
        return "\n\n".join(md_lines)

if __name__ == '__main__':
    print(parse_docx(sys.argv[1]))
''';
        final res = await Process.run('python3', ['-c', script, docPath]);
        if (res.exitCode == 0 && (res.stdout as String).isNotEmpty) {
          _contentController.text = res.stdout as String;
        } else {
          _contentController.text = '# Tệp Word (.docx): ${p.basename(docPath)}\n\n*Không thể trích xuất nội dung DOCX.*';
        }
      } else {
        // Text/Markdown/JSON/YAML/etc.
        final text = await file.readAsString();
        _contentController.text = text;
      }
    } catch (e) {
      _errorMessage = 'Không thể đọc nội dung tệp: $e';
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingContent = false;
        });
      }
    }
  }

  Future<void> _saveDirectContent({bool reloadPreview = true, bool showToast = true}) async {
    if (_loadedDocPath == null) return;
    final file = File(_loadedDocPath!);

    setState(() => _isSaving = true);
    try {
      final ext = p.extension(_loadedDocPath!).toLowerCase();
      if (ext == '.docx') {
        // Lưu sang file .docx kế thừa nguyên vẹn style gốc (Title, Heading 1/2/3, Normal Table)
        final pyScript = r'''
import sys
import os
import re

def add_inline_runs(paragraph, text, default_color=None, default_size=None, font_name='Arial'):
    from docx.shared import Pt
    pattern = re.compile(r'(\*\*\*.*?\*\*\*|\*\*.*?\*\*|\*.*?\*)')
    parts = pattern.split(text)
    for part in parts:
        if not part:
            continue
        r = None
        if part.startswith('***') and part.endswith('***') and len(part) >= 6:
            r = paragraph.add_run(part[3:-3])
            r.bold = True
            r.italic = True
        elif part.startswith('**') and part.endswith('**') and len(part) >= 4:
            r = paragraph.add_run(part[2:-2])
            r.bold = True
        elif part.startswith('*') and part.endswith('*') and len(part) >= 2:
            r = paragraph.add_run(part[1:-1])
            r.italic = True
        else:
            r = paragraph.add_run(part)
        if r:
            r.font.name = font_name
            if default_size is not None:
                r.font.size = default_size
            if default_color is not None:
                r.font.color.rgb = default_color

def save_docx(target_path):
    md_text = sys.stdin.read()
    try:
        from docx import Document
        from docx.shared import Inches, Pt, RGBColor
        from docx.enum.text import WD_ALIGN_PARAGRAPH
        from docx.oxml import parse_xml
        from docx.oxml.ns import nsdecls

        if os.path.exists(target_path):
            try:
                doc = Document(target_path)
                body = doc._element.body
                for child in list(body):
                    tag = child.tag.split('}')[-1]
                    if tag in ('p', 'tbl'):
                        body.remove(child)
            except Exception:
                doc = Document()
        else:
            doc = Document()

        for s in doc.sections:
            s.top_margin = Inches(0.8)
            s.bottom_margin = Inches(0.8)
            s.left_margin = Inches(0.8)
            s.right_margin = Inches(0.8)

        COLOR_PRIMARY = RGBColor(0x1B, 0x58, 0x8C)
        COLOR_TEXT = RGBColor(0x1F, 0x23, 0x28)

        try:
            sec = doc.sections[0]
            content_w = sec.page_width - sec.left_margin - sec.right_margin
        except Exception:
            content_w = 5486400

        lines = md_text.split('\n')
        i = 0
        is_first_header = True

        while i < len(lines):
            line = lines[i]
            trimmed = line.strip()
            if not trimmed:
                i += 1
                continue

            # Xử lý Markdown table
            if trimmed.startswith('|') and '|' in trimmed[1:]:
                table_lines = []
                while i < len(lines) and lines[i].strip().startswith('|') and '|' in lines[i].strip()[1:]:
                    table_lines.append(lines[i].strip())
                    i += 1

                raw_rows = []
                for tl in table_lines:
                    parts = tl.split('|')[1:-1]
                    raw_rows.append([p.strip().replace(r'\|', '|') for p in parts])

                content_rows = [r for r in raw_rows if not all(c.replace('-', '').strip() == '' for c in r if c)]
                if content_rows:
                    col_count = max(len(r) for r in content_rows)
                    # Chuẩn hóa số cột cho mọi hàng để tuyệt đối không bị tràn chỉ mục cell
                    normalized_rows = [r + [''] * (col_count - len(r)) for r in content_rows]
                    tbl = doc.add_table(rows=len(normalized_rows), cols=col_count)
                    tbl.autofit = False

                    # Thêm viền bảng thanh mảnh màu xám tao nhã
                    ns = nsdecls('w')
                    borders_xml = f'<w:tblBorders {ns}><w:top w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:left w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:bottom w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:right w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:insideH w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/></w:tblBorders>'
                    tbl._tbl.tblPr.append(parse_xml(borders_xml))

                    col_widths = []
                    if col_count == 2:
                        col_widths = [int(content_w * 0.22), content_w - int(content_w * 0.22)]
                    else:
                        col_widths = [content_w // col_count] * col_count

                    for r_idx, row in enumerate(normalized_rows):
                        for c_idx, cell_str in enumerate(row):
                            cell = tbl.cell(r_idx, c_idx)
                            cell.width = col_widths[c_idx] if c_idx < len(col_widths) else (content_w // col_count)
                            if r_idx == 0:
                                cell._tc.get_or_add_tcPr().append(parse_xml(f'<w:shd {ns} w:fill="E2E8F0"/>'))
                            cell_text = cell_str.replace('<br/>', '\n')
                            p = cell.paragraphs[0]
                            p.paragraph_format.space_before = Pt(3.5)
                            p.paragraph_format.space_after = Pt(3.5)
                            p.paragraph_format.line_spacing = 1.15
                            if r_idx == 0:
                                add_inline_runs(p, cell_text, default_size=Pt(9.5))
                                for run in p.runs:
                                    run.bold = True
                            else:
                                add_inline_runs(p, cell_text, default_size=Pt(9.5))
                continue

            # Tiêu đề chính Title & Phụ đề Subtitle
            if trimmed.startswith('# ') and is_first_header:
                p = doc.add_paragraph()
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                p.paragraph_format.space_before = Pt(0)
                p.paragraph_format.space_after = Pt(4)
                add_inline_runs(p, trimmed[2:].strip(), default_color=COLOR_PRIMARY, default_size=Pt(16))
                for run in p.runs:
                    run.bold = True
                is_first_header = False
            elif is_first_header == False and trimmed.startswith('*') and trimmed.endswith('*') and i <= 3:
                p = doc.add_paragraph()
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                p.paragraph_format.space_before = Pt(0)
                p.paragraph_format.space_after = Pt(14)
                add_inline_runs(p, trimmed, default_size=Pt(10))
            elif trimmed.startswith('# ') or trimmed.startswith('## ') or trimmed.startswith('### '):
                level_prefix = trimmed.split(' ')[0]
                h_text = trimmed[len(level_prefix):].strip()
                p = doc.add_paragraph()
                p.paragraph_format.space_before = Pt(12)
                p.paragraph_format.space_after = Pt(4)
                add_inline_runs(p, h_text, default_color=COLOR_PRIMARY, default_size=Pt(12.5))
                for run in p.runs:
                    run.bold = True
            elif trimmed.startswith('- ') or trimmed.startswith('* '):
                has_bullet_style = 'List Bullet' in [s.name for s in doc.styles]
                if has_bullet_style:
                    p = doc.add_paragraph(style='List Bullet')
                    p.paragraph_format.space_before = Pt(1.5)
                    p.paragraph_format.space_after = Pt(2.5)
                    p.paragraph_format.line_spacing = 1.15
                    add_inline_runs(p, trimmed[2:].strip(), default_size=Pt(10))
                else:
                    p = doc.add_paragraph()
                    p.paragraph_format.left_indent = Inches(0.25)
                    p.paragraph_format.first_line_indent = Inches(-0.15)
                    p.paragraph_format.space_before = Pt(1.5)
                    p.paragraph_format.space_after = Pt(2.5)
                    p.paragraph_format.line_spacing = 1.15
                    r_bullet = p.add_run('•  ')
                    r_bullet.bold = True
                    r_bullet.font.name = 'Arial'
                    r_bullet.font.size = Pt(10)
                    add_inline_runs(p, trimmed[2:].strip(), default_size=Pt(10))
            elif re.match(r'^\d+\.\s+', trimmed):
                match = re.match(r'^(\d+\.)\s+(.*)$', trimmed)
                num_str = match.group(1)
                rest_text = match.group(2)
                p = doc.add_paragraph()
                p.paragraph_format.left_indent = Inches(0.25)
                p.paragraph_format.space_before = Pt(2.5)
                p.paragraph_format.space_after = Pt(3.5)
                p.paragraph_format.line_spacing = 1.15
                r_num = p.add_run(num_str + '  ')
                r_num.bold = True
                r_num.font.name = 'Arial'
                r_num.font.size = Pt(10)
                add_inline_runs(p, rest_text, default_size=Pt(10))
            else:
                p = doc.add_paragraph()
                p.paragraph_format.space_before = Pt(2)
                p.paragraph_format.space_after = Pt(3)
                p.paragraph_format.line_spacing = 1.15
                add_inline_runs(p, trimmed, default_size=Pt(10))
            i += 1

        tmp_path = target_path + '.tmp.docx'
        doc.save(tmp_path)
        os.replace(tmp_path, target_path)
        print('OK')
    except Exception as e:
        sys.stderr.write(f'DOCX_SAVE_ERROR: {e}\n')
        sys.exit(1)

if __name__ == '__main__':
    save_docx(sys.argv[1])
''';
        final proc = await Process.start('python3', ['-c', pyScript, _loadedDocPath!]);
        proc.stdin.write(_contentController.text);
        await proc.stdin.close();
        final exitCode = await proc.exitCode;
        if (exitCode != 0) {
          final errOutput = await utf8.decoder.bind(proc.stderr).join();
          throw Exception('Không thể tạo file DOCX: $errOutput');
        }
      } else if (ext == '.pdf') {
        // Đối với file PDF: Dùng DOCX làm trung gian để biên dịch lại PDF qua LibreOffice headless
        final tempDocx = '${_loadedDocPath!}.tmp.docx';
        final pyScript = r'''
import sys
import os
import re

def add_inline_runs(paragraph, text, default_color=None, default_size=None, font_name='Arial'):
    from docx.shared import Pt
    pattern = re.compile(r'(\*\*\*.*?\*\*\*|\*\*.*?\*\*|\*.*?\*)')
    parts = pattern.split(text)
    for part in parts:
        if not part:
            continue
        r = None
        if part.startswith('***') and part.endswith('***') and len(part) >= 6:
            r = paragraph.add_run(part[3:-3])
            r.bold = True
            r.italic = True
        elif part.startswith('**') and part.endswith('**') and len(part) >= 4:
            r = paragraph.add_run(part[2:-2])
            r.bold = True
        elif part.startswith('*') and part.endswith('*') and len(part) >= 2:
            r = paragraph.add_run(part[1:-1])
            r.italic = True
        else:
            r = paragraph.add_run(part)
        if r:
            r.font.name = font_name
            if default_size is not None:
                r.font.size = default_size
            if default_color is not None:
                r.font.color.rgb = default_color

def save_pdf_docx(target_path):
    md_text = sys.stdin.read()
    try:
        from docx import Document
        from docx.shared import Inches, Pt, RGBColor
        from docx.enum.text import WD_ALIGN_PARAGRAPH
        from docx.oxml import parse_xml
        from docx.oxml.ns import nsdecls

        doc = Document()
        for s in doc.sections:
            s.top_margin = Inches(0.8)
            s.bottom_margin = Inches(0.8)
            s.left_margin = Inches(0.8)
            s.right_margin = Inches(0.8)

        COLOR_PRIMARY = RGBColor(0x1B, 0x58, 0x8C)
        COLOR_TEXT = RGBColor(0x1F, 0x23, 0x28)

        try:
            sec = doc.sections[0]
            content_w = sec.page_width - sec.left_margin - sec.right_margin
        except Exception:
            content_w = 5486400

        lines = md_text.split('\n')
        i = 0
        is_first_header = True

        while i < len(lines):
            line = lines[i]
            trimmed = line.strip()
            if not trimmed:
                i += 1
                continue

            # Xử lý Markdown table
            if trimmed.startswith('|') and '|' in trimmed[1:]:
                table_lines = []
                while i < len(lines) and lines[i].strip().startswith('|') and '|' in lines[i].strip()[1:]:
                    table_lines.append(lines[i].strip())
                    i += 1

                raw_rows = []
                for tl in table_lines:
                    parts = tl.split('|')[1:-1]
                    raw_rows.append([p.strip().replace(r'\|', '|') for p in parts])

                content_rows = [r for r in raw_rows if not all(c.replace('-', '').strip() == '' for c in r if c)]
                if content_rows:
                    col_count = max(len(r) for r in content_rows)
                    normalized_rows = [r + [''] * (col_count - len(r)) for r in content_rows]
                    tbl = doc.add_table(rows=len(normalized_rows), cols=col_count)
                    tbl.autofit = False
                    ns = nsdecls('w')
                    borders_xml = f'<w:tblBorders {ns}><w:top w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:left w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:bottom w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:right w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:insideH w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/></w:tblBorders>'
                    tbl._tbl.tblPr.append(parse_xml(borders_xml))

                    col_widths = []
                    if col_count == 2:
                        col_widths = [int(content_w * 0.22), content_w - int(content_w * 0.22)]
                    else:
                        col_widths = [content_w // col_count] * col_count

                    for r_idx, row in enumerate(normalized_rows):
                        for c_idx, cell_str in enumerate(row):
                            cell = tbl.cell(r_idx, c_idx)
                            cell.width = col_widths[c_idx] if c_idx < len(col_widths) else (content_w // col_count)
                            if r_idx == 0:
                                cell._tc.get_or_add_tcPr().append(parse_xml(f'<w:shd {ns} w:fill="E2E8F0"/>'))
                            cell_text = cell_str.replace('<br/>', '\n')
                            p = cell.paragraphs[0]
                            p.paragraph_format.space_before = Pt(3.5)
                            p.paragraph_format.space_after = Pt(3.5)
                            p.paragraph_format.line_spacing = 1.15
                            if r_idx == 0:
                                add_inline_runs(p, cell_text, default_size=Pt(9.5))
                                for run in p.runs:
                                    run.bold = True
                            else:
                                add_inline_runs(p, cell_text, default_size=Pt(9.5))
                continue

            if trimmed.startswith('# ') and is_first_header:
                p = doc.add_paragraph()
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                p.paragraph_format.space_before = Pt(0)
                p.paragraph_format.space_after = Pt(4)
                add_inline_runs(p, trimmed[2:].strip(), default_color=COLOR_PRIMARY, default_size=Pt(16))
                for run in p.runs:
                    run.bold = True
                is_first_header = False
            elif is_first_header == False and trimmed.startswith('*') and trimmed.endswith('*') and i <= 3:
                p = doc.add_paragraph()
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                p.paragraph_format.space_before = Pt(0)
                p.paragraph_format.space_after = Pt(14)
                add_inline_runs(p, trimmed, default_size=Pt(10))
            elif trimmed.startswith('# ') or trimmed.startswith('## ') or trimmed.startswith('### '):
                level_prefix = trimmed.split(' ')[0]
                h_text = trimmed[len(level_prefix):].strip()
                p = doc.add_paragraph()
                p.paragraph_format.space_before = Pt(12)
                p.paragraph_format.space_after = Pt(4)
                add_inline_runs(p, h_text, default_color=COLOR_PRIMARY, default_size=Pt(12.5))
                for run in p.runs:
                    run.bold = True
            elif trimmed.startswith('- ') or trimmed.startswith('* '):
                has_bullet_style = 'List Bullet' in [s.name for s in doc.styles]
                if has_bullet_style:
                    p = doc.add_paragraph(style='List Bullet')
                    p.paragraph_format.space_before = Pt(1.5)
                    p.paragraph_format.space_after = Pt(2.5)
                    p.paragraph_format.line_spacing = 1.15
                    add_inline_runs(p, trimmed[2:].strip(), default_size=Pt(10))
                else:
                    p = doc.add_paragraph()
                    p.paragraph_format.left_indent = Inches(0.25)
                    p.paragraph_format.first_line_indent = Inches(-0.15)
                    p.paragraph_format.space_before = Pt(1.5)
                    p.paragraph_format.space_after = Pt(2.5)
                    p.paragraph_format.line_spacing = 1.15
                    r_bullet = p.add_run('•  ')
                    r_bullet.bold = True
                    r_bullet.font.name = 'Arial'
                    r_bullet.font.size = Pt(10)
                    add_inline_runs(p, trimmed[2:].strip(), default_size=Pt(10))
            elif re.match(r'^\d+\.\s+', trimmed):
                match = re.match(r'^(\d+\.)\s+(.*)$', trimmed)
                num_str = match.group(1)
                rest_text = match.group(2)
                p = doc.add_paragraph()
                p.paragraph_format.left_indent = Inches(0.25)
                p.paragraph_format.space_before = Pt(2.5)
                p.paragraph_format.space_after = Pt(3.5)
                p.paragraph_format.line_spacing = 1.15
                r_num = p.add_run(num_str + '  ')
                r_num.bold = True
                r_num.font.name = 'Arial'
                r_num.font.size = Pt(10)
                add_inline_runs(p, rest_text, default_size=Pt(10))
            else:
                p = doc.add_paragraph()
                p.paragraph_format.space_before = Pt(2)
                p.paragraph_format.space_after = Pt(3)
                p.paragraph_format.line_spacing = 1.15
                add_inline_runs(p, trimmed, default_size=Pt(10))
            i += 1

        doc.save(target_path)
    except Exception as e:
        sys.stderr.write(f'PDF_DOCX_ERROR: {e}\n')
        sys.exit(1)

if __name__ == '__main__':
    save_pdf_docx(sys.argv[1])
''';
        final proc = await Process.start('python3', ['-c', pyScript, tempDocx]);
        proc.stdin.write(_contentController.text);
        await proc.stdin.close();
        final exitCode = await proc.exitCode;
        if (exitCode == 0 && File(tempDocx).existsSync()) {
          final targetDir = p.dirname(_loadedDocPath!);
          await Process.run('libreoffice', ['--headless', '--convert-to', 'pdf', '--outdir', targetDir, tempDocx]);
          try {
            File(tempDocx).deleteSync();
          } catch (_) {}
          final convPdf = p.join(targetDir, '${p.basenameWithoutExtension(tempDocx)}.pdf');
          if (File(convPdf).existsSync() && convPdf != _loadedDocPath!) {
            File(convPdf).renameSync(_loadedDocPath!);
          }
        }
      } else {
        await file.writeAsString(_contentController.text);
      }

      await widget.chat.setScopeForCurrentSession(
        widget.chat.currentSessionScope,
        docFiles: widget.chat.currentSessionDocFiles,
      );

      if (reloadPreview) {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await _loadFileContent(_loadedDocPath!);
      }

      if (mounted && showToast) {
        AppToast.success(context, 'Đã lưu thành công nội dung tệp ${p.basename(_loadedDocPath!)}');
      }
    } catch (e) {
      if (mounted && showToast) {
        AppToast.error(context, 'Lỗi khi lưu tệp: $e');
      }
      rethrow;
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _modifyContentWithAi() async {
    final prompt = _aiPromptController.text.trim();
    if (prompt.isEmpty) {
      AppToast.info(context, 'Vui lòng nhập yêu cầu chỉnh sửa cho AI');
      return;
    }
    if (_loadedDocPath == null) return;

    setState(() => _isAiModifying = true);
    final originalContent = _contentController.text;
    try {
      final fileName = p.basename(_loadedDocPath!);
      final serverProvider = context.read<ServerProvider>();
      final fullAiPrompt = '''
Bạn là trợ lý AI chuyên chỉnh sửa và nâng cấp nội dung tài liệu kỹ thuật.
YÊU CẦU CỦA NGƯỜI DÙNG: $prompt

TÀI LIỆU CẦN SỬA: $fileName
DƯỚI ĐÂY LÀ TOÀN BỘ NỘI DUNG HIỆN TẠI CỦA TÀI LIỆU:
=== NỘI DUNG GỐC BẮT ĐẦU ===
${_contentController.text}
=== NỘI DUNG GỐC KẾT THÚC ===

HÃY XUẤT RA TOÀN BỘ NỘI DUNG MỚI ĐÃ ĐƯỢC CHỈNH SỬA HOÀN CHỈNH THEO YÊU CẦU TRÊN.
LƯU Ý: Chỉ xuất đúng nội dung tài liệu cuối cùng để ghi đè vào tệp, không kèm lời chào hỏi hay giải thích rườm rà.
''';

      final completer = Completer<String>();
      final replyBuf = StringBuffer();
      bool hasStreamedFirstToken = false;

      _api.streamChatMessage(
        sessionId: widget.chat.currentSession?.id ?? 'doc_editor_${DateTime.now().millisecondsSinceEpoch}',
        message: fullAiPrompt,
        model: serverProvider.currentAiModel,
        workingDir: widget.chat.currentSessionScope,
        onToken: (tok) {
          replyBuf.write(tok);
          if (mounted) {
            setState(() {
              if (!hasStreamedFirstToken) {
                hasStreamedFirstToken = true;
                _isEditMode = true;
              }
              _contentController.text = replyBuf.toString();
            });
          }
        },
        onStatus: (_) {},
        onTool: (_) {},
        onDone: (full) {
          if (!completer.isCompleted) {
            completer.complete(full.isNotEmpty ? full : replyBuf.toString());
          }
        },
        onError: (err) {
          if (!completer.isCompleted) {
            completer.completeError(err);
          }
        },
      );

      final newContent = (await completer.future).trim();
      if (newContent.isNotEmpty) {
        setState(() {
          _contentController.text = newContent;
          _aiPromptController.clear();
          _isEditMode = false;
        });
        await _saveDirectContent(showToast: false);
        if (mounted) {
          AppToast.success(context, 'AI đã cập nhật và đồng bộ realtime tài liệu: $fileName');
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _contentController.text = originalContent;
        });
        AppToast.error(context, 'Lỗi khi gọi AI chỉnh sửa: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isAiModifying = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final docs = widget.chat.currentSessionDocFiles;
    final currentDocName = _loadedDocPath != null ? p.basename(_loadedDocPath!) : 'Tài liệu';

    return Container(
      color: AppColors.bgDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Top Panel Header (Tab bar tài liệu + Nút đóng)
          Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: const BoxDecoration(
              color: AppColors.sidebarBg,
              border: Border(bottom: BorderSide(color: AppColors.borderDark, width: 1)),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: AppColors.accentCyan.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Icon(Icons.description_rounded, size: 16, color: AppColors.accentCyan),
                ),
                const SizedBox(width: 8),
                const Text(
                  'TÀI LIỆU SCOPE',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 0.6, color: AppColors.primaryLight),
                ),
                const SizedBox(width: 12),

                // Danh sách tab tài liệu (Hỗ trợ kéo thả chuột trái - phải, cuộn chuột, trackpad mượt mà)
                Expanded(
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(
                      dragDevices: {
                        PointerDeviceKind.touch,
                        PointerDeviceKind.mouse,
                        PointerDeviceKind.trackpad,
                        PointerDeviceKind.stylus,
                        PointerDeviceKind.unknown,
                      },
                    ),
                    child: SingleChildScrollView(
                      controller: _docTabsScrollController,
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                      child: Row(
                        children: docs.map((docPath) {
                          final name = p.basename(docPath);
                          final isSel = docPath == widget.selectedDocPath;
                          final ext = p.extension(docPath).toLowerCase();
                          Color docColor = AppColors.accentCyan;
                          if (ext == '.pdf') docColor = Colors.redAccent;
                          if (ext == '.docx' || ext == '.doc') docColor = Colors.blueAccent;

                          return InkWell(
                            onTap: () => widget.onSelectDoc(docPath),
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              margin: const EdgeInsets.only(right: 6),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: isSel ? AppColors.cardBg : Colors.transparent,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: isSel ? AppColors.accentCyan : AppColors.borderDark.withValues(alpha: 0.5),
                                  width: isSel ? 1.2 : 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.article_rounded, size: 13, color: isSel ? docColor : AppColors.textDim),
                                  const SizedBox(width: 6),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 160),
                                    child: Text(
                                      name,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                                        color: isSel ? AppColors.textWhite : AppColors.textMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ),

                const SizedBox(width: 8),

                // Nút đóng sidebar tài liệu
                Tooltip(
                  message: 'Đóng cột Tài liệu',
                  child: IconButton(
                    icon: const Icon(Icons.close_rounded, size: 16, color: AppColors.textMuted),
                    hoverColor: AppColors.danger.withValues(alpha: 0.2),
                    onPressed: widget.onClose,
                  ),
                ),
              ],
            ),
          ),

          // 2. Nội dung xem & sửa tài liệu
          Expanded(
            child: _isLoadingContent
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(_errorMessage!, style: const TextStyle(color: AppColors.danger)),
                        ),
                      )
                    : Column(
                        children: [
                          // Thanh trạng thái file
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            color: AppColors.cardBg,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    _renderedPageImages.isNotEmpty && !_isEditMode
                                        ? 'Đang xem: $currentDocName • ${_renderedPageImages.length} trang chuẩn gốc'
                                        : 'Đang xem: $currentDocName • ${_contentController.text.length} ký tự',
                                    style: const TextStyle(fontSize: 11, color: AppColors.textDim, fontFamily: 'monospace'),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                // Nút Chuyển chế độ Xem trang in chuẩn xác / Soạn thảo thô
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 32),
                                    fixedSize: const Size.fromHeight(32),
                                    side: BorderSide(color: _isEditMode ? AppColors.accentCyan : AppColors.borderDark, width: 0.8),
                                    backgroundColor: _isEditMode ? AppColors.accentCyan.withValues(alpha: 0.12) : null,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                  ),
                                  icon: Icon(
                                    _isEditMode ? Icons.auto_stories_rounded : Icons.edit_note_rounded,
                                    size: 14,
                                    color: _isEditMode ? AppColors.accentCyan : AppColors.textBody,
                                  ),
                                  label: Text(
                                    _isEditMode ? 'Xem trang in gốc' : 'Chỉnh sửa thô',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _isEditMode ? AppColors.accentCyan : AppColors.textBody,
                                      fontWeight: _isEditMode ? FontWeight.bold : FontWeight.normal,
                                    ),
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _isEditMode = !_isEditMode;
                                    });
                                  },
                                ),
                              ],
                            ),
                          ),

                          // Vùng hiển thị/soạn thảo văn bản
                          Expanded(
                            child: Container(
                              color: const Color(0xFF131920),
                              padding: _renderedPageImages.isNotEmpty && !_isEditMode
                                  ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
                                  : const EdgeInsets.all(16),
                              child: _isEditMode
                                  ? TextField(
                                      controller: _contentController,
                                      maxLines: null,
                                      expands: true,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        color: AppColors.textWhite,
                                        fontFamily: 'monospace',
                                        height: 1.5,
                                      ),
                                      decoration: const InputDecoration(
                                        border: InputBorder.none,
                                        hintText: 'Nội dung tài liệu trống...',
                                        hintStyle: TextStyle(color: AppColors.textDim),
                                      ),
                                    )
                                  : _renderedPageImages.isNotEmpty
                                      // Chế độ xem trang in gốc chuẩn xác tuyệt đối 100%
                                      ? ListView.builder(
                                          itemCount: _renderedPageImages.length,
                                          padding: const EdgeInsets.only(bottom: 24),
                                          itemBuilder: (context, idx) {
                                            final pageImg = _renderedPageImages[idx];
                                            return Container(
                                              margin: const EdgeInsets.only(bottom: 20),
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                borderRadius: BorderRadius.circular(4),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: Colors.black.withValues(alpha: 0.5),
                                                    blurRadius: 10,
                                                    offset: const Offset(0, 4),
                                                  ),
                                                ],
                                              ),
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                                children: [
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                                    color: const Color(0xFF202634),
                                                    child: Row(
                                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                      children: [
                                                        Text(
                                                          'Trang ${idx + 1} / ${_renderedPageImages.length}',
                                                          style: const TextStyle(
                                                            fontSize: 10,
                                                            color: AppColors.accentCyan,
                                                            fontWeight: FontWeight.bold,
                                                            fontFamily: 'monospace',
                                                          ),
                                                        ),
                                                        const Text(
                                                          'Định dạng gốc chuẩn xác',
                                                          style: TextStyle(
                                                            fontSize: 9.5,
                                                            color: AppColors.textDim,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  ClipRRect(
                                                    borderRadius: const BorderRadius.only(
                                                      bottomLeft: Radius.circular(4),
                                                      bottomRight: Radius.circular(4),
                                                    ),
                                                    child: Image.file(
                                                      File(pageImg),
                                                      key: ValueKey('$pageImg-${File(pageImg).existsSync() ? File(pageImg).lastModifiedSync().millisecondsSinceEpoch : 0}'),
                                                      fit: BoxFit.fitWidth,
                                                      errorBuilder: (context, error, stackTrace) => Container(
                                                        height: 200,
                                                        color: const Color(0xFF1E2633),
                                                        alignment: Alignment.center,
                                                        child: const Text('Không thể tải trang', style: TextStyle(color: AppColors.danger)),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          },
                                        )
                                      : SelectionArea(
                                          child: SingleChildScrollView(
                                            child: MarkdownBody(
                                              data: _contentController.text.isNotEmpty
                                                  ? _contentController.text
                                                  : '*Nội dung tài liệu trống*',
                                              extensionSet: md.ExtensionSet.gitHubWeb,
                                              styleSheet: MarkdownStyleSheet(
                                                h1: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.accentCyan, height: 1.4),
                                                h2: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppColors.primaryLight, height: 1.4),
                                                h3: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: AppColors.textWhite, height: 1.3),
                                                p: const TextStyle(fontSize: 13, color: AppColors.textWhite, height: 1.6),
                                                strong: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.textWhite),
                                                em: const TextStyle(fontStyle: FontStyle.italic, color: AppColors.primaryLight),
                                                code: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppColors.accentCyan, backgroundColor: Color(0xFF1B222D)),
                                                codeblockPadding: const EdgeInsets.all(10),
                                                codeblockDecoration: BoxDecoration(
                                                  color: const Color(0xFF1E2633),
                                                  borderRadius: BorderRadius.circular(4),
                                                  border: Border.all(color: AppColors.borderDark),
                                                ),
                                                tableBorder: TableBorder.all(color: AppColors.borderDark, width: 0.8),
                                                tableHead: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.primaryLight, fontSize: 12),
                                                tableBody: const TextStyle(color: AppColors.textWhite, fontSize: 12),
                                                tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                tableColumnWidth: const FlexColumnWidth(),
                                                blockquote: const TextStyle(fontSize: 12.5, color: AppColors.textMuted, fontStyle: FontStyle.italic),
                                                blockquoteDecoration: BoxDecoration(
                                                  color: AppColors.cardBg,
                                                  border: const Border(left: BorderSide(color: AppColors.accentCyan, width: 3)),
                                                  borderRadius: BorderRadius.circular(2),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                            ),
                          ),

                          // 3. Khung thao tác tài liệu (Input prompt ở trên, 2 nút Lưu file & AI Sửa ở dưới)
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: const BoxDecoration(
                              color: AppColors.sidebarBg,
                              border: Border(top: BorderSide(color: AppColors.borderDark, width: 1)),
                            ),
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.cardBg,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: AppColors.borderDark, width: 1),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // Hàng tiêu đề gợi ý
                                  const Row(
                                    children: [
                                      Icon(Icons.auto_fix_high_rounded, size: 14, color: AppColors.accentCyan),
                                      SizedBox(width: 6),
                                      Text(
                                        'Yêu cầu chỉnh sửa nội dung bằng AI',
                                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  // Input prompt nằm ở trên (trong suốt, không background, không border)
                                  TextField(
                                    controller: _aiPromptController,
                                    maxLines: 2,
                                    minLines: 1,
                                    style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                                    decoration: const InputDecoration(
                                      hintText: 'VD: Bổ sung đặc tả API login, định dạng lại bảng biểu, dịch sang tiếng Anh...',
                                      hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                                      filled: false,
                                      isDense: true,
                                      contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                    ),
                                    onSubmitted: (_) => _modifyContentWithAi(),
                                  ),
                                  const SizedBox(height: 8),
                                  // 2 nút nằm cạnh nhau ở dưới
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      // Nút Lưu file
                                      ElevatedButton.icon(
                                        style: ElevatedButton.styleFrom(
                                          minimumSize: const Size(0, 32),
                                          fixedSize: const Size.fromHeight(32),
                                          backgroundColor: AppColors.primary,
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                        ),
                                        icon: _isSaving
                                            ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.white))
                                            : const Icon(Icons.save_rounded, size: 14),
                                        label: Text(_isSaving ? 'Đang lưu...' : 'Lưu file', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                        onPressed: _isSaving ? null : _saveDirectContent,
                                      ),
                                      const SizedBox(width: 8),
                                      // Nút AI Sửa
                                      ElevatedButton.icon(
                                        style: ElevatedButton.styleFrom(
                                          minimumSize: const Size(0, 32),
                                          fixedSize: const Size.fromHeight(32),
                                          backgroundColor: AppColors.accentCyan.withValues(alpha: 0.2),
                                          foregroundColor: AppColors.accentCyan,
                                          side: const BorderSide(color: AppColors.accentCyan),
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                        ),
                                        icon: _isAiModifying
                                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accentCyan))
                                            : const Icon(Icons.bolt_rounded, size: 14),
                                        label: Text(
                                          _isAiModifying ? 'AI đang sửa...' : 'AI Sửa',
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                        ),
                                        onPressed: _isAiModifying ? null : _modifyContentWithAi,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
          ),
        ],
      ),
    );
  }
}

class _ScopeDocsListDialog extends StatefulWidget {
  final ChatProvider chat;

  const _ScopeDocsListDialog({required this.chat});

  @override
  State<_ScopeDocsListDialog> createState() => _ScopeDocsListDialogState();
}

class _ScopeDocsListDialogState extends State<_ScopeDocsListDialog> {
  final Set<String> _updatingDocs = {};

  Future<void> _updateDocContent(String docPath) async {
    final file = File(docPath);
    if (!file.existsSync()) {
      AppToast.error(context, 'Tệp tin không tồn tại trên đĩa: ${p.basename(docPath)}');
      return;
    }

    final targetExt = p.extension(docPath).toLowerCase().replaceAll('.', '');
    final allowedExts = <String>{
      if (targetExt.isNotEmpty) targetExt,
      'docx', 'doc', 'pdf', 'txt', 'md', 'json', 'yaml', 'yml', 'sql', 'html', 'xml', 'csv'
    }.toList();

    try {
      final initialDir = file.parent.existsSync() ? file.parent.path : null;
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: 'Chọn file mới để cập nhật nội dung cho ${p.basename(docPath)}',
        initialDirectory: initialDir,
        type: FileType.custom,
        allowedExtensions: allowedExts,
      );

      if (result != null && result.files.single.path != null) {
        final newFilePath = result.files.single.path!;
        final newFile = File(newFilePath);

        if (!newFile.existsSync()) {
          if (mounted) AppToast.error(context, 'Tệp nguồn không tồn tại');
          return;
        }

        setState(() {
          _updatingDocs.add(docPath);
        });

        // Đọc bytes từ file mới và ghi đè vào file tài liệu đích
        final bytes = await newFile.readAsBytes();
        await file.writeAsBytes(bytes, flush: true);

        // Kích hoạt cập nhật scope để hệ thống nạp lại chỉ thị tài liệu mới
        await widget.chat.setScopeForCurrentSession(
          widget.chat.currentSessionScope,
          docFiles: widget.chat.currentSessionDocFiles,
        );

        if (mounted) {
          setState(() {
            _updatingDocs.remove(docPath);
          });
          AppToast.success(context, 'Đã cập nhật nội dung thành công cho: ${p.basename(docPath)}');
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _updatingDocs.remove(docPath);
        });
        AppToast.error(context, 'Lỗi cập nhật tệp tin: $e');
      }
    }
  }

  String _getFileSizeString(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        final bytes = f.lengthSync();
        if (bytes < 1024) return '$bytes B';
        if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
        return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
      }
    } catch (_) {}
    return 'Không rõ';
  }

  String _getFileModifiedString(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        final dt = f.lastModifiedSync();
        return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')} ${dt.day}/${dt.month}/${dt.year}';
      }
    } catch (_) {}
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final docs = widget.chat.currentSessionDocFiles;

    return TaduDialog(
      minWidth: 580,
      maxWidth: 680,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: AppColors.accentCyan.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Icon(Icons.description_rounded, color: AppColors.accentCyan, size: 18),
          ),
          const SizedBox(width: 10),
          const Text('Danh Sách Tài Liệu Thuộc Scope'),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: AppColors.accentCyan.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${docs.length}',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.accentCyan),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 600,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.bgDark,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.borderDark),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline_rounded, size: 16, color: AppColors.accentCyan),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Các file tài liệu (docx, pdf, txt, md...) này được cung cấp trực tiếp vào bối cảnh làm việc của Agent trong Scope: ${widget.chat.currentSessionScope ?? "Cục bộ"}',
                      style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (docs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text('Không có tài liệu nào trong Scope này', style: TextStyle(color: AppColors.textDim)),
                ),
              )
            else
              Container(
                constraints: const BoxConstraints(maxHeight: 360),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.borderDark, width: 0.8),
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: docs.length,
                  separatorBuilder: (_, _) => const Divider(height: 1, color: AppColors.borderDark),
                  itemBuilder: (context, idx) {
                    final docPath = docs[idx];
                    final fileName = p.basename(docPath);
                    final ext = p.extension(docPath).toLowerCase();
                    final exists = File(docPath).existsSync();
                    final isUpdating = _updatingDocs.contains(docPath);
                    final sizeStr = _getFileSizeString(docPath);
                    final modStr = _getFileModifiedString(docPath);

                    IconData docIcon = Icons.description_rounded;
                    Color iconColor = AppColors.accentCyan;

                    if (ext == '.pdf') {
                      docIcon = Icons.picture_as_pdf_rounded;
                      iconColor = Colors.redAccent;
                    } else if (ext == '.docx' || ext == '.doc') {
                      docIcon = Icons.article_rounded;
                      iconColor = Colors.blueAccent;
                    } else if (ext == '.md' || ext == '.txt') {
                      docIcon = Icons.text_snippet_rounded;
                      iconColor = Colors.tealAccent;
                    }

                    return Container(
                      color: idx.isEven ? AppColors.cardBg : AppColors.sidebarBg,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: iconColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Center(
                              child: Icon(docIcon, size: 18, color: iconColor),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        fileName,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.textWhite,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (!exists)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: AppColors.danger.withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(3),
                                        ),
                                        child: const Text('Tệp bị mất', style: TextStyle(fontSize: 10, color: AppColors.danger)),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '$sizeStr ${modStr.isNotEmpty ? "• Cập nhật: $modStr" : ""} • $docPath',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textMuted,
                                    fontFamily: 'monospace',
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          // Nút Cập nhật nội dung file
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary.withValues(alpha: 0.15),
                              foregroundColor: AppColors.primaryLight,
                              side: const BorderSide(color: AppColors.primary, width: 0.8),
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                            ),
                            icon: isUpdating
                                ? const SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(strokeWidth: 1.5, color: AppColors.primaryLight),
                                  )
                                : const Icon(Icons.sync_rounded, size: 14),
                            label: Text(
                              isUpdating ? 'Đang ghi...' : 'Cập nhật nội dung',
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
                            ),
                            onPressed: isUpdating ? null : () => _updateDocContent(docPath),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: AppColors.borderDark),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
          ),
          onPressed: () => Navigator.pop(context),
          child: const Text('Đóng', style: TextStyle(color: AppColors.textBody)),
        ),
      ],
    );
  }
}

class _ScopePickerDialog extends StatefulWidget {
  final String? currentScope;
  final List<String> currentDocFiles;
  final void Function(String? scope, List<String> docFiles) onSelect;

  const _ScopePickerDialog({
    required this.currentScope,
    this.currentDocFiles = const [],
    required this.onSelect,
  });

  @override
  State<_ScopePickerDialog> createState() => _ScopePickerDialogState();
}

class _ScopePickerDialogState extends State<_ScopePickerDialog> {
  final ApiService _api = ApiService();
  final StorageService _storage = StorageService();
  late final TextEditingController _controller;
  final FocusNode _dialogFocusNode = FocusNode();
  List<String> _suggestions = [];
  List<String> _recentScopes = [];
  List<String> _selectedDocs = [];
  bool _isLoading = false;
  int _selectedIndex = 0;
  Timer? _debounce;

  static List<String> get _presets {
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
    final list = <String>[];
    if (home.isNotEmpty) {
      list.add(home);
      final doc = '$home/Documents';
      final proj = '$home/Projects';
      final dl = '$home/Downloads';
      if (Directory(doc).existsSync() && !list.contains(doc)) list.add(doc);
      if (Directory(proj).existsSync() && !list.contains(proj)) list.add(proj);
      if (Directory(dl).existsSync() && !list.contains(dl)) list.add(dl);
    }
    return list;
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentScope ?? '');
    _selectedDocs = List<String>.from(widget.currentDocFiles);
    _dialogFocusNode.onKeyEvent = _handleDialogKeyEvent;
    _loadRecentScopes();
    _loadSuggestions(_controller.text);
  }

  Future<void> _loadRecentScopes() async {
    final list = await _storage.getRecentScopes();
    if (mounted) {
      setState(() {
        _recentScopes = list;
      });
    }
  }

  Future<void> _removeRecentScope(String path) async {
    await _storage.removeRecentScope(path);
    await _loadRecentScopes();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _dialogFocusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _handleDialogKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      if (_suggestions.isNotEmpty) {
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          setState(() {
            _selectedIndex = (_selectedIndex + 1) % _suggestions.length;
            _controller.text = _suggestions[_selectedIndex];
            _controller.selection = TextSelection.fromPosition(TextPosition(offset: _controller.text.length));
          });
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          setState(() {
            _selectedIndex = (_selectedIndex - 1 + _suggestions.length) % _suggestions.length;
            _controller.text = _suggestions[_selectedIndex];
            _controller.selection = TextSelection.fromPosition(TextPosition(offset: _controller.text.length));
          });
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          if (_selectedIndex >= 0 && _selectedIndex < _suggestions.length) {
            final val = _suggestions[_selectedIndex];
            widget.onSelect(val, _selectedDocs);
            Navigator.pop(context);
            return KeyEventResult.handled;
          }
        }
      }
    }
    return KeyEventResult.ignored;
  }

  void _loadSuggestions(String query) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () async {
      setState(() => _isLoading = true);
      final list = await _api.listDirectories(prefix: query.trim());
      if (mounted) {
        setState(() {
          _suggestions = list;
          _selectedIndex = 0;
          _isLoading = false;
        });
      }
    });
  }

  Future<void> _pickLocalDirectory() async {
    try {
      final initialDir = _controller.text.isNotEmpty && Directory(_controller.text).existsSync()
          ? _controller.text
          : (Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '/');

      final String? selectedDirectory = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Chọn thư mục dự án cục bộ (Local Scope)',
        initialDirectory: initialDir,
      );

      if (selectedDirectory != null && selectedDirectory.isNotEmpty) {
        setState(() {
          _controller.text = selectedDirectory;
        });
        _loadSuggestions(selectedDirectory);
      }
    } catch (_) {}
  }

  Future<void> _pickDocFiles() async {
    try {
      final initialDir = _controller.text.isNotEmpty && Directory(_controller.text).existsSync()
          ? _controller.text
          : (Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '/');

      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        dialogTitle: 'Chọn các tệp tài liệu cho Scope dự án',
        initialDirectory: initialDir,
        type: FileType.custom,
        allowedExtensions: [
          'md',
          'txt',
          'pdf',
          'doc',
          'docx',
          'json',
          'yaml',
          'yml',
          'sql',
          'html',
          'xml',
          'csv',
        ],
      );

      if (result != null && result.paths.isNotEmpty) {
        final validPaths = result.paths
            .where((p) => p != null && p.trim().isNotEmpty)
            .cast<String>()
            .toList();

        if (validPaths.isNotEmpty) {
          setState(() {
            for (final path in validPaths) {
              if (!_selectedDocs.contains(path)) {
                _selectedDocs.add(path);
              }
            }
          });
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final isCompactMobile = MediaQuery.sizeOf(context).width < 600;

    final browseDirButton = ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.cardBg,
        side: const BorderSide(color: AppColors.primary),
        minimumSize: const Size(0, 34),
        fixedSize: const Size.fromHeight(34),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
      ),
      icon: const Icon(Icons.drive_folder_upload_rounded, size: 14, color: AppColors.primaryLight),
      label: const Text('Duyệt máy tính...', style: TextStyle(fontSize: 11.5, color: AppColors.primaryLight)),
      onPressed: _pickLocalDirectory,
    );

    final pickDocsButton = ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.cardBg,
        side: const BorderSide(color: AppColors.accentCyan),
        minimumSize: const Size(0, 34),
        fixedSize: const Size.fromHeight(34),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
      ),
      icon: const Icon(Icons.note_add_rounded, size: 14, color: AppColors.accentCyan),
      label: const Text(
        'Chọn nhiều file...',
        style: TextStyle(fontSize: 11.5, color: AppColors.accentCyan),
      ),
      onPressed: _pickDocFiles,
    );

    final scopeDocsHeading = Row(
      mainAxisSize: isCompactMobile ? MainAxisSize.max : MainAxisSize.min,
      children: [
        const Icon(Icons.menu_book_rounded, size: 14, color: AppColors.accentCyan),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'Tài liệu dự án đính kèm (Scope Docs):',
            maxLines: isCompactMobile ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: AppColors.textWhite,
            ),
          ),
        ),
        if (_selectedDocs.isNotEmpty) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: AppColors.accentCyan.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              '${_selectedDocs.length}',
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.bold,
                color: AppColors.accentCyan,
              ),
            ),
          ),
        ],
      ],
    );

    return TaduDialog(
      minWidth: 560,
      maxWidth: 660,
      title: Row(
        children: [
          const Icon(Icons.folder_open_rounded, color: AppColors.primaryLight, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isCompactMobile ? 'Phạm Vi Thư Mục (Scope)' : 'Phạm Vi Thư Mục Làm Việc Cục Bộ (Scope)',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: isCompactMobile ? double.infinity : 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isCompactMobile) ...[
              const Text(
                'Giới hạn phạm vi thao tác của AI Agent trong thư mục này trên máy tính:',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted, height: 1.35),
              ),
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: browseDirButton),
            ] else
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Giới hạn phạm vi thao tác của AI Agent trong thư mục này trên máy tính:',
                      style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                    ),
                  ),
                  const SizedBox(width: 10),
                  browseDirButton,
                ],
              ),
            const SizedBox(height: 10),

            // Recent Scopes History Section
            if (_recentScopes.isNotEmpty) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Row(
                      children: [
                        Icon(Icons.history_rounded, size: 12, color: AppColors.accentCyan),
                        SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Lịch sử thư mục đã làm việc:',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: AppColors.accentCyan,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    onTap: () async {
                      await _storage.clearRecentScopes();
                      await _loadRecentScopes();
                    },
                    borderRadius: BorderRadius.circular(3),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: Text(
                        'Xóa lịch sử',
                        style: TextStyle(fontSize: 10, color: AppColors.textMuted),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _recentScopes.map((scopePath) {
                  final isSelected = _controller.text.trim() == scopePath;
                  return Container(
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primary.withValues(alpha: 0.22)
                          : AppColors.cardBg,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: isSelected ? AppColors.primaryLight : AppColors.borderDark,
                        width: 1,
                      ),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () {
                          _controller.text = scopePath;
                          _loadSuggestions(scopePath);
                        },
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.folder_special_rounded,
                                size: 12,
                                color: isSelected ? AppColors.primaryLight : AppColors.accentCyan,
                              ),
                              const SizedBox(width: 4),
                              ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: isCompactMobile ? 220 : 320),
                                child: Text(
                                  scopePath,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 11,
                                    color: isSelected ? AppColors.primaryLight : AppColors.textBody,
                                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              InkWell(
                                onTap: () => _removeRecentScope(scopePath),
                                borderRadius: BorderRadius.circular(3),
                                child: const Padding(
                                  padding: EdgeInsets.all(1),
                                  child: Icon(Icons.close_rounded, size: 12, color: AppColors.textMuted),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
            ],

            // Quick preset chips
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _presets.map((preset) {
                final isSelected = _controller.text.trim() == preset;
                return InkWell(
                  onTap: () {
                    _controller.text = preset;
                    _loadSuggestions(preset);
                  },
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primary.withValues(alpha: 0.2)
                          : AppColors.cardBg,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: isSelected ? AppColors.primary : AppColors.borderDark,
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.folder_rounded,
                          size: 12,
                          color: isSelected ? AppColors.primaryLight : AppColors.accentCyan,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          preset,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: isSelected ? AppColors.primaryLight : AppColors.textBody,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 12),

            // Input with auto-complete
            TextField(
              controller: _controller,
              focusNode: _dialogFocusNode,
              onChanged: _loadSuggestions,
              decoration: InputDecoration(
                hintText: isCompactMobile
                    ? 'Nhập đường dẫn thư mục dự án...'
                    : 'Nhập đường dẫn thư mục cục bộ, dùng ↑ ↓ Enter để chọn...',
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                suffixIcon: _isLoading
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primaryLight),
                        ),
                      )
                    : (_controller.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () {
                              _controller.clear();
                              _loadSuggestions('');
                            },
                          )
                        : null),
              ),
            ),
            const SizedBox(height: 10),

            // Suggestions List
            Container(
              height: isCompactMobile ? 150 : 180,
              decoration: BoxDecoration(
                color: AppColors.bgDark,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.borderDark),
              ),
              child: _suggestions.isEmpty
                  ? Center(
                      child: Text(
                        _isLoading ? 'Đang đọc danh sách thư mục cục bộ...' : 'Không có thư mục con nào',
                        style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _suggestions.length,
                      itemBuilder: (context, idx) {
                        final dir = _suggestions[idx];
                        final isHighlighted = idx == _selectedIndex || _controller.text.trim() == dir;
                        return MouseRegion(
                          onEnter: (_) => setState(() => _selectedIndex = idx),
                          child: InkWell(
                            onTap: () {
                              _controller.text = dir;
                              _loadSuggestions(dir);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: isHighlighted
                                    ? AppColors.primary.withValues(alpha: 0.22)
                                    : Colors.transparent,
                                border: Border(
                                  bottom: const BorderSide(color: AppColors.borderDark, width: 0.5),
                                  left: isHighlighted
                                      ? const BorderSide(color: AppColors.primaryLight, width: 3)
                                      : BorderSide.none,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.folder_rounded,
                                    size: 16,
                                    color: isHighlighted ? AppColors.primaryLight : AppColors.accentCyan,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      dir,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 12,
                                        color: isHighlighted ? AppColors.primaryLight : AppColors.textWhite,
                                        fontWeight: isHighlighted ? FontWeight.bold : FontWeight.normal,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: isHighlighted ? AppColors.primary : AppColors.cardBg,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(color: isHighlighted ? AppColors.primaryLight : AppColors.borderDark),
                                    ),
                                    child: Text(
                                      isHighlighted ? '⏎ Chọn' : 'Chọn',
                                      style: const TextStyle(fontSize: 10, color: AppColors.textWhite, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 14),

            // Section: Scope Documentation Files
            if (isCompactMobile) ...[
              scopeDocsHeading,
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: pickDocsButton),
            ] else
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(child: scopeDocsHeading),
                  const SizedBox(width: 10),
                  pickDocsButton,
                ],
              ),
            const SizedBox(height: 6),
            const Text(
              'Các file được chọn sẽ được tự động nạp vào chỉ thị bối cảnh của Scope để Agent tham chiếu khi làm việc:',
              style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
            ),
            const SizedBox(height: 8),

            if (_selectedDocs.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.bgDark,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.borderDark, width: 0.8),
                ),
                child: const Text(
                  'Chưa chọn file tài liệu nào (Hỗ trợ .md, .txt, .pdf, .json, .yaml, .doc...)',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textMuted, fontStyle: FontStyle.italic),
                ),
              )
            else
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 110),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.bgDark,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.accentCyan.withValues(alpha: 0.4), width: 0.8),
                ),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _selectedDocs.map((docPath) {
                      final fileName = p.basename(docPath);
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                        decoration: BoxDecoration(
                          color: AppColors.cardBg,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: AppColors.accentCyan.withValues(alpha: 0.6)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.description_rounded, size: 12, color: AppColors.accentCyan),
                            const SizedBox(width: 5),
                            ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: isCompactMobile ? 190 : 240),
                              child: Tooltip(
                                message: docPath,
                                child: Text(
                                  fileName,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontFamily: 'monospace',
                                    color: AppColors.textBody,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            InkWell(
                              onTap: () {
                                setState(() {
                                  _selectedDocs.remove(docPath);
                                });
                              },
                              borderRadius: BorderRadius.circular(3),
                              child: const Padding(
                                padding: EdgeInsets.all(1),
                                child: Icon(Icons.close_rounded, size: 12, color: AppColors.danger),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 34),
            fixedSize: const Size.fromHeight(34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () {
            widget.onSelect(null, const []);
            Navigator.pop(context);
          },
          child: const Text('Xóa giới hạn', style: TextStyle(color: AppColors.danger)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 34),
            fixedSize: const Size.fromHeight(34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () {
            final val = _controller.text.trim();
            widget.onSelect(val.isEmpty ? null : val, _selectedDocs);
            Navigator.pop(context);
          },
          child: const Text('Áp dụng Scope'),
        ),
      ],
    );
  }
}

class CodeElementBuilder extends MarkdownElementBuilder {
  final BuildContext context;
  CodeElementBuilder(this.context);

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    var language = '';
    if (element.attributes['class'] != null) {
      final lg = element.attributes['class'] as String;
      if (lg.startsWith('language-')) {
        language = lg.substring('language-'.length);
      }
    }

    final code = element.textContent;
    final isMultiLine = code.contains('\n') || language.isNotEmpty;

    if (!isMultiLine) {
      final trimmedCode = code.trim();
      final isUrl = RegExp(r'^(https?://|www\.)[^\s]+$').hasMatch(trimmedCode);

      final textWidget = Text(
        code,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 12,
          color: isUrl ? AppColors.accentCyan : AppColors.terminalGreen,
          fontWeight: FontWeight.w600,
          decoration: isUrl ? TextDecoration.underline : TextDecoration.none,
          decorationColor: AppColors.accentCyan,
        ),
      );

      if (isUrl) {
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => _ChatScreenState._openExternalUrl(context, trimmedCode),
            child: Tooltip(
              message: 'Nhấp để mở liên kết trong trình duyệt: $trimmedCode',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: AppColors.codeBg,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.accentCyan.withValues(alpha: 0.4)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.open_in_new_rounded, size: 12, color: AppColors.accentCyan),
                    const SizedBox(width: 4),
                    textWidget,
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        decoration: BoxDecoration(
          color: AppColors.codeBg,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AppColors.borderDark),
        ),
        child: textWidget,
      );
    }

    return _CodeBlockWidget(
      code: code.trim(),
      language: language.trim(),
    );
  }
}

class _CodeBlockWidget extends StatefulWidget {
  final String code;
  final String language;

  const _CodeBlockWidget({required this.code, required this.language});

  @override
  State<_CodeBlockWidget> createState() => _CodeBlockWidgetState();
}

class _CodeBlockWidgetState extends State<_CodeBlockWidget> {
  bool _copied = false;
  bool _isExpanded = false;

  void _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (mounted) {
      setState(() => _copied = true);
      AppToast.success(context, 'Đã sao chép vào bộ nhớ tạm!');
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    }
  }

  void _runCommand() {
    final chat = context.read<ChatProvider>();
    final serverProvider = context.read<ServerProvider>();
    final workingDir = chat.currentSession?.workingDirScope;
    final server = serverProvider.selectedServer;

    showDialog(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.12),
      builder: (ctx) => _CommandRunnerModal(
        command: widget.code,
        workingDir: workingDir,
        server: server,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cleanLg = widget.language.toLowerCase().trim();
    
    // Danh sách ngôn ngữ thuần mã nguồn / cấu hình không phải lệnh thực thi terminal
    const nonExecutableLangs = {
      'dart', 'flutter', 'javascript', 'js', 'typescript', 'ts', 'jsx', 'tsx',
      'python', 'py', 'java', 'c', 'cpp', 'csharp', 'cs', 'go', 'golang', 'rust', 'rs',
      'html', 'css', 'scss', 'sass', 'json', 'yaml', 'yml', 'xml', 'sql', 'php',
      'kotlin', 'kt', 'swift', 'ruby', 'rb', 'scala', 'r', 'markdown', 'md', 'text', 'txt'
    };

    const shellLangs = {
      'bash', 'sh', 'shell', 'zsh', 'cmd', 'terminal', 'powershell', 'ps1', 'env'
    };

    bool isRunnable = false;
    if (shellLangs.contains(cleanLg)) {
      isRunnable = true;
    } else if (nonExecutableLangs.contains(cleanLg)) {
      isRunnable = false;
    } else if (cleanLg.isEmpty) {
      // Trường hợp không khai báo language: kiểm tra cú pháp dòng lệnh phổ biến
      final trimmed = widget.code.trim();
      if (trimmed.startsWith('\$ ') ||
          trimmed.startsWith('# ') ||
          trimmed.startsWith('sudo ') ||
          trimmed.startsWith('npm ') ||
          trimmed.startsWith('npx ') ||
          trimmed.startsWith('pnpm ') ||
          trimmed.startsWith('yarn ') ||
          trimmed.startsWith('docker ') ||
          trimmed.startsWith('git ') ||
          trimmed.startsWith('systemctl ') ||
          trimmed.startsWith('apt ') ||
          trimmed.startsWith('apt-get ') ||
          trimmed.startsWith('curl ') ||
          trimmed.startsWith('wget ') ||
          trimmed.startsWith('pip ') ||
          trimmed.startsWith('python3 ') ||
          trimmed.startsWith('flutter ')) {
        isRunnable = true;
      }
    }

    final IconData langIcon;
    if (isRunnable) {
      langIcon = Icons.terminal_rounded;
    } else if (cleanLg == 'json' || cleanLg == 'yaml' || cleanLg == 'yml' || cleanLg == 'xml') {
      langIcon = Icons.data_object_rounded;
    } else {
      langIcon = Icons.code_rounded;
    }

    final lineCount = '\n'.allMatches(widget.code).length + 1;
    final isVeryLong = lineCount > 40 || widget.code.length > 2500;
    final trimmedCode = widget.code.trim();
    final isUrlBlock = RegExp(r'^(https?://|www\.)[^\s]+$').hasMatch(trimmedCode);
    final langLabel = widget.language.isNotEmpty
        ? widget.language.toUpperCase()
        : (isUrlBlock ? 'LINK' : (isRunnable ? 'BASH' : 'CODE'));

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF070B14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0xFF1E293B)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: const BoxDecoration(
              color: Color(0xFF0F172A),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(4),
                topRight: Radius.circular(4),
              ),
              border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
            ),
            child: Row(
              children: [
                Icon(langIcon, size: 13, color: AppColors.primaryLight),
                const SizedBox(width: 6),
                Text(
                  langLabel,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 10.5,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primaryLight,
                    letterSpacing: 0.5,
                  ),
                ),
                if (lineCount > 1) ...[
                  const SizedBox(width: 8),
                  Text(
                    '($lineCount dòng)',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: AppColors.textDim,
                    ),
                  ),
                ],
                const Spacer(),
                if (isRunnable) ...[
                  Tooltip(
                    message: 'Chạy lệnh',
                    child: InkWell(
                      onTap: _runCommand,
                      borderRadius: BorderRadius.circular(4),
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 16,
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                  ),
                    const SizedBox(width: 2),
                  ],
                if (isUrlBlock) ...[
                  Tooltip(
                    message: 'Mở liên kết trong trình duyệt',
                    child: InkWell(
                      onTap: () => _ChatScreenState._openExternalUrl(context, trimmedCode),
                      borderRadius: BorderRadius.circular(4),
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(
                          Icons.open_in_new_rounded,
                          size: 15,
                          color: AppColors.accentCyan,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
                Tooltip(
                  message: _copied ? 'Đã sao chép' : 'Sao chép',
                  child: InkWell(
                    onTap: _copy,
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        _copied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 15,
                        color: _copied ? AppColors.accent : AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (isVeryLong && !_isExpanded) ? 360.0 : double.infinity,
            ),
            child: SingleChildScrollView(
              physics: (isVeryLong && !_isExpanded) ? const ClampingScrollPhysics() : const NeverScrollableScrollPhysics(),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Text(
                  widget.code,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: isRunnable ? const Color(0xFF4ADE80) : AppColors.textBody,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ),
          if (isVeryLong)
            InkWell(
              onTap: () {
                setState(() {
                  _isExpanded = !_isExpanded;
                });
              },
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 5),
                decoration: const BoxDecoration(
                  color: Color(0xFF0F172A),
                  border: Border(top: BorderSide(color: Color(0xFF1E293B))),
                ),
                alignment: Alignment.center,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      _isExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                      size: 14,
                      color: AppColors.accentCyan,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isExpanded ? 'Thu gọn code' : 'Mở rộng toàn bộ ($lineCount dòng)',
                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: AppColors.accentCyan),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CommandRunnerModal extends StatefulWidget {
  final String command;
  final String? workingDir;
  final ServerModel? server;

  const _CommandRunnerModal({
    required this.command,
    this.workingDir,
    this.server,
  });

  @override
  State<_CommandRunnerModal> createState() => _CommandRunnerModalState();
}

class _CommandRunnerModalState extends State<_CommandRunnerModal> {
  final StringBuffer _logs = StringBuffer();
  final ScrollController _scrollController = ScrollController();
  Process? _localProcess;
  SSHClient? _sshClient;
  bool _isRunning = false;
  bool _isMinimized = false;
  bool _isMaximized = false;

  @override
  void initState() {
    super.initState();
    _startExecution();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _startExecution() async {
    setState(() {
      _isRunning = true;
      _logs.clear();
    });

    final isLocal = widget.server == null ||
        widget.server!.name == 'Local Machine' ||
        widget.server!.name == 'Local' ||
        widget.server!.name == 'localhost' ||
        widget.server!.serverIp == '127.0.0.1';

    if (isLocal) {
      try {
        final home = Platform.environment['HOME'] ?? (Platform.isLinux ? '/home/yenai' : '');
        final env = Map<String, String>.from(Platform.environment);
        final extraPaths = <String>[
          '$home/.gemini/antigravity-cli/bin',
          '$home/.local/go/bin',
          '$home/.local/bin',
          '$home/bin',
          '$home/.cargo/bin',
          '$home/.bun/bin',
          '/usr/local/sbin',
          '/usr/local/bin',
          '/usr/sbin',
          '/usr/bin',
          '/sbin',
          '/bin',
          '/snap/bin',
        ];
        final nvmDir = Directory('$home/.nvm/versions/node');
        if (nvmDir.existsSync()) {
          try {
            for (final dir in nvmDir.listSync()) {
              final binPath = '${dir.path}/bin';
              if (Directory(binPath).existsSync()) {
                extraPaths.add(binPath);
              }
            }
          } catch (_) {}
        }
        final currentPath = env['PATH'] ?? '';
        final fullPath = '${extraPaths.join(':')}:$currentPath';
        env['PATH'] = fullPath;
        if (home.isNotEmpty) env['HOME'] = home;

        String effectiveDir = widget.workingDir ?? Directory.current.path;
        if (!Directory(effectiveDir).existsSync()) {
          effectiveDir = Directory.current.path;
        }

        _logs.writeln('[Local]: $effectiveDir');
        _logs.writeln('\$ ${widget.command}\n');
        setState(() {});

        final fullCommand = 'export PATH="$fullPath"; [ -f "\$HOME/.nvm/nvm.sh" ] && . "\$HOME/.nvm/nvm.sh" 2>/dev/null; ${widget.command}';
        final process = await Process.start(
          'bash',
          ['-c', fullCommand],
          workingDirectory: effectiveDir,
          environment: env,
          runInShell: true,
        );
        _localProcess = process;

        process.stdout.transform(utf8.decoder).listen((data) {
          if (!mounted) return;
          setState(() {
            _logs.write(data);
          });
          _scrollToBottom();
        });

        process.stderr.transform(utf8.decoder).listen((data) {
          if (!mounted) return;
          setState(() {
            _logs.write(data);
          });
          _scrollToBottom();
        });

        final code = await process.exitCode.timeout(
          const Duration(minutes: 5),
          onTimeout: () {
            try {
              process.kill(ProcessSignal.sigkill);
            } catch (_) {}
            return -999;
          },
        );
        if (!mounted) return;
        setState(() {
          _isRunning = false;
          if (code == -999) {
            _logs.writeln('\n[Hết thời gian chờ]: Lệnh đã tự động dừng sau 5 phút.');
          } else {
            _logs.writeln('\n[Hoàn tất]: Tiến trình kết thúc ($code)');
          }
        });
        _scrollToBottom();
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _isRunning = false;
          _logs.writeln('\n[Lỗi thực thi]: $e');
        });
      }
    } else {
      // Remote SSH execution
      try {
        _logs.writeln('🖥️ [Máy chủ ${widget.server!.name}]: Khởi chạy SSH...');
        _logs.writeln('\$ ${widget.command}\n');
        setState(() {});

        final sshService = NativeSshService();
        final client = await sshService.getClient(server: widget.server!);
        _sshClient = client;

        String remoteCmd = widget.command;
        if (widget.workingDir != null && widget.workingDir!.isNotEmpty) {
          remoteCmd = 'cd ${widget.workingDir} && ${widget.command}';
        }

        final session = await client.execute(remoteCmd);

        session.stdout.listen((data) {
          if (!mounted) return;
          setState(() {
            _logs.write(utf8.decode(data, allowMalformed: true));
          });
          _scrollToBottom();
        });

        session.stderr.listen((data) {
          if (!mounted) return;
          setState(() {
            _logs.write(utf8.decode(data, allowMalformed: true));
          });
          _scrollToBottom();
        });

        await session.done;
        client.close();
        if (!mounted) return;
        setState(() {
          _isRunning = false;
          _logs.writeln('\n[Hoàn tất]: Lệnh SSH đã xong.');
        });
        _scrollToBottom();
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _isRunning = false;
          _logs.writeln('\n[Lỗi SSH]: $e');
        });
      }
    }
  }

  void _stopExecution() {
    try {
      _localProcess?.kill(ProcessSignal.sigkill);
      _localProcess = null;
    } catch (_) {}
    try {
      _sshClient?.close();
      _sshClient = null;
    } catch (_) {}
    setState(() {
      _isRunning = false;
      _logs.writeln('\n[Đã dừng bởi người dùng]');
    });
  }

  void _copyLogs() async {
    await Clipboard.setData(ClipboardData(text: _logs.toString()));
    if (mounted) {
      AppToast.success(context, 'Đã sao chép toàn bộ log!');
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    try {
      _localProcess?.kill();
    } catch (_) {}
    try {
      _sshClient?.close();
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLocal = widget.server == null ||
        widget.server!.name == 'Local Machine' ||
        widget.server!.name == 'Local' ||
        widget.server!.name == 'localhost' ||
        widget.server!.serverIp == '127.0.0.1';

    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;

    final double dialogWidth = _isMaximized
        ? (screenWidth * 0.85).clamp(600.0, 900.0)
        : (_isMinimized ? 380.0 : 500.0);
    final double dialogHeight = _isMaximized
        ? (screenHeight * 0.8).clamp(450.0, 650.0)
        : (_isMinimized ? 44.0 : 310.0);

    return Dialog(
      alignment: _isMaximized ? Alignment.center : Alignment.bottomLeft,
      insetPadding: _isMaximized
          ? const EdgeInsets.all(24)
          : const EdgeInsets.only(left: 20, bottom: 20),
      backgroundColor: const Color(0xFF090D16),
      elevation: 20,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: const BorderSide(color: Color(0xFF30363D), width: 1.2),
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeInOut,
        width: dialogWidth,
        height: dialogHeight,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Column(
            children: [
              // Header Bar (always visible)
              Container(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: const BoxDecoration(
                  color: Color(0xFF161B22),
                  border: Border(bottom: BorderSide(color: Color(0xFF30363D))),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.terminal_rounded, size: 15, color: AppColors.accentCyan),
                    const SizedBox(width: 7),
                    Text(
                      _isMinimized ? 'Console: ${widget.command}' : 'Console Runner',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textWhite,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: (isLocal ? AppColors.accent : AppColors.primaryLight).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        isLocal ? 'Local' : (widget.server?.name ?? 'Server'),
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          color: isLocal ? AppColors.accent : AppColors.primaryLight,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (_isRunning) ...[
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: AppColors.accentCyan,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      const Text(
                        'Đang chạy',
                        style: TextStyle(fontSize: 10, color: AppColors.accentCyan, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(width: 8),
                    ],
                    // Minimize / Restore Toggle
                    InkWell(
                      onTap: () {
                        setState(() {
                          _isMinimized = !_isMinimized;
                          if (_isMinimized) _isMaximized = false;
                        });
                      },
                      borderRadius: BorderRadius.circular(4),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _isMinimized ? Icons.open_in_full_rounded : Icons.remove_rounded,
                          size: 14,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    if (!_isMinimized) ...[
                      const SizedBox(width: 4),
                      // Maximize / Normalize Toggle
                      InkWell(
                        onTap: () {
                          setState(() {
                            _isMaximized = !_isMaximized;
                          });
                        },
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            _isMaximized ? Icons.close_fullscreen_rounded : Icons.crop_square_rounded,
                            size: 14,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    // Close Button
                    InkWell(
                      onTap: () => Navigator.pop(context),
                      borderRadius: BorderRadius.circular(4),
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(Icons.close_rounded, size: 16, color: AppColors.textMuted),
                      ),
                    ),
                  ],
                ),
              ),

              // Body content (only rendered when NOT minimized)
              if (!_isMinimized) ...[
                // Command banner
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  color: const Color(0xFF0F172A),
                  child: Text(
                    '\$ ${widget.command.replaceAll('\n', ' && ')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: Color(0xFF67E8F9),
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),

                // Console output stream
                Expanded(
                  child: Container(
                    color: const Color(0xFF070A10),
                    padding: const EdgeInsets.all(10),
                    child: SelectionArea(
                      child: SingleChildScrollView(
                        controller: _scrollController,
                        child: Text(
                          _logs.toString().isNotEmpty ? _logs.toString() : 'Đang chuẩn bị...',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: Color(0xFFE2E8F0),
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Footer Actions
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: const BoxDecoration(
                    color: Color(0xFF161B22),
                    border: Border(top: BorderSide(color: Color(0xFF30363D))),
                  ),
                  child: Row(
                    children: [
                      InkWell(
                        onTap: _logs.isNotEmpty ? _copyLogs : null,
                        borderRadius: BorderRadius.circular(4),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF21262D),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: const Color(0xFF30363D)),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.copy_rounded, size: 11, color: AppColors.textBody),
                              SizedBox(width: 4),
                              Text('Chép Log', style: TextStyle(fontSize: 10.5, color: AppColors.textBody)),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (_isRunning)
                        InkWell(
                          onTap: _stopExecution,
                          borderRadius: BorderRadius.circular(4),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppColors.danger.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AppColors.danger.withValues(alpha: 0.6)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.stop_rounded, size: 12, color: AppColors.danger),
                                SizedBox(width: 4),
                                Text('Dừng', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: AppColors.danger)),
                              ],
                            ),
                          ),
                        )
                      else
                        InkWell(
                          onTap: _startExecution,
                          borderRadius: BorderRadius.circular(4),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AppColors.primaryLight.withValues(alpha: 0.6)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.refresh_rounded, size: 12, color: AppColors.primaryLight),
                                SizedBox(width: 4),
                                Text('Chạy lại', style: TextStyle(fontSize: 10.5, color: AppColors.primaryLight)),
                              ],
                            ),
                          ),
                        ),
                      const Spacer(),
                      InkWell(
                        onTap: () => Navigator.pop(context),
                        borderRadius: BorderRadius.circular(4),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF21262D),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'Đóng',
                            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentQuestionItem extends StatefulWidget {
  final String question;
  final ChatSessionModel session;
  final VoidCallback onTap;
  final VoidCallback onCopy;
  final VoidCallback onReAsk;

  const _RecentQuestionItem({
    required this.question,
    required this.session,
    required this.onTap,
    required this.onCopy,
    required this.onReAsk,
  });

  @override
  State<_RecentQuestionItem> createState() => _RecentQuestionItemState();
}

class _RecentQuestionItemState extends State<_RecentQuestionItem> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final textColor = _isHovered ? AppColors.accentCyan : AppColors.textBody;

    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          margin: const EdgeInsets.only(top: 4, bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Tooltip(
                  message: 'Cuộn tới câu hỏi này',
                  waitDuration: const Duration(milliseconds: 400),
                  child: Text(
                    widget.question,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: textColor,
                      height: 1.35,
                      fontWeight: _isHovered ? FontWeight.w500 : FontWeight.normal,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              // Copy Button
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                hoverColor: Colors.transparent,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                icon: Icon(
                  Icons.copy_rounded,
                  size: 11.5,
                  color: _isHovered ? AppColors.textWhite : AppColors.textDim,
                ),
                tooltip: 'Sao chép câu hỏi',
                onPressed: widget.onCopy,
              ),
              const SizedBox(width: 2),
              // Re-ask Button
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                hoverColor: Colors.transparent,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                icon: const Icon(
                  Icons.replay_rounded,
                  size: 12,
                  color: AppColors.primaryLight,
                ),
                tooltip: 'Hỏi lại câu này ngay',
                onPressed: widget.onReAsk,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dialog chọn NHIỀU máy chủ (multi-select) để liên kết với phiên chat.
/// Mỗi server được tick sẽ cung cấp cho Agent một công cụ SSH riêng
/// (execute_server_command_<ten>) nhằm kết nối dự án local với các server đó.
class _MultiServerPickerDialog extends StatefulWidget {
  final List<ServerModel> servers;
  final List<String> initialSelected;

  const _MultiServerPickerDialog({
    required this.servers,
    required this.initialSelected,
  });

  @override
  State<_MultiServerPickerDialog> createState() => _MultiServerPickerDialogState();
}

class _MultiServerPickerDialogState extends State<_MultiServerPickerDialog> {
  late final Set<String> _selected;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    // Chi giu cac gia tri khop dung may chur trong danh sach, loai bo
    // leftover nhu 'Local Machine' de bo dem "N da chon" luon chinh xac.
    _selected = widget.initialSelected
        .where((v) => widget.servers.any((s) => s.name == v || s.id == v || s.serverIp == v))
        .toSet();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<ServerModel> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.servers;
    return widget.servers
        .where((s) =>
            s.name.toLowerCase().contains(q) ||
            s.serverIp.toLowerCase().contains(q))
        .toList();
  }

  bool _isSelected(ServerModel s) =>
      _selected.contains(s.name) ||
      _selected.contains(s.id) ||
      _selected.contains(s.serverIp);

  void _toggle(ServerModel s) {
    setState(() {
      if (_isSelected(s)) {
        _selected.remove(s.name);
        _selected.remove(s.id);
        _selected.remove(s.serverIp);
      } else {
        _selected.add(s.name);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final remoteServers = widget.servers
        .where((s) => s.serverIp != '127.0.0.1' && s.serverIp != 'localhost')
        .toList();

    return Dialog(
      backgroundColor: AppColors.cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: AppColors.borderDark),
      ),
      child: Container(
        width: 460,
        constraints: const BoxConstraints(maxHeight: 520),
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                const Icon(Icons.dns_rounded, size: 18, color: AppColors.primaryLight),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Liên kết máy chủ SSH cho phiên này',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 16, color: AppColors.textMuted),
                  onPressed: () => Navigator.pop(context, null),
                  splashRadius: 16,
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Chọn một hoặc nhiều máy chủ. Agent sẽ nhận công cụ SSH riêng cho từng máy để kết nối, đối chiếu và triển khai.',
              style: TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
            const SizedBox(height: 12),
            // Search
            TextField(
              controller: _searchCtrl,
              style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
              decoration: InputDecoration(
                hintText: 'Tìm theo tên hoặc IP...',
                hintStyle: const TextStyle(fontSize: 11, color: AppColors.textDim),
                prefixIcon: const Icon(Icons.search_rounded, size: 16, color: AppColors.textDim),
                isDense: true,
                filled: true,
                fillColor: AppColors.bgDark,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(4),
                  borderSide: const BorderSide(color: AppColors.borderDark),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(4),
                  borderSide: const BorderSide(color: AppColors.borderDark),
                ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            // Select all / clear
            Row(
              children: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      for (final s in remoteServers) {
                        _selected.add(s.name);
                      }
                    });
                  },
                  child: const Text('Chọn tất cả', style: TextStyle(fontSize: 11, color: AppColors.primaryLight)),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => setState(() => _selected.clear()),
                  child: const Text('Bỏ chọn hết', style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
                ),
                const Spacer(),
                Text(
                  '${_selected.length} đã chọn',
                  style: const TextStyle(fontSize: 11, color: AppColors.accent),
                ),
              ],
            ),
            const SizedBox(height: 4),
            // List
            Flexible(
              child: remoteServers.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(
                          'Chưa có máy chủ nào trong cấu hình.\nThêm máy chủ ở mục "Quản lý máy chủ".',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: _filtered.length,
                      itemBuilder: (ctx, i) {
                        final s = _filtered[i];
                        final sel = _isSelected(s);
                        return InkWell(
                          onTap: () => _toggle(s),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                            decoration: BoxDecoration(
                              color: sel ? AppColors.primary.withValues(alpha: 0.12) : Colors.transparent,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: Checkbox(
                                    value: sel,
                                    onChanged: (_) => _toggle(s),
                                    activeColor: AppColors.primary,
                                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                const Icon(Icons.dns_rounded, size: 16, color: AppColors.primaryLight),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        s.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                                      ),
                                      Text(
                                        '${s.sshUser}@${s.serverIp}:${s.sshPort}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 10.5, color: AppColors.textMuted),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 12),
            // Actions
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context, null),
                  child: const Text('Hủy', style: TextStyle(color: AppColors.textMuted)),
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.check_rounded, size: 15),
                  label: const Text('Áp dụng'),
                  onPressed: () => Navigator.pop(context, _selected.toList()),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
