import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:studyorbit/data/local_repository.dart';
import 'package:studyorbit/data/snapshot_codec.dart';
import 'package:studyorbit/domain/study_state.dart';
import 'package:studyorbit/domain/task.dart';

class MemoryLegacy implements LegacyStore {
  MemoryLegacy(this.raw);
  String? raw;
  bool failRemove = false;
  int removals = 0;
  @override
  Future<String?> read() async => raw;
  @override
  Future<void> remove() async {
    removals++;
    if (failRemove) throw StateError('Storage unavailable');
    raw = null;
  }
}

class DiscardingSecureStorage extends FlutterSecureStorage {
  @override
  Future<void> write({required String key, required String? value,
    AppleOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions,
    WebOptions? webOptions, AppleOptions? mOptions, WindowsOptions? wOptions}) async {}
}

class FailingErasureSecureStorage extends FlutterSecureStorage {
  bool failIntentWrite = false;
  bool discardIntentWrite = false;
  bool failIntentDelete = false;

  @override
  Future<void> write({required String key, required String? value,
    AppleOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions,
    WebOptions? webOptions, AppleOptions? mOptions, WindowsOptions? wOptions}) async {
    if (key.endsWith('.erasure_pending')) {
      if (failIntentWrite) throw StateError('Secure storage unavailable');
      if (discardIntentWrite) return;
    }
    await super.write(key: key, value: value, iOptions: iOptions,
      aOptions: aOptions, lOptions: lOptions, webOptions: webOptions,
      mOptions: mOptions, wOptions: wOptions);
  }

