import 'dart:convert';

import 'package:postgres/postgres.dart';

import 'postgres_connection.dart';

class EaSyncException implements Exception {
  final int statusCode;
  final String code;
  final String message;

  const EaSyncException(this.statusCode, this.code, this.message);

  @override
  String toString() => message;
}

/// PostgreSQL-backed EA communication service.
/// All EA requests are authenticated using the licence and broker account.
/// Live trading is never authorized by this service.
class PostgresEASyncService {
  final PostgresPool pool;

  PostgresEASyncService(this.pool);

  Future<ResultRow> _authorizedAccount({
    required String licenseKey,
    required String brokerAccountNumber,
  }) async {
    if (licenseKey.isEmpty || brokerAccountNumber.isEmpty) {
      throw const EaSyncException(
        400,
        'MISSING_CREDENTIALS',
        'License key and broker account are required.',
      );
    }

    final conn = await pool.connection;
    final result = await conn.execute(
      Sql.named('''
        SELECT
          bl.id,
          ba.id,
          ba.environment,
          bl.status,
          bl.expires_at,
          u.pilot_approved,
          EXISTS (
            SELECT 1 FROM subscriptions s
            WHERE s.trading_account_id = ba.id
              AND s.status = 'active'
              AND s.current_period_end > NOW()
          ) AS subscription_active,
          COALESCE(tc.risk_percent, 1.0),
          COALESCE(tc.max_daily_loss_percent, 3.0),
          COALESCE(tc.max_open_positions, 1),
          COALESCE(tc.trailing_stop_enabled, FALSE),
          COALESCE(tc.version, 1)
        FROM bot_licenses bl
        JOIN trading_accounts ba ON ba.id = bl.trading_account_id
        JOIN users u ON u.id = ba.user_id
        LEFT JOIN LATERAL (
          SELECT *
          FROM trading_configurations
          WHERE trading_account_id = ba.id AND is_active = TRUE
          ORDER BY updated_at DESC
          LIMIT 1
        ) tc ON TRUE
        WHERE bl.license_key = @license
          AND ba.broker_account_number = @account
          AND ba.status = 'active'
          AND u.pilot_approved = TRUE
        LIMIT 1
      '''),
      parameters: {
        'license': licenseKey,
        'account': brokerAccountNumber,
      },
    );

    if (result.isEmpty) {
      throw const EaSyncException(
        401,
        'INVALID_LICENSE',
        'License or broker account is invalid.',
      );
    }

    final row = result.first;
    final status = row[3] as String;
    final expiresAt = row[4] as DateTime?;
    final subscriptionActive = row[6] as bool;

    if (status != 'active' ||
        (expiresAt != null && !expiresAt.isAfter(DateTime.now().toUtc()))) {
      throw const EaSyncException(
        403,
        'LICENSE_INACTIVE',
        'License is inactive or expired.',
      );
    }

    if (!subscriptionActive) {
      throw const EaSyncException(
        403,
        'SUBSCRIPTION_INACTIVE',
        'An active subscription is required.',
      );
    }

    return row;
  }

