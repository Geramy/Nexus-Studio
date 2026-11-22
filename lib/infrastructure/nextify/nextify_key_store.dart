// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The Nextify dashboard page where new API keys are created. The app can't
/// mint keys itself (no API for it), so "generate" opens this page; the user
/// creates a key there and pastes it back into the app.
const kNextifyTokensUrl = 'https://portal.nextifynow.com/#/account/api-tokens';
const kNextifyBillingUrl = 'https://portal.nextifynow.com/#/billing';

/// One Nextify API key. Nextify enforces a hosting limit **per key** (bot
/// prevention), so a customer keeps several keys — one per "thing" — and picks
/// which one to host with. The token is a secret and stays in the OS keychain
/// together with the record's metadata (never in Drift).
class NextifyKeyRecord {
  final String id;
  final String label;
  final String token;
  final DateTime createdAt;

  const NextifyKeyRecord({
    required this.id,
    required this.label,
    required this.token,
    required this.createdAt,
  });

  /// `nxt_ab…wxyz` — just enough to tell keys apart without exposing it.
  String get maskedToken {
    final t = token.trim();
    if (t.length <= 10) return t.isEmpty ? '—' : '${t.substring(0, 3)}…';
    return '${t.substring(0, 6)}…${t.substring(t.length - 4)}';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'token': token,
        'createdAt': createdAt.toIso8601String(),
      };

  factory NextifyKeyRecord.fromJson(Map<String, dynamic> j) => NextifyKeyRecord(
        id: j['id'] as String? ?? '',
        label: (j['label'] as String?) ?? 'Key',
        token: (j['token'] as String?) ?? '',
        createdAt: DateTime.tryParse((j['createdAt'] as String?) ?? '') ??
            DateTime.now(),
      );
}

/// Manages the customer's Nextify API keys in the OS keychain. All keys are
/// stored as one JSON blob (metadata + tokens) under a single secure key, with
/// a separate key tracking the currently-selected id. Backward-compatible: the
/// legacy single `nextify/api-token` is migrated into the list on first read.
class NextifyKeyManager {
  static const _store = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    // See nexus_account_store.dart: legacy keychain avoids the macOS
    // keychain-access-groups entitlement that crashes ad-hoc debug builds.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  static const _listKey = 'nextify/keys';
  static const _selectedKey = 'nextify/selected-id';
  static const _legacyKey = 'nextify/api-token';

  final Random _rng;
  NextifyKeyManager({Random? rng}) : _rng = rng ?? Random();

  Future<List<NextifyKeyRecord>> list() async {
    var raw = await _store.read(key: _listKey);
    if (raw == null || raw.trim().isEmpty) {
      await _migrateLegacy();
      raw = await _store.read(key: _listKey);
    }
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final dec = jsonDecode(raw) as List;
      return dec
          .whereType<Map<String, dynamic>>()
          .where((m) => (m['id'] as String?)?.isNotEmpty ?? false)
          .map(NextifyKeyRecord.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// One-time: fold the legacy single token into the new list, then clear it.
  Future<void> _migrateLegacy() async {
    final legacy = (await _store.read(key: _legacyKey))?.trim();
    if (legacy == null || legacy.isEmpty) return;
    final rec = NextifyKeyRecord(
      id: _newId(),
      label: 'My key',
      token: legacy,
      createdAt: DateTime.now(),
    );
    await _writeAll([rec]);
    await _store.write(key: _selectedKey, value: rec.id);
    await _store.delete(key: _legacyKey);
  }

  Future<String?> selectedId() => _store.read(key: _selectedKey);

  /// The currently-selected key, falling back to the first key if the stored
  /// id no longer resolves.
  Future<NextifyKeyRecord?> selected() async {
    final keys = await list();
    if (keys.isEmpty) return null;
    final id = await selectedId();
    if (id != null) {
      for (final r in keys) {
        if (r.id == id) return r;
      }
    }
    return keys.first;
  }

  Future<void> select(String id) => _store.write(key: _selectedKey, value: id);

  /// Adds a key. The first key added auto-becomes the selected one.
  Future<NextifyKeyRecord> add({required String label, required String token}) async {
    final existing = await list();
    final rec = NextifyKeyRecord(
      id: _newId(),
      label: label.trim().isEmpty ? 'Key ${existing.length + 1}' : label.trim(),
      token: token.trim(),
      createdAt: DateTime.now(),
    );
    await _writeAll([...existing, rec]);
    if (existing.isEmpty) await select(rec.id);
    return rec;
  }

  Future<void> rename(String id, String label) async {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return;
    final records = await list();
    await _writeAll(records
        .map((r) => r.id == id
            ? NextifyKeyRecord(
                id: r.id, label: trimmed, token: r.token, createdAt: r.createdAt)
            : r)
        .toList());
  }

  Future<void> remove(String id) async {
    final records = await list();
    final next = records.where((r) => r.id != id).toList();
    await _writeAll(next);
    if (await selectedId() == id) {
      if (next.isEmpty) {
        await _store.delete(key: _selectedKey);
      } else {
        await select(next.first.id);
      }
    }
  }

  Future<bool> hasAny() async => (await list()).isNotEmpty;

  Future<void> _writeAll(List<NextifyKeyRecord> list) => _store.write(
      key: _listKey, value: jsonEncode(list.map((r) => r.toJson()).toList()));

  String _newId() => 'k${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
      '${_rng.nextInt(1296).toRadixString(36)}';
}

final nextifyKeyManagerProvider = Provider<NextifyKeyManager>((ref) {
  return NextifyKeyManager();
});