  @override
  Future<void> delete({required String key,
    AppleOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions,
    WebOptions? webOptions, AppleOptions? mOptions, WindowsOptions? wOptions}) async {
    if (key.endsWith('.erasure_pending') && failIntentDelete) {
      throw StateError('Secure storage unavailable');
    }
    await super.delete(key: key, iOptions: iOptions, aOptions: aOptions,
      lOptions: lOptions, webOptions: webOptions, mOptions: mOptions, wOptions: wOptions);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late MemoryLegacy legacy;
  late LocalRepository repository;
  const boxName = 'repository_regression';
  Map<String, dynamic> oldTask() => {
    'id': 'task-1', 'title': 'Sensitive study title', 'subject': '数学',
    'due': '2026-11-03T00:00:00.000', 'minutes': 30, 'kind': 0,
    'difficulty': 2, 'weak': false, 'done': false, 'spentSeconds': 90,
    'steps': ['Read notes'], 'deferredUntil': null,
  };
  Map<String, dynamic> oldLibrary() => {
    'version': 1, 'tasks': [oldTask()], 'history': [],
    'tomorrowSubjects': ['数学'], 'deletePhotos': true,
  };

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('studyorbit-vault-');
    legacy = MemoryLegacy(jsonEncode(oldLibrary()));
    repository = LocalRepository(boxName: boxName, legacy: legacy,
      initialize: () async => Hive.init(directory.path));
  });
  tearDown(() async {
    await repository.close();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('Migration commits encrypted data before removing legacy and never dates undated courses', () async {
    final migrated = await repository.load();
    expect(migrated.tasks.single.subject, 'Math');
    expect(migrated.tasks.single.spentSeconds, 90);
    expect(migrated.tasks.single.remainingSeconds, 1710);
    expect(migrated.tasks.single.dueTimeKnown, isFalse);
    expect(migrated.tasks.single.scheduledFor, isNull);
    expect(migrated.tasks.single.windowStartMinute, isNull);
    expect(migrated.tasks.single.windowEndMinute, isNull);
    expect(migrated.tasks.single.editTargetId, isEmpty);
    expect(migrated.tasks.single.editBaseHash, isEmpty);
    expect(migrated.tasks.single.toJson()['due'], '2026-11-03');
    expect(migrated.tomorrowSubjects, {'Math'});
    expect(migrated.coursesDate, isNull);
    expect(legacy.raw, isNull);
    final box = Hive.box<dynamic>(boxName);
    final envelope = box.get('snapshot_${box.get('active')}') as String;
    expect(envelope, isNot(contains('Sensitive study title')));
    await repository.close();
    final reopened = await repository.load();
    expect(reopened.toJson(), migrated.toJson());
  });

  test('Malformed, unknown-version, duplicate, and incomplete legacy data remain untouched', () async {
    final invalid = <String>[
      '{broken',
      jsonEncode({...oldLibrary(), 'version': 99}),
      jsonEncode({...oldLibrary(), 'apiKey': 'not-allowed'}),
      jsonEncode({...oldLibrary(), 'tasks': [oldTask(), oldTask()]}),
      jsonEncode({...oldLibrary(), 'tasks': [{...oldTask(), 'due': '2026-02-30T00:00:00.000'}]}),
      jsonEncode({...oldLibrary(), 'tasks': [{...oldTask()}..remove('steps')]}),
      jsonEncode({...oldLibrary(), 'tasks': [{...oldTask(), 'done': 'false'}]}),
    ];
    for (final raw in invalid) {
      legacy.raw = raw;
      await expectLater(repository.load(), throwsA(isA<RepositoryException>()));
      expect(legacy.raw, raw);
      expect(legacy.removals, 0);
      expect(Hive.box<dynamic>(boxName).get('active'), -1);
    }
  });

  test('Secure storage failure never falls back to plaintext or removes legacy', () async {
    await repository.close();
    repository = LocalRepository(boxName: boxName, legacy: legacy,
      secureStorage: DiscardingSecureStorage(), initialize: () async => Hive.init(directory.path));
    final raw = legacy.raw;
    await expectLater(repository.load(), throwsA(isA<RepositoryException>()));
    expect(legacy.raw, raw);
    expect(legacy.removals, 0);
    expect(await Hive.boxExists(boxName), isFalse);
  });

  test('Failed legacy cleanup is a warning after success, not duplicate migration', () async {
    legacy.failRemove = true;
    final migrated = await repository.load();
    expect(migrated.tasks.length, 1);
    expect(repository.warning, contains('plaintext copy'));
    expect(legacy.raw, isNotNull);
    final box = Hive.box<dynamic>(boxName);
    final active = box.get('active');
    final reloaded = await repository.load();
    expect(reloaded.toJson(), migrated.toJson());
    expect(box.get('active'), active);
    expect(repository.warning, contains('plaintext copy'));
    expect(legacy.removals, 2);
    legacy.failRemove = false;
    expect((await repository.load()).toJson(), migrated.toJson());
    expect(box.get('active'), active);
    expect(legacy.raw, isNull);
    expect(repository.warning, isNull);
  });

  for (final replace in [false, true]) {
    test('${replace ? 'Replacement' : 'Save'} retries legacy cleanup without losing warnings or encrypted commits', () async {
      legacy.failRemove = true;
      final migrated = await repository.load();
      final box = Hive.box<dynamic>(boxName);
      final initialActive = box.get('active') as int;
      final latest = migrated.copyWith(tasks: [
        StudyTask.fromJson({...migrated.tasks.single.toJson(), 'title': 'Latest private study title'}),
      ]);
      Future<void> persist() => replace ? repository.replace(latest) : repository.save(latest);

      await persist();
      expect(legacy.removals, 2);
      expect(legacy.raw, isNotNull);
      expect(repository.warning, contains('plaintext copy'));
      expect(box.get('active'), 1 - initialActive);

      legacy.failRemove = false;
      await persist();
      expect(legacy.removals, 3);
      expect(legacy.raw, isNull);
      expect(repository.warning, isNull);
      expect(box.get('active'), initialActive);
      final envelope = box.get('snapshot_$initialActive') as String;
      expect(envelope, isNot(contains('Latest private study title')));
      expect(box.containsKey('snapshot_${1 - initialActive}'), isFalse);

      await repository.close();
      expect((await repository.load()).toJson(), latest.toJson());
      expect(box.isOpen, isFalse);
      expect(Hive.box<dynamic>(boxName).get('active'), initialActive);
    });
  }

  test('Encrypted-frame and legacy cleanup warnings clear independently after successful cleanup', () async {
    legacy.failRemove = true;
    final migrated = await repository.load();
    final latest = migrated.copyWith(tasks: [
      StudyTask.fromJson({...migrated.tasks.single.toJson(), 'title': 'Latest encrypted title'}),
    ]);
    Future<void> failCompaction() => IOOverrides.runZoned(
      () => repository.save(latest),
      // The open vault remains writable; only creation of compaction output fails.
      createFile: (path) => throw FileSystemException('Compaction output unavailable', path),
    );

    await failCompaction();
    expect(repository.warning, contains('older encrypted frames'));
    expect(repository.warning, contains('plaintext copy'));
    final active = Hive.box<dynamic>(boxName).get('active');

    // Reopening also lets Hive retry a previously failed compaction.
    await repository.close();
    expect((await repository.load()).toJson(), latest.toJson());
    expect(Hive.box<dynamic>(boxName).get('active'), active);
    expect(repository.warning, contains('older encrypted frames'));
    expect(repository.warning, contains('plaintext copy'));
    await repository.save(latest);
    expect(repository.warning, isNot(contains('older encrypted frames')));
    expect(repository.warning, contains('plaintext copy'));

    await failCompaction();
    expect(repository.warning, contains('older encrypted frames'));
    expect(repository.warning, contains('plaintext copy'));
    legacy.failRemove = false;
    expect((await repository.load()).toJson(), latest.toJson());
    expect(legacy.raw, isNull);
    expect(repository.warning, contains('older encrypted frames'));
    expect(repository.warning, isNot(contains('plaintext copy')));

    await repository.close();
    expect((await repository.load()).toJson(), latest.toJson());
    await repository.save(latest);
    expect(repository.warning, isNull);
    expect((await repository.load()).toJson(), latest.toJson());
  });

  test('Vault authentication failure refuses ordinary writes; confirmed replacement recovers', () async {
    final saved = await repository.load();
    final box = Hive.box<dynamic>(boxName);
    final active = box.get('active');
    final key = 'snapshot_$active';
    final envelope = jsonDecode(box.get(key) as String) as Map<String, dynamic>;
    final tag = base64Decode(envelope['tag'] as String)..[0] ^= 1;
    await box.put(key, jsonEncode({...envelope, 'tag': base64Encode(tag)}));
    await expectLater(repository.load(), throwsA(isA<RepositoryException>()));
    await expectLater(repository.save(StudySnapshot()), throwsA(isA<RepositoryException>()));
    expect(box.get('active'), active);
    await repository.replace(saved);
    expect((await repository.load()).tasks.single.title, 'Sensitive study title');
  });

  test('A missing key never creates an empty vault over existing data', () async {
    await repository.load();
    await repository.close();
    await const FlutterSecureStorage().delete(key: '$boxName.encryption_key');
    await expectLater(repository.load(), throwsA(isA<RepositoryException>()));
    expect(await Hive.boxExists(boxName), isTrue);
  });

  test('Pending erasure blocks surviving plaintext across repository restarts until deletion succeeds', () async {
    legacy.failRemove = true;
    final saved = await repository.load();
    final deletionFailed = throwsA(isA<RepositoryException>()
      .having((error) => error.code, 'code', 'delete_failed'));
    await expectLater(repository.deleteAll(), deletionFailed);
    expect(await Hive.boxExists(boxName), isFalse);
    expect(legacy.raw, isNotNull);
    await expectLater(repository.load(), deletionFailed);
    await expectLater(repository.save(saved), deletionFailed);

    await repository.close();
    repository = LocalRepository(boxName: boxName, legacy: legacy,
      initialize: () async => Hive.init(directory.path));
    await expectLater(repository.load(), deletionFailed);
    await expectLater(repository.save(saved), deletionFailed);
    expect(await Hive.boxExists(boxName), isFalse);
    expect(legacy.raw, isNotNull);

    legacy.failRemove = false;
    await repository.deleteAll();
    expect(legacy.raw, isNull);
    expect(await const FlutterSecureStorage().read(key: '$boxName.encryption_key'), isNull);
    expect(await const FlutterSecureStorage().read(key: '$boxName.erasure_pending'), isNull);
    expect((await repository.load()).tasks, isEmpty);
    expect(repository.warning, isNull);
  });

  for (final discard in [false, true]) {
    test('${discard ? 'Discarded' : 'Failed'} erasure-intent write leaves both data stores untouched and blocks cached access', () async {
      await repository.close();
      final secure = FailingErasureSecureStorage();
      repository = LocalRepository(boxName: boxName, legacy: legacy,
        secureStorage: secure, initialize: () async => Hive.init(directory.path));
      legacy.failRemove = true;
      final saved = await repository.load();
      final box = Hive.box<dynamic>(boxName);
      final active = box.get('active');
      final envelope = box.get('snapshot_$active');
      final plaintext = legacy.raw;
      final removals = legacy.removals;
      secure.failIntentWrite = !discard;
      secure.discardIntentWrite = discard;
      final deletionFailed = throwsA(isA<RepositoryException>()
        .having((error) => error.code, 'code', 'delete_failed'));

      await expectLater(repository.deleteAll(), deletionFailed);
      await expectLater(repository.load(), deletionFailed);
      await expectLater(repository.save(saved), deletionFailed);
      expect(box.isOpen, isTrue);
      expect(box.get('active'), active);
      expect(box.get('snapshot_$active'), envelope);
      expect(legacy.raw, plaintext);
      expect(legacy.removals, removals);
      expect(repository.warning, contains('plaintext copy'));

      secure.failIntentWrite = false;
      secure.discardIntentWrite = false;
      legacy.failRemove = false;
      await repository.deleteAll();
      expect(legacy.raw, isNull);
      expect((await repository.load()).tasks, isEmpty);
    });
  }

  test('Confirmed replacement finishes pending erasure without importing surviving plaintext', () async {
    legacy.failRemove = true;
    await repository.load();
    final deletionFailed = throwsA(isA<RepositoryException>()
      .having((error) => error.code, 'code', 'delete_failed'));
    await expectLater(repository.deleteAll(), deletionFailed);
    await repository.close();
    repository = LocalRepository(boxName: boxName, legacy: legacy,
      initialize: () async => Hive.init(directory.path));
    final restored = StudySnapshot(tasks: [
      StudyTask(id: 'restored', title: 'Backup task', subject: 'English', due: null, minutes: 20),
    ]);
    await expectLater(repository.replace(restored), deletionFailed);
    expect(await Hive.boxExists(boxName), isFalse);
    expect(legacy.raw, isNotNull);

    legacy.failRemove = false;
    await repository.replace(restored);
    expect((await repository.load()).toJson(), restored.toJson());
    expect(legacy.raw, isNull);
    expect(repository.warning, isNull);
    expect(await const FlutterSecureStorage().read(key: '$boxName.erasure_pending'), isNull);
    await repository.close();
    expect((await repository.load()).toJson(), restored.toJson());
  });

  test('Failure to finalize erasure keeps access blocked until the last marker is removed', () async {
    await repository.close();
    final secure = FailingErasureSecureStorage();
    repository = LocalRepository(boxName: boxName, legacy: legacy,
      secureStorage: secure, initialize: () async => Hive.init(directory.path));
    await repository.load();
    secure.failIntentDelete = true;
    final deletionFailed = throwsA(isA<RepositoryException>()
      .having((error) => error.code, 'code', 'delete_failed'));
    await expectLater(repository.deleteAll(), deletionFailed);
    expect(await Hive.boxExists(boxName), isFalse);
    expect(legacy.raw, isNull);
    expect(await secure.read(key: '$boxName.encryption_key'), isNull);
    expect(await secure.read(key: '$boxName.erasure_pending'), isNotNull);
    await repository.close();
    repository = LocalRepository(boxName: boxName, legacy: legacy,
      secureStorage: secure, initialize: () async => Hive.init(directory.path));
    await expectLater(repository.load(), deletionFailed);

    secure.failIntentDelete = false;
    await repository.deleteAll();
    expect(await secure.read(key: '$boxName.erasure_pending'), isNull);
    expect((await repository.load()).tasks, isEmpty);
  });

  test('Snapshot validation rejects impossible dates, cycles, duplicate ids, and secrets', () {
    final task = StudyTask(id: 'a', title: 'Read', subject: 'English', due: null, minutes: 30);
    final snapshot = StudySnapshot(tasks: [task]);
    expect(() => SnapshotCodec.encode(snapshot.copyWith(tasks: [task, task])),
      throwsA(isA<RepositoryException>()));
    final json = snapshot.toJson();
    expect(() => StudySnapshot.fromJson({...json, 'credentials': {}}), throwsFormatException);
    expect(() => StudyTask.fromJson({...task.toJson(), 'due': '2026-02-30'}), throwsFormatException);
    expect(() => StudySnapshot.fromJson({...json, 'coursesDate': '2026-13-01'}), throwsFormatException);
    expect(() => PlanAdvice.fromJson({
      'order': ['a', 'b'], 'dependencies': {'a': ['b'], 'b': ['a']},
      'reasons': {}, 'suggestions': [],
    }), throwsFormatException);
  });
}
