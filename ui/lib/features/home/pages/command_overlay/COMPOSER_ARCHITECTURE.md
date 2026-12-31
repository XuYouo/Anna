# Composer and command sheet

Android chat, the command sheet and WebUI use `package:ui/chat/composer/chat_input_area.dart`. The desktop editor shares `ChatComposerSurface` and owns its desktop keyboard, completion and paste behavior.

## Input ownership

`chat_composer_state_machine.dart` owns focus, text presence, hover, popup transitions, keyboard phase and primary action eligibility. `_ChatInputAreaStateBase` releases the controllers, nodes and overlay handles that it creates. The draft stays editable during a running turn.

The files below live under `lib/chat/composer/`.

- `chat_input_area_composer.dart` and `chat_input_compact_composer.dart` lay out the editor.
- `chat_input_actions.dart` and `chat_input_compact_actions.dart` implement the primary action and host controls.
- `chat_input_attachments.dart` displays previews and removal actions. The Android picker in `features/home/pages/common/chat_attachment_picker.dart` owns external activity handoff and native URI handling.
- `chat_input_agent_controls.dart` and `chat_input_agent_menus.dart` present the model, effort and permission settings.
- `chat_input_context_usage.dart` and `chat_input_flow_border.dart` render usage and activity.

## Command sheet

`chat_bot_sheet.dart` holds the draft before admission and displays the coordinator's observable messages through `ChatMessageList` afterwards. The sheet watches changes to controls and the active conversation. Mounted message rows receive streaming updates directly. A prompt can start only after successful session binding. Closing the sheet during session creation also closes the late session.

Attachments and external edit payloads make a send eligible with empty text. `chat/messages/chat_attachments.dart` separates references, uploads and archived history. A user send consumes the attachments only after command routing. `chat/messages/chat_link_previews.dart` checks the message identity and source text again after resolving a link.

An authorization return restores the old draft in the editor. Only an explicit send submits a new prompt. Attachments on older messages remain part of the displayed history.

## Interaction checks

- A keyboard opened by another field leaves the composer collapsed.
- Closing the keyboard collapses an empty input, including after cancellation.
- Model and permission controls stay within `TextFieldTapRegion`. Popups prefer space above the keyboard and release their opening state on early return.
- Stopping while `session/new` is pending releases the reservation. A late result cannot submit the old prompt, and the next send must work.
