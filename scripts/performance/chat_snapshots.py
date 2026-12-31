"""Freeze Flutter sources for the chat, keyboard and timeline benchmarks."""
import argparse
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import tarfile
from urllib.parse import urljoin

ROOT = Path(__file__).resolve().parents[2]


def extract_git_lib(archive, destination):
    """Extract only regular source files/directories, including on Python 3.9."""
    root = destination.resolve()
    members = archive.getmembers()
    for member in members:
        name = PurePosixPath(member.name)
        if name.is_absolute() or ".." in name.parts:
            raise ValueError("Source archive contains an unsafe member path")
        if not member.isfile() and not member.isdir():
            raise ValueError("Source archive must contain only files and directories")
        try:
            (root / member.name).resolve().relative_to(root)
        except ValueError:
            raise ValueError("Source archive escapes the snapshot directory")
    for member in members:
        path = root / member.name
        if member.isdir():
            path.mkdir(parents=True, exist_ok=True)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            source = archive.extractfile(member)
            if source is None:
                raise ValueError("Source archive file has no contents")
            with source, path.open("wb") as target:
                shutil.copyfileobj(source, target)


# Old revisions expose these declarations through Android page libraries.
# Add forwarding exports only inside an isolated snapshot, keeping the probe
# identical on both sides without shipping any of those aliases in the app.
_LEGACY_PATHS = {
    "chat/composer/chat_input_area": "features/home/pages/command_overlay/widgets/chat_input_area",
    "chat/runtime/chat_conversation_runtime_coordinator":
        "features/home/pages/chat/services/chat_conversation_runtime_coordinator",
    "chat/widgets/chat_widgets": "features/home/pages/chat/widgets/chat_widgets",
    "chat/messages/observable_chat_message_list": "features/home/pages/chat/chat_page_models",
    "chat/timeline/chat_message_list": "features/home/pages/chat/widgets/chat_widgets",
    "chat/widgets/message_bubble": "features/home/pages/command_overlay/widgets/message_bubble",
}


def stage_imports(ui, probe):
    exports = {}
    for current, old in _LEGACY_PATHS.items():
        target = ui / f"lib/{current}.dart"
        if target.exists() or f"package:ui/{current}.dart" not in probe:
            continue
        if not (ui / f"lib/{old}.dart").is_file():
            raise SystemExit(f"Snapshot provides neither {current} nor {old}")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(f"export 'package:ui/{old}.dart';\n")
        exports[current] = old
    return exports


def _copy_dependencies(ui, config_file, config):
    for name in ("pubspec.yaml", "pubspec.lock", "l10n.yaml", "analysis_options.yaml",
                 ".flutter-plugins-dependencies"):
        source = ROOT / "ui" / name
        if source.exists():
            shutil.copyfile(source, ui / name)
    for name in ("assets", "shaders"):
        (ui / name).symlink_to(ROOT / "ui" / name, target_is_directory=True)
    copied = json.loads(json.dumps(config))
    for package in copied["packages"]:
        package["rootUri"] = (
            ui.as_uri() + "/" if package["name"] == "ui"
            else urljoin(config_file.as_uri(), package["rootUri"])
        )
    (ui / ".dart_tool").mkdir()
    (ui / ".dart_tool/package_config.json").write_text(json.dumps(copied, indent=2))
    graph = config_file.with_name("package_graph.json")
    if graph.exists():
        shutil.copyfile(graph, ui / ".dart_tool/package_graph.json")


def freeze_sources(output, baseline):
    relative = output.relative_to(ROOT)
    if not relative.parts or subprocess.run(
        ["git", "check-ignore", "--no-index", "-q", "--", str(relative)], cwd=ROOT
    ).returncode:
        raise SystemExit("Output must be an ignored directory inside this checkout")
    if output.exists() and any(output.iterdir()):
        raise SystemExit("Choose a fresh output directory; never overwrite snapshots/results")
    revision = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", baseline + "^{commit}"],
        cwd=ROOT, text=True,
    ).strip()
    config_file = ROOT / "ui/.dart_tool/package_config.json"
    config = json.loads(config_file.read_text())
    sources = {}
    for label in ("baseline", "after"):
        ui = output / label / "ui"
        ui.mkdir(parents=True)
        if label == "baseline":
            archive = subprocess.check_output(["git", "archive", f"{revision}:ui/lib"], cwd=ROOT)
            (ui / "lib").mkdir()
            with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
                extract_git_lib(tar, ui / "lib")
        else:
            shutil.copytree(ROOT / "ui/lib", ui / "lib")
        source_hashes = {
            str(path.relative_to(ui)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted((ui / "lib").rglob("*")) if path.is_file()
        }
        _copy_dependencies(ui, config_file, config)
        sources[label] = {"libSha256": source_hashes, "source": str(ui)}
    before = sources["baseline"]["libSha256"]
    after = sources["after"]["libSha256"]
    changed = [path for path in sorted(before.keys() | after.keys()) if before.get(path) != after.get(path)]
    return {"baselineCommit": revision, "sources": sources, "changedDartFiles": changed}


def prepare_profile(name, package, probe):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True)
    parser.add_argument("--baseline", default="HEAD")
    args = parser.parse_args()
    output = Path(args.output).resolve()
    manifest = freeze_sources(output, args.baseline)
    data = probe.read_bytes()
    manifest["package"] = package
    manifest["probeSha256"] = hashlib.sha256(data).hexdigest()
    for snapshot in manifest["sources"].values():
        ui = Path(snapshot["source"])
        snapshot["probeExports"] = stage_imports(ui, data.decode())
        (ui / f"lib/{name}_perf_main.dart").write_bytes(data)
        (ui / f".{name}-perf-snapshot").write_text(package + "\n")
    (output / f"{name}-perf.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Prepared {output}; no device access. Changed Dart files: {len(manifest['changedDartFiles'])}")
