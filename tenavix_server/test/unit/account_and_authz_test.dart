import 'package:test/test.dart';
import 'package:tenavix_server/src/accounts/account_service.dart';
import 'package:tenavix_server/src/auth/auth_service.dart';
import 'package:tenavix_server/src/auth/authorization.dart';
import 'package:tenavix_server/src/auth/password_hasher.dart';
import 'package:tenavix_server/src/auth/token_service.dart';
import 'package:tenavix_server/src/audit/audit_service.dart';
import 'package:tenavix_server/src/common/types.dart';
import 'package:tenavix_server/src/database/in_memory_repositories.dart';
import 'package:tenavix_server/src/database/in_memory_account_repos.dart';
import 'package:tenavix_server/src/users/user.dart';

void main() {
  late AuthService auth;
  late AccountService accounts;
  late InMemoryUserRepository userRepo;
  late InMemoryTradingAccountRepository accountRepo;
  late InMemoryLicenseRepository licenseRepo;
  late InMemorySubscriptionRepository subRepo;

  setUp(() {
    userRepo = InMemoryUserRepository();
    final tokenRepo = InMemoryRefreshTokenRepository();
    final auditRepo = InMemoryAuditRepository();
    final audit = AuditService(auditRepo);

    auth = AuthService(
      users: userRepo,
      refreshTokens: tokenRepo,
      passwordHasher: PasswordHasher(),
      tokenService: TokenService(
        jwtSecret: 'test-secret-key-at-least-32-chars!!',
      ),
      audit: audit,
    );

    accountRepo = InMemoryTradingAccountRepository();
    licenseRepo = InMemoryLicenseRepository();
    subRepo = InMemorySubscriptionRepository();

    accounts = AccountService(
      accounts: accountRepo,
      licenses: licenseRepo,
      subscriptions: subRepo,
      audit: audit,
    );
  });

  Future<User> registerApprovedTrader(String email) async {
    final registration = await auth.register(
      email: email,
      password: 'securePass123!',
    );

    final approved = registration.user.copyWith(
      status: UserStatus.active,
      pilotApproved: true,
      updatedAt: DateTime.now().toUtc(),
    );

    await userRepo.update(approved);

    return approved.copyWith(
      roles: await userRepo.getRoleNames(approved.id),
    );
  }

  Future<User> registerApprovedAdmin(String email) async {
    final registration = await auth.register(
      email: email,
      password: 'securePass123!',
    );

    await userRepo.assignRole(registration.user.id, 'ADMIN');

    final administrator = registration.user.copyWith(
      status: UserStatus.active,
      pilotApproved: true,
      roles: await userRepo.getRoleNames(registration.user.id),
      updatedAt: DateTime.now().toUtc(),
    );

    await userRepo.update(administrator);
    return administrator;
  }

  group('Account registration & isolation', () {
    test('trader can register a demo trading account and receives license',
        () async {
      final trader = await registerApprovedTrader('t1@example.com');

      final account = await accounts.registerAccount(
        caller: trader,
        brokerAccountNumber: '12345678',
        environment: AccountEnvironment.demo,
      );

      expect(account.userId, trader.id);
      expect(account.environment, AccountEnvironment.demo);
      expect(account.isDemo, isTrue);

      final license = await licenseRepo.findByAccountId(account.id);
      expect(license, isNotNull);
      expect(license!.licenseKey.startsWith('TNX-'), isTrue);
      expect(license.isUsable, isTrue);
    });

    test('account isolation: user cannot access another users account',
        () async {
      final u1 = await registerApprovedTrader('u1@example.com');
      final u2 = await registerApprovedTrader('u2@example.com');

      final acc1 = await accounts.registerAccount(
        caller: u1,
        brokerAccountNumber: '111',
      );

      expect(
        () => accounts.getAccount(caller: u2, accountId: acc1.id),
        throwsA(
          isA<AppException>().having(
            (e) => e.statusCode,
            'status',
            403,
          ),
        ),
      );
    });

    test('admin can access any account', () async {
      final adminUser = await registerApprovedAdmin('tr@example.com');
      final other = await registerApprovedTrader('other@example.com');

      final acc = await accounts.registerAccount(
        caller: other,
        brokerAccountNumber: '999',
      );

      final fetched = await accounts.getAccount(
        caller: adminUser,
        accountId: acc.id,
      );

      expect(fetched.id, acc.id);
    });
  });

  group('License validation', () {
    test(
      'valid license with inactive subscription returns valid=false for trading',
      () async {
        final trader = await registerApprovedTrader('lic@example.com');

        final account = await accounts.registerAccount(
          caller: trader,
          brokerAccountNumber: '55555',
        );

        final license = await licenseRepo.findByAccountId(account.id);

        final result = await accounts.validateLicense(
          licenseKey: license!.licenseKey,
          brokerAccountNumber: '55555',
        );

        expect(result['valid'], isFalse);
        expect(result['licenseStatus'], 'active');
        expect(result['subscriptionActive'], isFalse);
      },
    );
  });

  group('Authorization helpers', () {
    test('requireAdmin rejects trader', () {
      final trader = User(
        id: '1',
        email: 't@t.com',
        passwordHash: 'x',
        status: UserStatus.active,
        createdAt: DateTime.now().toUtc(),
        updatedAt: DateTime.now().toUtc(),
        roles: const ['TRADER'],
      );

      expect(
        () => Authorization.requireAdmin(trader),
        throwsA(
          isA<AppException>().having(
            (e) => e.statusCode,
            'status',
            403,
          ),
        ),
      );
    });
  });
}
