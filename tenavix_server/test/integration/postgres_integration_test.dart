import 'dart:io';

import 'package:test/test.dart';
import 'package:tenavix_server/src/auth/auth_service.dart';
import 'package:tenavix_server/src/auth/password_hasher.dart';
import 'package:tenavix_server/src/auth/token_service.dart';
import 'package:tenavix_server/src/audit/audit_service.dart';
import 'package:tenavix_server/src/accounts/account_service.dart';
import 'package:tenavix_server/src/subscriptions/subscription_service.dart';
import 'package:tenavix_server/src/users/admin_service.dart';
import 'package:tenavix_server/src/users/user.dart';
import 'package:tenavix_server/src/common/types.dart';
import 'package:tenavix_server/src/database/postgres_connection.dart';
import 'package:tenavix_server/src/database/postgres_user_repository.dart';
import 'package:tenavix_server/src/database/postgres_account_repository.dart';
import 'package:tenavix_server/src/database/postgres_audit_repository.dart';
import 'package:uuid/uuid.dart';

/// Integration tests against a real PostgreSQL instance.
/// Requires migrations (incl. 004 pending status) and TENAVIX_DB_* env vars.
void main() {
  late PostgresPool pool;
  late AuthService auth;
  late AccountService accounts;
  late SubscriptionService subs;
  late AdminService admin;
  late PostgresUserRepository userRepo;
  late PasswordHasher hasher;

  var poolInitialized = false;
  final uuid = const Uuid();

  setUpAll(() async {
    pool = PostgresPool.fromEnvironment();
    poolInitialized = true;
    final conn = await pool.connection;
    await conn.execute('SELECT 1');
  });

  tearDownAll(() async {
    if (poolInitialized) {
      await pool.close();
    }
  });

  setUp(() {
    userRepo = PostgresUserRepository(pool);
    final tokenRepo = PostgresRefreshTokenRepository(pool);
    final auditRepo = PostgresAuditRepository(pool);
    final audit = AuditService(auditRepo);
    hasher = PasswordHasher();
    auth = AuthService(
      users: userRepo,
      refreshTokens: tokenRepo,
      passwordHasher: hasher,
      tokenService: TokenService(
        jwtSecret: Platform.environment['TENAVIX_JWT_SECRET'] ??
            'integration-test-secret-key-32ch!!',
      ),
      audit: audit,
    );
    final accountRepo = PostgresTradingAccountRepository(pool);
    final licenseRepo = PostgresLicenseRepository(pool);
    final subRepo = PostgresSubscriptionRepository(pool);
    accounts = AccountService(
      accounts: accountRepo,
      licenses: licenseRepo,
      subscriptions: subRepo,
      audit: audit,
    );
    subs = SubscriptionService(
      subscriptions: subRepo,
      accounts: accountRepo,
      audit: audit,
    );
    admin = AdminService(
      users: userRepo,
      postgresUsers: userRepo,
      refreshTokens: tokenRepo,
      audit: audit,
    );
  });

  /// Active ADMIN user (bypasses pending registration for test setup).
  Future<User> seedAdmin() async {
    final now = DateTime.now().toUtc();
    final email = 'admin_${uuid.v4().substring(0, 8)}@example.com';
    final created = await userRepo.create(
      User(
        id: uuid.v4(),
        email: email,
        passwordHash: hasher.hash('securePass123!'),
        status: UserStatus.active,
        createdAt: now,
        updatedAt: now,
        roles: const [],
      ),
    );
    await userRepo.assignRole(created.id, 'ADMIN');
    await userRepo.assignRole(created.id, 'TRADER');
    final roles = await userRepo.getRoleNames(created.id);
    return created.copyWith(roles: roles);
  }

  /// Register (pending) → admin approve → login tokens.
  Future<AuthResult> registerApproved(String email, String password) async {
    final reg = await auth.register(email: email, password: password);
    expect(reg.user.status, UserStatus.pending);
    final adminUser = await seedAdmin();
    await admin.setPilotApproval(
      caller: adminUser,
      targetUserId: reg.user.id,
      approved: true,
    );
    return auth.login(email: email, password: password);
  }

  test('register is pending; login blocked; approve then login', () async {
    final email = 'pg_${DateTime.now().millisecondsSinceEpoch}@example.com';

    final reg = await auth.register(
      email: email,
      password: 'securePass123!',
      fullName: 'PG User',
    );
    expect(reg.user.id, isNotEmpty);
    expect(reg.user.status, UserStatus.pending);
    expect(reg.user.roles, contains('TRADER'));

    // Pending users cannot log in.
    expect(
      () => auth.login(email: email, password: 'securePass123!'),
      throwsA(
        isA<AppException>().having((e) => e.statusCode, 'status', 403),
      ),
    );

    final adminUser = await seedAdmin();
    await admin.setPilotApproval(
      caller: adminUser,
      targetUserId: reg.user.id,
      approved: true,
    );
    final approved = await userRepo.findById(reg.user.id);
    expect(approved?.status, UserStatus.active);
    expect(approved?.pilotApproved, isTrue);

    final AuthResult login =
        await auth.login(email: email, password: 'securePass123!');
    expect(login.user.email, email);
    expect(login.user.status, UserStatus.active);
    expect(login.accessToken, isNotEmpty);
    expect(login.refreshToken, isNotEmpty);
  });

  test('account + license + subscription full flow on PostgreSQL', () async {
    final email = 'pg_acc_${DateTime.now().millisecondsSinceEpoch}@example.com';
    final AuthResult session = await registerApproved(email, 'securePass123!');

    final account = await accounts.registerAccount(
      caller: session.user,
      brokerAccountNumber: '${DateTime.now().millisecondsSinceEpoch}',
      environment: AccountEnvironment.demo,
    );
    expect(account.isDemo, isTrue);

    final list = await accounts.listMyAccounts(session.user);
    expect(list.any((a) => a.id == account.id), isTrue);

    final licenseRepo = PostgresLicenseRepository(pool);
    final license = await licenseRepo.findByAccountId(account.id);
    expect(license, isNotNull);
    expect(license!.licenseKey.startsWith('TNX-'), isTrue);

    var validation = await accounts.validateLicense(
      licenseKey: license.licenseKey,
      brokerAccountNumber: account.brokerAccountNumber,
    );
    expect(validation['subscriptionActive'], isFalse);

    final sub = await subs.activateStandard(
      caller: session.user,
      tradingAccountId: account.id,
    );
    expect(sub.isActive, isTrue);

    validation = await accounts.validateLicense(
      licenseKey: license.licenseKey,
      brokerAccountNumber: account.brokerAccountNumber,
    );
    expect(validation['valid'], isTrue);
    expect(validation['subscriptionActive'], isTrue);
  });

  test('refresh token rotation persists revocation', () async {
    final email = 'pg_ref_${DateTime.now().millisecondsSinceEpoch}@example.com';
    final AuthResult login = await registerApproved(email, 'securePass123!');
    final String oldRefresh = login.refreshToken;

    final AuthResult second = await auth.refresh(refreshToken: oldRefresh);
    expect(second.refreshToken, isNot(equals(oldRefresh)));

    expect(
      () => auth.refresh(refreshToken: oldRefresh),
      throwsA(isA<AppException>()),
    );
  });
}
