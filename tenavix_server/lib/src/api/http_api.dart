
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../accounts/account_service.dart';
import '../auth/auth_service.dart';
import '../auth/token_service.dart';
import '../common/types.dart';
import '../database/postgres_ea_sync_service.dart';
import '../subscriptions/subscription_service.dart';
import '../users/admin_service.dart';
import '../users/user.dart';

/// Lightweight HTTP API layer.
///
/// EA endpoints authenticate using a licence key and broker account number.
/// User-facing endpoints use JWT authentication.
///
/// Live trading is never authorized by the EA synchronization service.
class TenavixApi {
  final AuthService auth;
  final AccountService accounts;
  final SubscriptionService subscriptions;
  final AdminService admin;
  final TokenService tokenService;
  final UserRepository users;
  final PostgresEASyncService? eaSync;

  TenavixApi({
    required this.auth,
    required this.accounts,
    required this.subscriptions,
    required this.admin,
    required this.tokenService,
    required this.users,
    this.eaSync,
  });

  Router get router {
    final r = Router();

    // Authentication
    r.post('/api/v1/auth/register', _register);
    r.post('/api/v1/auth/login', _login);
    r.post('/api/v1/auth/refresh', _refresh);
    r.post('/api/v1/auth/logout', _logout);

    // Trading accounts
    r.post('/api/v1/accounts', _createAccount);
    r.get('/api/v1/accounts', _listAccounts);
    r.get('/api/v1/accounts/<id>', _getAccount);

    // Licence validation
    r.post('/api/v1/licenses/validate', _validateLicense);

    // EA communication
    r.post('/api/v1/ea/heartbeat', _eaHeartbeat);
    r.get('/api/v1/ea/configuration', _eaConfiguration);
    r.post('/api/v1/ea/trade-events', _eaTradeEvent);

    // Subscriptions
    r.post('/api/v1/subscriptions/activate', _activateSubscription);
    r.get('/api/v1/subscriptions/<accountId>', _getSubscription);

    // Administration
    r.get('/api/v1/admin/users', _listUsers);
    r.post('/api/v1/admin/users/<id>/suspend', _suspendUser);
    r.post('/api/v1/admin/users/<id>/pilot-approval', _setPilotApproval);
    r.get('/api/v1/admin/audit-events', _listAuditEvents);

    // Health
    r.get(
      '/health',
      (Request req) => Response.ok(
        jsonEncode({'status': 'ok'}),
        headers: {'content-type': 'application/json'},
      ),
    );

    return r;
  }

  // ---------------------------------------------------------------------------
  // Authentication
  // ---------------------------------------------------------------------------

