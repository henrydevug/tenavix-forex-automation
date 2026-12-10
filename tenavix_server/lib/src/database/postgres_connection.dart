import 'dart:io';

import 'package:postgres/postgres.dart';

/// Central PostgreSQL connection factory.
///
/// Required:
///   TENAVIX_DB_PASSWORD
///
/// Optional:
///   TENAVIX_DB_HOST
///   TENAVIX_DB_PORT
///   TENAVIX_DB_NAME
///   TENAVIX_DB_USER
///   TENAVIX_DB_SSLMODE
///
/// SSL modes: verify-full (default), require, disable.
/// Use verify-full in production wherever the database certificate
/// chain can be validated.
class PostgresPool {
  final String host;
  final int port;
  final String database;
  final String username;
  final String password;
  Connection? _conn;

  PostgresPool({
    required this.host,
    required this.port,
    required this.database,
    required this.username,
    required this.password,
  });

  factory PostgresPool.fromEnvironment() {
    final password = Platform.environment['TENAVIX_DB_PASSWORD'];

    if (password == null || password.isEmpty) {
      throw StateError(
        'TENAVIX_DB_PASSWORD is required. '
        'Set database credentials via environment variables.',
      );
    }

    return PostgresPool(
      host: Platform.environment['TENAVIX_DB_HOST'] ?? 'localhost',
      port: int.tryParse(Platform.environment['TENAVIX_DB_PORT'] ?? '') ?? 5432,
      database: Platform.environment['TENAVIX_DB_NAME'] ?? 'tenavix',
      username: Platform.environment['TENAVIX_DB_USER'] ?? 'tenavix',
      password: password,
    );
  }

  static SslMode _sslModeFromEnvironment() {
    final value = (Platform.environment['TENAVIX_DB_SSLMODE'] ?? 'verify-full')
        .trim()
        .toLowerCase();

    switch (value) {
      case 'verify-full':
      case 'verifyfull':
        return SslMode.verifyFull;
      case 'require':
        return SslMode.require;
      case 'disable':
        return SslMode.disable;
      default:
        throw StateError(
          'Invalid TENAVIX_DB_SSLMODE. '
          'Allowed values: verify-full, require, disable.',
        );
    }
  }

  Future<Connection> get connection async {
    if (_conn != null) return _conn!;

    _conn = await Connection.open(
      Endpoint(
        host: host,
        port: port,
        database: database,
        username: username,
        password: password,
      ),
      settings: ConnectionSettings(
        sslMode: _sslModeFromEnvironment(),
      ),
    );

    return _conn!;
  }

  Future<void> close() async {
    await _conn?.close();
    _conn = null;
  }
}
