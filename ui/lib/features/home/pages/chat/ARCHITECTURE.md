# Android chat host

The Android page connects navigation, native services and the chosen conversation to the [shared chat package](../../../../../README.md). Desktop and Web import the shared libraries directly.

## Ownership

- `chat_page.dart` composes page mixins and owns Flutter controllers. `chat_page_lifecycle.dart` applies a thread target and validates its generation after asynchronous work.
- `state/chat_page_mode_state.dart` holds each mode's draft, view preferences and fallback presentation. A reset clears conversation data and retains the relevant view preferences.
- `chat_page_conversation_flow.dart` admits submitted text and attachments, handles local prompts and prepares ACP sessions. `chat_page_agent.dart` resolves the selected Agent and its session. `adapters/` translates remote history and provider configuration into shared models.
- `package:ui/chat/runtime/chat_conversation_runtime_coordinator.dart` owns conversation runtimes and task bindings. Its private extensions handle snapshots, streaming, user input and persistence. `AgentEventReducer` projects official ACP updates.
- `package:ui/chat/messages/` manages identity, ordering and attachment policy. `package:ui/chat/timeline/` builds the scrollable transcript. `cards/`, `widgets/` and `composer/` under `lib/chat/` own their respective presentation logic.

Import shared modules directly from `package:ui/chat/`. Android registers pages in `AppRouterConfig.createRouter`. Native permissions and navigation stay in this host.

## Runtime and rendering

1. Capture the conversation, session and request identity before asynchronous admission. A new send takes its content directly from the submission. An explicit retry retains the chosen user item and gets a new request identity.
2. Persist the admitted user item before transport. Bind the session before sending a prompt. If ownership is lost during preparation, release the reservation and close any newly created unowned session.
3. Project `session/update` by session and item identity. The active host prompt owns session-scoped events without a wire turn ID. Only the official response or transport error can complete that request. A prior snapshot cannot replace newer tool or reply items.
4. `ObservableChatMessageList` delivers content changes to mounted rows. A structure change invalidates the timeline layout. A change to a header or prompt control also updates its host. Text caches carry presentation data only.
5. The timeline keeps a single logical run when rendering multiple lazy rows. Each conversation owns its scroll position. Test both incoming output while following the tail and an older position during pagination.

Run `flutter test --no-pub test/chat test/features/home/pages/chat test/features/home/pages/command_overlay` from `ui/` when changing admission, shared presentation or mode transitions.
