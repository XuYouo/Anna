import 'package:ui/constants/execution_permissions.dart';

class AuthorizePageArgs {
  final List<String> requiredPermissionIds;

  const AuthorizePageArgs({this.requiredPermissionIds = const <String>[]});

  static const AuthorizePageArgs taskExecution = AuthorizePageArgs(
    requiredPermissionIds: kTaskExecutionRequiredPermissionIds,
  );
}
