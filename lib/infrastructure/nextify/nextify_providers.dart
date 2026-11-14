// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'nextify_client.dart';
import 'nextify_key_store.dart';
import 'nextify_models.dart';

/// All of the customer's Nextify keys (label + masked token + …).
final nextifyKeysProvider = FutureProvider<List<NextifyKeyRecord>>((ref) async {
  return ref.watch(nextifyKeyManagerProvider).list();
});

/// The id of the currently-selected key (null when there are none). Falls back
/// to the first key, mirroring [NextifyKeyManager.selected()].
final nextifySelectedKeyIdProvider = FutureProvider<String?>((ref) async {
  final mgr = ref.watch(nextifyKeyManagerProvider);
  final sel = await mgr.selectedId();
  if (sel != null) return sel;
  final list = await mgr.list();
  return list.isEmpty ? null : list.first.id;
});

/// A [NextifyClient] built from the **selected** key, or null when no key is
/// set. Re-reads the keychain on each access, so a freshly added/selected key
/// is picked up without manual invalidation.
final nextifyClientProvider = FutureProvider<NextifyClient?>((ref) async {
  final rec = await ref.watch(nextifyKeyManagerProvider).selected();
  final token = rec?.token.trim() ?? '';
  if (token.isEmpty) return null;
  return NextifyClient(token);
});

/// The selected key's account, or null (no key / not reachable). Surfaced on
/// the Account page + Hosting tab.
final nextifyAccountProvider = FutureProvider<NextifyAccount?>((ref) async {
  final client = await ref.watch(nextifyClientProvider.future);
  if (client == null) return null;
  try {
    return await client.me();
  } catch (_) {
    return null;
  }
});
