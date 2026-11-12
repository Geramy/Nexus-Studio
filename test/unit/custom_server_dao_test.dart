// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nexus_projects_client/infrastructure/database/nexus_database.dart';

void main() {
  late NexusDatabase db;

  setUp(() => db = NexusDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() async => await db.close());

  test('schema is v35 (custom_servers table added)', () {
    expect(db.schemaVersion, 35);
  });

  test('custom server CRUD + client isolation', () async {
    final clientPk = await db.createClientWithDefaults(name: 'Test Client');

    final id = await db.createCustomServer(
      CustomServersCompanion.insert(
        client_fk: clientPk,
        name: 'My VPS',
        host: '203.0.113.5',
        port: const Value(2222),
        sshUser: const Value('ubuntu'),
        sshKeyPath: const Value('/home/u/.ssh/id_ed25519'),
        notes: const Value('prod box'),
      ),
    );
    expect(id, greaterThan(0));

    var list = await db.getCustomServersForClient(clientPk);
    expect(list, hasLength(1));
    expect(list.single.name, 'My VPS');
    expect(list.single.host, '203.0.113.5');
    expect(list.single.port, 2222);
    expect(list.single.sshUser, 'ubuntu');
    expect(list.single.sshKeyPath, '/home/u/.ssh/id_ed25519');

    // Update (full-row, per the codebase `replace` idiom); host + notes change.
    await db.updateCustomServer(CustomServersCompanion(
      server_pk: Value(id),
      client_fk: Value(clientPk),
      name: const Value('My VPS'),
      host: const Value('203.0.113.99'),
      port: const Value(2222),
      sshUser: const Value('ubuntu'),
      sshKeyPath: const Value('/home/u/.ssh/id_ed25519'),
      notes: const Value('renamed'),
    ));
    list = await db.getCustomServersForClient(clientPk);
    expect(list.single.host, '203.0.113.99');
    expect(list.single.notes, 'renamed');
    expect(list.single.name, 'My VPS'); // untouched
    expect(list.single.sshUser, 'ubuntu'); // untouched

    // Client isolation: a different client sees none of this client's servers.
    final otherPk = await db.createClientWithDefaults(name: 'Other');
    expect(await db.getCustomServersForClient(otherPk), isEmpty);

    // Delete.
    await db.deleteCustomServer(id);
    expect(await db.getCustomServersForClient(clientPk), isEmpty);
  });
}
