import '../auth/authorization.dart';
import '../audit/audit_service.dart';
import '../common/types.dart';
import '../users/user.dart';
import '../database/postgres_user_repository.dart';
import '../auth/auth_service.dart';

/// Administrative operations (ADMIN role only).
class AdminService {
  final UserRepository users;
  final PostgresUserRepository? postgresUsers;
  final RefreshTokenRepository refreshTokens;
  final AuditService audit;

  AdminService({
    required this.users,
    this.postgresUsers,
    required this.refreshTokens,
    required this.audit,
  });

  /// Suspend a user and revoke all active sessions.
  Future<void> suspendUser({
    required User caller,
    required String targetUserId,
    String? reason,
  }) async {
    Authorization.requireAdmin(caller);

    final target = await users.findById(targetUserId);

    if (target == null) {
      throw const AppException(
        code: ErrorCodes.notFound,
        message: 'User not found',
        statusCode: 404,
      );
    }

    if (postgresUsers != null) {
      await postgresUsers!.suspendUser(targetUserId);
    } else {
      await users.update(
        target.copyWith(
          status: UserStatus.suspended,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    }

    // Revoke all sessions to force logout.
    await refreshTokens.revokeAllForUser(targetUserId);

    await audit.record(
      actorUserId: caller.id,
      action: 'admin.user.suspend',
      resourceType: 'user',
      resourceId: targetUserId,
      outcome: AuditOutcome.success,
      details: {'reason': reason},
    );
  }

  /// Approve or revoke a trader's DEMO pilot access.
  Future<void> setPilotApproval({
    required User caller,
    required String targetUserId,
    required bool approved,
  }) async {
    Authorization.requireAdmin(caller);

    final target = await users.findById(targetUserId);

    if (target == null) {
      throw const AppException(
        code: ErrorCodes.notFound,
        message: 'User not found',
        statusCode: 404,
      );
    }

    final targetRoles = await users.getRoleNames(targetUserId);

    if (targetRoles.contains('ADMIN')) {
      throw const AppException(
        code: ErrorCodes.forbidden,
        message: 'Administrator pilot access cannot be changed here',
        statusCode: 403,
      );
    }

    if (postgresUsers != null) {
      await postgresUsers!.setPilotApproval(
        targetUserId,
        approved,
      );
    } else {
      // Keep in-memory behavior consistent with PostgreSQL.
      // Never reactivate a suspended account through pilot approval.
      final newStatus = target.status == UserStatus.suspended
          ? UserStatus.suspended
          : target.status == UserStatus.deleted
              ? UserStatus.deleted
              : approved
                  ? UserStatus.active
                  : UserStatus.pending;

      await users.update(
        target.copyWith(
          pilotApproved: approved,
          status: newStatus,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    }

    // Revoking pilot access invalidates existing sessions.
    if (!approved) {
      await refreshTokens.revokeAllForUser(targetUserId);
    }

    await audit.record(
      actorUserId: caller.id,
      action: approved ? 'admin.user.pilot_approve' : 'admin.user.pilot_revoke',
      resourceType: 'user',
      resourceId: targetUserId,
      outcome: AuditOutcome.success,
    );
  }

  /// Paginated user directory for administrators only.
  Future<({List<User> users, int total})> listUsers({
    required User caller,
    String? emailContains,
    String? status,
    int limit = 50,
    int offset = 0,
  }) async {
    Authorization.requireAdmin(caller);

    return users.listUsers(
      emailContains: emailContains,
      status: status,
      limit: limit,
      offset: offset,
    );
  }

  /// Recent audit events for administrators only.
  Future<List<AuditEvent>> listAuditEvents({
    required User caller,
    int limit = 50,
    String? actorUserId,
  }) async {
    Authorization.requireAdmin(caller);

    final lim = limit.clamp(1, 200);

    return audit.listRecent(
      limit: lim,
      actorUserId: actorUserId,
    );
  }
}