  Future<Map<String, dynamic>> heartbeat({
    required String licenseKey,
    required String brokerAccountNumber,
    required String eaInstanceId,
    required String status,
    Map<String, dynamic>? terminalInfo,
  }) async {
    if (eaInstanceId.isEmpty || eaInstanceId.length > 128) {
      throw const EaSyncException(
        400,
        'INVALID_INSTANCE',
        'Invalid EA instance identifier.',
      );
    }

    final account = await _authorizedAccount(
      licenseKey: licenseKey,
      brokerAccountNumber: brokerAccountNumber,
    );

    final accountId = account[1].toString();
    final conn = await pool.connection;
    final safeStatus = {'connected', 'disconnected', 'error'}.contains(status)
        ? status
        : 'connected';

    final existing = await conn.execute(
      Sql.named('''
        SELECT id FROM bot_connections
        WHERE trading_account_id = @account
          AND ea_instance_id = @instance
        ORDER BY updated_at DESC
        LIMIT 1
      '''),
      parameters: {'account': accountId, 'instance': eaInstanceId},
    );

    if (existing.isEmpty) {
      await conn.execute(
        Sql.named('''
          INSERT INTO bot_connections
            (trading_account_id, ea_instance_id, terminal_info,
             last_heartbeat_at, status, created_at, updated_at)
          VALUES
            (@account::uuid, @instance, @terminal::jsonb,
             NOW(), @status, NOW(), NOW())
        '''),
        parameters: {
          'account': accountId,
          'instance': eaInstanceId,
          'terminal': jsonEncode(terminalInfo ?? {}),
          'status': safeStatus,
        },
      );
    } else {
      await conn.execute(
        Sql.named('''
          UPDATE bot_connections
          SET terminal_info = @terminal::jsonb,
              last_heartbeat_at = NOW(),
              status = @status,
              updated_at = NOW()
          WHERE id = @id::uuid
        '''),
        parameters: {
          'id': existing.first[0].toString(),
          'terminal': jsonEncode(terminalInfo ?? {}),
          'status': safeStatus,
        },
      );
    }

    return {'ok': true, 'status': safeStatus};
  }

  Future<Map<String, dynamic>> configuration({
    required String licenseKey,
    required String brokerAccountNumber,
  }) async {
    final account = await _authorizedAccount(
      licenseKey: licenseKey,
      brokerAccountNumber: brokerAccountNumber,
    );

    final isDemo = account[2] == 'demo';

    return {
      'automationAllowed': isDemo,
      'liveTradingAuthorized': false,
      'demoOnly': true,
      'riskPercent': (account[7] as num).toDouble(),
      'maxDailyLossPercent': (account[8] as num).toDouble(),
      'maxOpenPositions': (account[9] as num).toInt(),
      'trailingStopEnabled': account[10] as bool,
      'version': (account[11] as num).toInt(),
      'licenseStatus': account[3] as String,
    };
  }

  Future<Map<String, dynamic>> submitTradeEvent({
    required String licenseKey,
    required String brokerAccountNumber,
    required String idempotencyKey,
    required String eventType,
    required String eaInstanceId,
    required Map<String, dynamic> payload,
  }) async {
    if (idempotencyKey.isEmpty ||
        idempotencyKey.length > 128 ||
        eaInstanceId.isEmpty ||
        eaInstanceId.length > 128 ||
        eventType.isEmpty ||
        eventType.length > 64) {
      throw const EaSyncException(
        400,
        'INVALID_EVENT',
        'Invalid event type, key, or EA instance.',
      );
    }

    final account = await _authorizedAccount(
      licenseKey: licenseKey,
      brokerAccountNumber: brokerAccountNumber,
    );

    if (account[2] != 'demo') {
      throw const EaSyncException(
        403,
        'DEMO_ONLY',
        'Trade-event ingestion is restricted to demo accounts.',
      );
    }

    final conn = await pool.connection;
    final sanitizedPayload = Map<String, dynamic>.from(payload)
      ..remove('licenseKey')
      ..remove('password')
      ..remove('brokerPassword');

    final result = await conn.execute(
      Sql.named('''
        INSERT INTO ea_trade_events
          (trading_account_id, bot_license_id, ea_instance_id,
           idempotency_key, event_type, payload)
        VALUES
          (@account::uuid, @license::uuid, @instance,
           @key, @event, @payload::jsonb)
        ON CONFLICT (bot_license_id, idempotency_key) DO NOTHING
        RETURNING id
      '''),
      parameters: {
        'account': account[1].toString(),
        'license': account[0].toString(),
        'instance': eaInstanceId,
        'key': idempotencyKey,
        'event': eventType,
        'payload': jsonEncode(sanitizedPayload),
      },
    );

    return {
      'ok': true,
      'accepted': true,
      'duplicate': result.isEmpty,
    };
  }
}
