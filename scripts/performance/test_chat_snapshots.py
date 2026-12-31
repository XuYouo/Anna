"""The same instrument must work before and after moving the chat libraries."""
from pathlib import Path
import tarfile
import tempfile
import unittest

from chat_snapshots import extract_git_lib, stage_imports


class ChatSnapshotTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.ui = Path(directory.name)
        self.current = "chat/widgets/chat_widgets"
        self.legacy = "features/home/pages/chat/widgets/chat_widgets"
        self.probe = f"import 'package:ui/{self.current}.dart';"
        self.target = self.ui / f"lib/{self.current}.dart"

    def test_old_snapshot_adds_only_the_requested_export(self):
        old = self.ui / f"lib/{self.legacy}.dart"
        old.parent.mkdir(parents=True)
        old.write_text("class ChatMessageList {}")
        self.assertEqual(stage_imports(self.ui, self.probe), {self.current: self.legacy})
        self.assertEqual(self.target.read_text(), f"export 'package:ui/{self.legacy}.dart';\n")
        self.assertEqual(old.read_text(), "class ChatMessageList {}")
        self.assertEqual(set(self.ui.rglob("*.dart")), {old, self.target})

    def test_current_snapshot_preserves_the_actual_source(self):
        self.target.parent.mkdir(parents=True)
        self.target.write_text("class ChatMessageList {}")
        self.assertEqual(stage_imports(self.ui, self.probe), {})
        self.assertEqual(self.target.read_text(), "class ChatMessageList {}")

    def test_missing_source_fails_before_compilation(self):
        with self.assertRaisesRegex(SystemExit, "Snapshot provides neither"):
            stage_imports(self.ui, self.probe)
        self.assertFalse(self.target.exists())

    def test_archive_validation_precedes_extraction_for_both_probes(self):
        for name, kind in (("../outside.dart", tarfile.REGTYPE), ("link.dart", tarfile.SYMTYPE)):
            with self.subTest(name=name):
                path = self.ui / "source.tar"
                with tarfile.open(path, "w") as archive:
                    archive.addfile(tarfile.TarInfo("first.dart"))
                    entry = tarfile.TarInfo(name)
                    entry.type = kind
                    archive.addfile(entry)
                with tarfile.open(path) as archive, self.assertRaises(ValueError):
                    extract_git_lib(archive, self.ui)
                self.assertFalse((self.ui / "first.dart").exists())


if __name__ == "__main__":
    unittest.main()
