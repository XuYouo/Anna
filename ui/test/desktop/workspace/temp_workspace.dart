import 'dart:convert';
import 'dart:io';

import 'package:ui/desktop/workspace/workspace_git.dart';

/// 测试专用临时工作区:一切写入都发生在系统临时目录,
/// 绝不触碰真实仓库/真实工作区。
Future<Directory> createTempWorkspace([String? prefix]) {
  return Directory.systemTemp.createTemp(prefix ?? 'omni_ws_test_');
}

/// 可用的 git 二进制;不存在时由调用方提前 return 跳过测试。
Future<String?> resolveGitBinary() => WorkspaceGit.resolveBinary();

/// 隔离用户全局 git 配置(gpgsign、hooks、alias 等)的环境变量。
///
/// 要求调用方先创建 [globalConfigFile](空文件即可)。
Map<String, String> isolatedGitEnv(String globalConfigFile) => {
  'GIT_CONFIG_GLOBAL': globalConfigFile,
  'GIT_CONFIG_SYSTEM': '/dev/null',
};

/// 创建隔离的临时 Git 仓库(已 init、已配置 user,可直接 add/commit)。
Future<Directory> createTempGitRepo() async {
  final dir = await createTempWorkspace('omni_ws_git_');
  final git = await resolveGitBinary();
  if (git == null) {
    throw StateError('git 不可用,请勿在 git 未安装的环境调用此 helper');
  }
  final globalConfig = File('${dir.path}/.git/config-global');
  final env = isolatedGitEnv(globalConfig.path);
  Future<void> run(List<String> args) async {
    final result = await Process.run(
      git,
      args,
      workingDirectory: dir.path,
      environment: env,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(" ")} 失败: ${result.stderr}');
    }
  }

  await run(['init', '-q', '-b', 'main']);
  // 隔离配置放进 .git/ 里:本身不会出现在 git status 中,避免污染测试。
  // 必须在 init 之后写,此时 .git/ 才存在。
  await globalConfig.writeAsString('');
  await run(['config', 'user.email', 'panel-test@example.com']);
  await run(['config', 'user.name', 'Panel Test']);
  return dir;
}

/// 在临时仓库/目录里递归清理。
Future<void> cleanupTemp(Directory dir) async {
  if (await dir.exists()) {
    await dir.delete(recursive: true);
  }
}
