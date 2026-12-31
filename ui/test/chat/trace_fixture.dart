import 'package:ui/models/chat_message_model.dart';

List<ChatMessageModel> interleavedTrace(int pairs) => [
  for (int i = pairs - 1; i >= 0; --i) ...[
    ChatMessageModel(
      id: 'text-$i',
      type: 1,
      user: 2,
      content: {'text': 'Step $i **reading** the next file'},
      streamMeta: {'runId': 'run', 'entrySeq': 2 * i + 2, 'isFinal': true},
    ),
    ChatMessageModel.cardMessage(
      {
        'type': 'agent_tool_summary',
        'uiStyle': 'agent_tool',
        'toolType': 'terminal',
        'toolTitle': 'Read $i',
        'argsJson': '{"command":"cat file-$i"}',
        'terminalOutput': 'result ' * 64,
        'status': 'success',
        'toolCallId': 'call-$i',
      },
      id: 'call-$i',
      streamMeta: {'runId': 'run', 'entrySeq': 2 * i + 1, 'isFinal': true},
    ),
  ],
  ChatMessageModel.userMessage('Start', id: 'prompt'),
];
