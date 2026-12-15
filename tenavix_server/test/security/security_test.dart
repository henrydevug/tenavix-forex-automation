import 'package:test/test.dart';
import 'package:tenavix_server/src/auth/auth_service.dart';
import 'package:tenavix_server/src/auth/password_hasher.dart';
import 'package:tenavix_server/src/auth/token_service.dart';
import 'package:tenavix_server/src/auth/authorization.dart';
import 'package:tenavix_server/src/audit/audit_service.dart';
import 'package:tenavix_server/src/accounts/account_service.dart';
import 'package:tenavix_server/src/subscriptions/subscription_service.dart';
import 'package:tenavix_server/src/users/admin_service.dart';
import 'package:tenavix_server/src/common/types.dart';
import 'package:tenavix_server/src/database/in_memory_repositories.dart';
import 'package:tenavix_server/src/database/in_memory_account_repos.dart';
import 'package:tenavix_server/src/users/user.dart';

void main() {
  late AuthService auth;
  late AccountService accounts;
  late SubscriptionService subs;
  late AdminService admin;
  late TokenService tokenService;
  late InMemoryUserRepository userRepo;
  late InMemoryRefreshTokenRepository tokenRepo;
  late InMemoryLicenseRepository licenseRepo;

  setUp(() {
    userRepo = InMemoryUserRepository();
    tokenRepo = InMemoryRefreshTokenRepository();

    final auditRepo = InMemoryAuditRepository();
    final audit = AuditService(auditRepo);

    tokenService = TokenService(
      jwtSecret: 'test-secret-key-at-least-32-chars!!',
      accessTokenTtl: const Duration(seconds: 2),
    );

    auth = AuthService(
      users: userRepo,
      refreshTokens: tokenRepo,
      passwordHasher: PasswordHasher(),
      tokenService: tokenService,
      audit: audit,
    );

    final accountRepo = InMemoryTradingAccountRepository();
    licenseRepo = InMemoryLicenseRepository();
    final subRepo = InMemorySubscriptionRepository();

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
      refreshTokens: tokenRepo,
      audit: audit,
    );
  });

  // Registration intentionally creates a pending user and issues no tokens.
  // Tests that need an authenticated user must approve the account and log in.
  Future<AuthResult> registerApproveAndLogin({
    required String email,
    required String password,
    String? fullName,
  }) async {
    final registration = await auth.register(
      email: email,
      password: password,
      fullName: fullName,
    );

    final approvedUser = registration.user.copyWith(
      pilotApproved: true,
      status: UserStatus.active,
    );
    await userRepo.update(approvedUser);

    return auth.login(email: email, password: password);
  }

  Future<User> registerAdminAndLogin({
    required String email,
    required String password,
  }) async {
    final registration = await auth.register(
      email: email,
      password: password,
    );

    await userRepo.assignRole(registration.user.id, 'ADMIN');
    final roles = await userRepo.getRoleNames(registration.user.id);

    await userRepo.update(
      registration.user.copyWith(
        roles: roles,
        pilotApproved: true,
        status: UserStatus.active,
      ),
    );

    final login = await auth.login(email: email, password: password);
    return login.user;
  }

  group('Security: Token expiry & rotation', () {
    test('expired access token is rejected by verifyAccessToken', () async {
      final login = await registerApproveAndLogin(
        email: 'exp@example.com',
        password: 'securePass123!',
      );

      await Future.delayed(const Duration(seconds: 3));

      expect(
        () => tokenService.verifyAccessToken(login.accessToken),
        throwsA(anything),
      );
    });

    test('revoked refresh token cannot be reused', () async {
      final login = await registerApproveAndLogin(
        email: 'rev@example.com',
        password: 'securePass123!',
      );

      final refreshed = await auth.refresh(
        refreshToken: login.refreshToken,
      );

      expect(
        () => auth.refresh(refreshToken: login.refreshToken),
        throwsA(
          isA<AppException>().having((e) => e.statusCode, 'status', 401),
        ),
      );

      final again = await auth.refresh(
        refreshToken: refreshed.refreshToken,
      );
      expect(again.accessToken, isNotEmpty);
    });
  });

  group('Security: Suspended user loses access', () {
    test('suspended user cannot login', () async {
      final registration = await auth.register(
        email: 'sus@example.com',
        password: 'securePass123!',
      );
      final adminUser = await registerAdminAndLogin(
        email: 'adm@example.com',
        password: 'securePass123!',
      );

      await admin.suspendUser(
        caller: adminUser,
        targetUserId: registration.user.id,
      );

      expect(
        () => auth.login(
          email: 'sus@example.com',
          password: 'securePass123!',
        ),
        throwsA(
          isA<AppException>().having((e) => e.statusCode, 'status', 403),
        ),
      );
    });
  });

  group('Security: RBAC & isolation', () {
    test('TRADER cannot call requireAdmin', () async {
      final login = await registerApproveAndLogin(
        email: 'trader2@example.com',
        password: 'securePass123!',
      );

      expect(
        () => Authorization.requireAdmin(login.user),
        throwsA(
          isA<AppException>().having((e) => e.statusCode, 'status', 403),
        ),
      );
    });

    test('cross-account access is rejected', () async {
      final user1 = await registerApproveAndLogin(
        email: 'c1@example.com',
        password: 'securePass123!',
      );
      final user2 = await registerApproveAndLogin(
        email: 'c2@example.com',
        password: 'securePass123!',
      );

      final account = await accounts.registerAccount(
        caller: user1.user,
        brokerAccountNumber: '777',
      );

      expect(
        () => accounts.getAccount(
          caller: user2.user,
          accountId: account.id,
        ),
        throwsA(
          isA<AppException>().having((e) => e.statusCode, 'status', 403),
        ),
      );
    });

    test('TRADER cannot suspend users', () async {
      final trader = await registerApproveAndLogin(
        email: 't3@example.com',
        password: 'securePass123!',
      );
      final other = await registerApproveAndLogin(
        email: 'o3@example.com',
        password: 'securePass123!',
      );

      expect(
        () => admin.suspendUser(
          caller: trader.user,
          targetUserId: other.user.id,
        ),
        throwsA(
          isA<AppException>().having((e) => e.statusCode, 'status', 403),
        ),
      );
    });
  });

  group('Security: License validation is independent of user JWT', () {
    test('license validation works with key + account number only', () async {
      final login = await registerApproveAndLogin(
        email: 'lic2@example.com',
        password: 'securePass123!',
      );

      final account = await accounts.registerAccount(
        caller: login.user,
        brokerAccountNumber: '88888',
      );
      final license = await licenseRepo.findByAccountId(account.id);

      expect(license, isNotNull);

      // EA-side license validation uses the license key and broker account
      // number. It does not require a user JWT.
      final result = await accounts.validateLicense(
        licenseKey: license!.licenseKey,
        brokerAccountNumber: '88888',
      );

      expect(result.containsKey('valid'), isTrue);
      expect(result['licenseStatus'], 'active');
    });

    test('wrong account number fails validation', () async {
      final login = await registerApproveAndLogin(
        email: 'lic3@example.com',
        password: 'securePass123!',
      );

      final account = await accounts.registerAccount(
        caller: login.user,
        brokerAccountNumber: '99999',
      );
      final license = await licenseRepo.findByAccountId(account.id);

      final result = await accounts.validateLicense(
        licenseKey: license!.licenseKey,
        brokerAccountNumber: 'WRONG',
      );

      expect(result['valid'], isFalse);
    });
  });

  group('Subscription activation enables license validity', () {
    test(
      'after activation, validateLicense reports subscriptionActive true',
      () async {
        final login = await registerApproveAndLogin(
          email: 'sub1@example.com',
          password: 'securePass123!',
        );

        final account = await accounts.registerAccount(
          caller: login.user,
          brokerAccountNumber: '10001',
        );
        final license = await licenseRepo.findByAccountId(account.id);

        expect(license, isNotNull);

        var result = await accounts.validateLicense(
          licenseKey: license!.licenseKey,
          brokerAccountNumber: '10001',
        );
        expect(result['subscriptionActive'], isFalse);

        await subs.activateStandard(
          caller: login.user,
          tradingAccountId: account.id,
        );

        result = await accounts.validateLicense(
          licenseKey: license.licenseKey,
          brokerAccountNumber: '10001',
        );

        expect(result['valid'], isTrue);
        expect(result['subscriptionActive'], isTrue);
      },
    );
  });
}
