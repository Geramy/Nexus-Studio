// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:flutter_test/flutter_test.dart';

import 'package:nexus_projects_client/infrastructure/nextify/nextify_key_store.dart';

void main() {
  group('NextifyKeyRecord', () {
    test('json round-trip preserves fields', () {
      final rec = NextifyKeyRecord(
        id: 'k1',
        label: 'Web',
        token: 'nxt_abc123xyz',
        createdAt: DateTime.utc(2026, 11, 12, 10),
      );
      final back = NextifyKeyRecord.fromJson(rec.toJson());
      expect(back.id, 'k1');
      expect(back.label, 'Web');
      expect(back.token, 'nxt_abc123xyz');
      expect(back.createdAt, DateTime.utc(2026, 11, 12, 10));
    });

    test('maskedToken hides the middle of a long key', () {
      final rec = NextifyKeyRecord(
        id: 'k',
        label: 'x',
        token: 'nxt_Koj7lEtKQgEW7iWapIzYspN9OyZldUszkbSbaaInwe0',
        createdAt: DateTime.now(),
      );
      expect(rec.maskedToken.startsWith('nxt_Ko'), true);
      expect(rec.maskedToken.endsWith('we0'), true);
      // The secret middle is not exposed.
      expect(rec.maskedToken.contains('lEtKQg'), false);
      expect(rec.maskedToken.length, lessThan(rec.token.length));
    });

    test('maskedToken handles short/empty tokens', () {
      final short = NextifyKeyRecord(
          id: 'a', label: '', token: 'abc', createdAt: DateTime.now());
      expect(short.maskedToken, contains('…'));
      final empty = NextifyKeyRecord(
          id: 'b', label: '', token: '', createdAt: DateTime.now());
      expect(empty.maskedToken, '—');
    });

    test('fromJson tolerates missing/odd fields', () {
      final rec = NextifyKeyRecord.fromJson({'id': 'z'});
      expect(rec.id, 'z');
      expect(rec.label, 'Key');
      expect(rec.token, '');
      expect(rec.createdAt.isBefore(DateTime.now()), true);
    });
  });
}