  Future<Response> _register(Request req) async {
    try {
      final body = await _readJsonBody(req);

      final result = await auth.register(
        email: body['email'] as String? ?? '',
        password: body['password'] as String? ?? '',
        fullName: body['fullName'] as String?,
        ipAddress: req.headers['x-forwarded-for'],
        userAgent: req.headers['user-agent'],
      );

      return _json(201, {
        'user': result.user.toPublicJson(),
        'pilotApproved': false,
        'approvalStatus': 'pending',
      });
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (error, stackTrace) {
      stderr.writeln('Registration failed: ${error.runtimeType}: $error');
      stderr.writeln(stackTrace);
      return _internalError();
    }
  }

  Future<Response> _login(Request req) async {
    try {
      final body = await _readJsonBody(req);

      final result = await auth.login(
        email: body['email'] as String? ?? '',
        password: body['password'] as String? ?? '',
        ipAddress: req.headers['x-forwarded-for'],
        userAgent: req.headers['user-agent'],
      );

      return _json(200, {
        'user': result.user.toPublicJson(),
        'accessToken': result.accessToken,
        'refreshToken': result.refreshToken,
        'refreshExpiresAt': result.refreshExpiresAt.toIso8601String(),
      });
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _refresh(Request req) async {
    try {
      final body = await _readJsonBody(req);

      final result = await auth.refresh(
        refreshToken: body['refreshToken'] as String? ?? '',
        ipAddress: req.headers['x-forwarded-for'],
        userAgent: req.headers['user-agent'],
      );

      return _json(200, {
        'user': result.user.toPublicJson(),
        'accessToken': result.accessToken,
        'refreshToken': result.refreshToken,
        'refreshExpiresAt': result.refreshExpiresAt.toIso8601String(),
      });
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _logout(Request req) async {
    try {
      final user = await _requireUser(req);
      final body = await _readJsonBody(req);

      await auth.logout(
        userId: user.id,
        refreshToken: body['refreshToken'] as String?,
        allSessions: body['allSessions'] == true,
      );

      return _json(200, {'ok': true});
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  // ---------------------------------------------------------------------------
  // Trading accounts
  // ---------------------------------------------------------------------------

  Future<Response> _createAccount(Request req) async {
    try {
      final user = await _requireUser(req);
      final body = await _readJsonBody(req);

      final envStr = body['environment'] as String? ?? 'demo';

      final account = await accounts.registerAccount(
        caller: user,
        brokerAccountNumber: body['brokerAccountNumber'] as String? ?? '',
        brokerServer: body['brokerServer'] as String?,
        accountName: body['accountName'] as String?,
        environment: AccountEnvironmentX.fromString(envStr),
        currency: body['currency'] as String?,
      );

      final payload = await accounts.accountPublicWithLicense(account);

      return _json(201, payload);
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _listAccounts(Request req) async {
    try {
      final user = await _requireUser(req);
      final list = await accounts.listMyAccounts(user);

      final enriched = <Map<String, dynamic>>[];

      for (final account in list) {
        enriched.add(
          await accounts.accountPublicWithLicense(account),
        );
      }

      return _json(200, {'accounts': enriched});
    } on AppException catch (e) {
      return _error(e);
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _getAccount(Request req, String id) async {
    try {
      final user = await _requireUser(req);

      final account = await accounts.getAccount(
        caller: user,
        accountId: id,
      );

      return _json(
        200,
        await accounts.accountPublicWithLicense(account),
      );
    } on AppException catch (e) {
      return _error(e);
    } catch (_) {
      return _internalError();
    }
  }

  // ---------------------------------------------------------------------------
  // Licence validation
  // ---------------------------------------------------------------------------

  /// EA-facing licence validation.
  ///
  /// No user JWT is required. The licence key and broker account
  /// must match an active registered trading account.
  Future<Response> _validateLicense(Request req) async {
    try {
      final body = await _readJsonBody(req);

      final result = await accounts.validateLicense(
        licenseKey: body['licenseKey'] as String? ?? '',
        brokerAccountNumber: body['brokerAccountNumber'] as String? ?? '',
        eaInstanceId: body['eaInstanceId'] as String?,
      );

      return _json(200, result);
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  // ---------------------------------------------------------------------------
  // EA synchronization
  // ---------------------------------------------------------------------------

  Future<Response> _eaHeartbeat(Request req) async {
    final sync = eaSync;

    if (sync == null) {
      return _json(503, {
        'code': 'EA_SYNC_UNAVAILABLE',
        'message': 'EA synchronization is not configured.',
      });
    }

    try {
      final body = await _readJsonBody(req);

      final terminal = body['terminalInfo'];

      final result = await sync.heartbeat(
        licenseKey: body['licenseKey'] as String? ?? '',
        brokerAccountNumber: body['brokerAccountNumber'] as String? ?? '',
        eaInstanceId: body['eaInstanceId'] as String? ?? '',
        status: body['status'] as String? ?? 'connected',
        terminalInfo:
            terminal is Map ? Map<String, dynamic>.from(terminal) : null,
      );

      return _json(200, result);
    } on EaSyncException catch (e) {
      return _eaSyncError(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _json(500, {'code': 'EA_HEARTBEAT_FAILED'});
    }
  }

  Future<Response> _eaConfiguration(Request req) async {
    final sync = eaSync;

    if (sync == null) {
      return _json(503, {
        'code': 'EA_SYNC_UNAVAILABLE',
        'message': 'EA synchronization is not configured.',
      });
    }

    try {
      final query = req.url.queryParameters;

      final result = await sync.configuration(
        licenseKey: query['licenseKey'] ?? '',
        brokerAccountNumber: query['brokerAccountNumber'] ?? '',
      );

      return _json(200, result);
    } on EaSyncException catch (e) {
      return _eaSyncError(e);
    } catch (error, stackTrace) {
      stderr.writeln('EA configuration failed: ${error.runtimeType}: $error');
      stderr.writeln(stackTrace);
      return _json(500, {'code': 'EA_CONFIGURATION_FAILED'});
    }
  }

  Future<Response> _eaTradeEvent(Request req) async {
    final sync = eaSync;

    if (sync == null) {
      return _json(503, {
        'code': 'EA_SYNC_UNAVAILABLE',
        'message': 'EA synchronization is not configured.',
      });
    }

    try {
      final body = await _readJsonBody(req);

      final result = await sync.submitTradeEvent(
        licenseKey: body['licenseKey'] as String? ?? '',
        brokerAccountNumber: body['brokerAccountNumber'] as String? ?? '',
        idempotencyKey: body['idempotencyKey'] as String? ?? '',
        eventType: body['eventType'] as String? ?? '',
        eaInstanceId: body['eaInstanceId'] as String? ?? '',
        payload: body,
      );

      return _json(200, result);
    } on EaSyncException catch (e) {
      return _eaSyncError(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _json(500, {'code': 'EA_TRADE_EVENT_FAILED'});
    }
  }

  // ---------------------------------------------------------------------------
  // Subscriptions
  // ---------------------------------------------------------------------------

  Future<Response> _activateSubscription(Request req) async {
    try {
      final user = await _requireUser(req);
      final body = await _readJsonBody(req);

      final sub = await subscriptions.activateStandard(
        caller: user,
        tradingAccountId: body['tradingAccountId'] as String? ?? '',
      );

      return _json(201, sub.toPublicJson());
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _getSubscription(
    Request req,
    String accountId,
  ) async {
    try {
      final user = await _requireUser(req);

      final sub = await subscriptions.getActiveForAccount(
        caller: user,
        tradingAccountId: accountId,
      );

      return _json(
        200,
        sub?.toPublicJson() ?? {'active': false},
      );
    } on AppException catch (e) {
      return _error(e);
    } catch (_) {
      return _internalError();
    }
  }

  // ---------------------------------------------------------------------------
  // Administration
  // ---------------------------------------------------------------------------

  Future<Response> _listUsers(Request req) async {
    try {
      final user = await _requireUser(req);
      final qp = req.url.queryParameters;

      final limit = int.tryParse(qp['limit'] ?? '') ?? 50;
      final offset = int.tryParse(qp['offset'] ?? '') ?? 0;

      final result = await admin.listUsers(
        caller: user,
        emailContains: qp['q'],
        status: qp['status'],
        limit: limit,
        offset: offset,
      );

      return _json(200, {
        'users': result.users.map((u) => u.toPublicJson()).toList(),
        'total': result.total,
        'limit': limit.clamp(1, 200),
        'offset': offset < 0 ? 0 : offset,
      });
    } on AppException catch (e) {
      return _error(e);
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _setPilotApproval(Request req, String id) async {
    try {
      final caller = await _requireUser(req);
      final body = await _readJsonBody(req);
      final approved = body['approved'];
      if (approved is! bool) {
        throw const AppException(
            code: ErrorCodes.validation,
            message: 'approved must be a boolean',
            statusCode: 400);
      }
      await admin.setPilotApproval(
          caller: caller, targetUserId: id, approved: approved);
      return _json(200, {
        'ok': true,
        'userId': id,
        'pilotApproved': approved,
        'demoOnly': true,
        'liveTradingAuthorized': false
      });
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _listAuditEvents(Request req) async {
    try {
      final user = await _requireUser(req);
      final qp = req.url.queryParameters;

      final limit = int.tryParse(qp['limit'] ?? '') ?? 50;

      final events = await admin.listAuditEvents(
        caller: user,
        limit: limit,
        actorUserId: qp['actorUserId'],
      );

      return _json(200, {
        'events': events
            .map((e) => {
                  'id': e.id,
                  'actorUserId': e.actorUserId,
                  'action': e.action,
                  'resourceType': e.resourceType,
                  'resourceId': e.resourceId,
                  'outcome': e.outcome.name,
                  'details': e.details,
                  'createdAt': e.createdAt.toUtc().toIso8601String(),
                })
            .toList(),
      });
    } on AppException catch (e) {
      return _error(e);
    } catch (_) {
      return _internalError();
    }
  }

  Future<Response> _suspendUser(
    Request req,
    String id,
  ) async {
    try {
      final user = await _requireUser(req);
      final body = await _readJsonBody(req);

      await admin.suspendUser(
        caller: user,
        targetUserId: id,
        reason: body['reason'] as String?,
      );

      return _json(200, {
        'ok': true,
        'userId': id,
        'status': 'suspended',
      });
    } on AppException catch (e) {
      return _error(e);
    } on FormatException {
      return _json(400, {'code': 'INVALID_JSON'});
    } catch (_) {
      return _internalError();
    }
  }

  // ---------------------------------------------------------------------------
  // Authentication helpers
  // ---------------------------------------------------------------------------

  Future<User> _requireUser(Request req) async {
    final header = req.headers['authorization'] ?? '';

    if (!header.toLowerCase().startsWith('bearer ')) {
      throw const AppException(
        code: ErrorCodes.unauthorized,
        message: 'Missing or invalid Authorization header',
        statusCode: 401,
      );
    }

    final token = header.substring(7).trim();

    try {
      final claims = tokenService.verifyAccessToken(token);
      final userId = claims['sub'] as String;

      final user = await users.findById(userId);

      if (user == null || !user.isActive) {
        throw const AppException(
          code: ErrorCodes.unauthorized,
          message: 'User inactive or not found',
          statusCode: 401,
        );
      }

      final roles = await users.getRoleNames(userId);
      final withRoles = user.copyWith(roles: roles);
      if (!withRoles.canAccessPilot) {
        throw const AppException(
            code: ErrorCodes.forbidden,
            message: 'Pilot access is pending administrator approval',
            statusCode: 403);
      }
      return withRoles;
    } on AppException {
      rethrow;
    } catch (_) {
      throw const AppException(
        code: ErrorCodes.unauthorized,
        message: 'Invalid or expired access token',
        statusCode: 401,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Response helpers
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _readJsonBody(Request req) async {
    final decoded = jsonDecode(await req.readAsString());

    if (decoded is! Map) {
      throw const FormatException('Expected a JSON object.');
    }

    return Map<String, dynamic>.from(decoded);
  }

  Response _json(int status, Object body) {
    return Response(
      status,
      body: jsonEncode(body),
      headers: {'content-type': 'application/json'},
    );
  }

  Response _error(AppException e) {
    return _json(e.statusCode, {
      'code': e.code,
      'message': e.message,
      if (e.details != null) 'details': e.details,
    });
  }

  Response _eaSyncError(EaSyncException e) {
    return _json(e.statusCode, {
      'code': e.code,
      'message': e.message,
    });
  }

  Response _internalError() {
    return _json(500, {
      'code': ErrorCodes.internal,
      'message': 'An internal server error occurred.',
    });
  }
}
