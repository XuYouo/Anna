import 'package:flutter/foundation.dart';

/// The native host installs its recognizer at launch. Unsupported hosts omit
/// the button entirely. Transcripts always enter the normal editable draft.
DesktopDictation? desktopDictation;

abstract interface class DesktopDictation {
  Future<String?> listen(String locale, ValueChanged<String> onPreview);
  Future<void> stop({bool cancel = false});
}
