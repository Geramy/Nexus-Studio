// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:drift/drift.dart';

import 'client.dart';

/// Custom deployment servers — the user's own boxes (host / port / SSH key)
/// they can deploy to, as an alternative to Nextify. Client-scoped so each
/// client's servers stay isolated (same pattern as [InferenceServers]).
class CustomServers extends Table {
  IntColumn get server_pk => integer().autoIncrement()();
  IntColumn get client_fk => integer().references(Clients, #client_pk)();

  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get host => text()(); // hostname or IP
  IntColumn get port => integer().withDefault(const Constant(22))(); // SSH port
  TextColumn get sshUser => text().withDefault(const Constant('root'))();
  // Path to an OpenSSH private key on this machine (e.g. ~/.ssh/id_ed25519).
  // Empty = use the Nexus Studio deploy key.
  TextColumn get sshKeyPath => text().withDefault(const Constant(''))();
  TextColumn get notes => text().withDefault(const Constant(''))();
  TextColumn get metadataJson => text().withDefault(const Constant('{}'))();

  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}
