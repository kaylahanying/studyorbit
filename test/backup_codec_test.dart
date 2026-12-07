import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:studyorbit/data/backup_codec.dart';
import 'package:studyorbit/data/snapshot_codec.dart';
import 'package:studyorbit/domain/study_state.dart';
import 'package:studyorbit/domain/task.dart';

void main() {
  final codec = BackupCodec();
  const password = 'synthetic-test-password';
  final snapshot = StudySnapshot(
    tasks: [StudyTask(id: 'a', title: 'Synthetic homework', subject: 'Math',
      due: null, minutes: 30, spentSeconds: 60, remainingSeconds: 1740,
      scheduledFor: DateTime(2026, 11, 3), windowStartMinute: 1140, windowEndMinute: 1200)],
    evidence: [TextEvidence(id: 'capture', text: 'Synthetic evidence',
      createdAt: DateTime(2026, 11, 2))],
    focusRecords: [StudyFocusRecord(id: 'segment', taskId: 'a',
      taskTitle: 'Synthetic homework', subject: 'Math',
      startedAt: DateTime(2026, 11, 2, 16), endedAt: DateTime(2026, 11, 2, 16, 1),
      focusedSeconds: 60)],
    tomorrowSubjects: {'Math'}, coursesDate: DateTime(2026, 11, 3),
  );
  late Uint8List encrypted;
  setUpAll(() async { encrypted = await codec.encode(snapshot, password); });

  test('Password backup round-trips this app schema without plaintext content', () async {
    expect(utf8.decode(encrypted), isNot(contains('Synthetic homework')));
    expect(utf8.decode(encrypted), isNot(contains('Synthetic evidence')));
    final restored = await codec.decode(encrypted, password);
    expect(restored.toJson(), snapshot.toJson());
    expect(restored.tasks.single.due, isNull);
    expect(restored.focusRecords.single.focusedSeconds, 60);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('Wrong password and altered ciphertext fail authentication', () async {
    await expectLater(codec.decode(encrypted, 'another-test-password'),
      throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'authentication')));
    final json = jsonDecode(utf8.decode(encrypted)) as Map<String, dynamic>;
    final ciphertext = base64Decode(json['ciphertext'] as String);
    ciphertext[ciphertext.length ~/ 2] ^= 1;
    final changed = Uint8List.fromList(utf8.encode(jsonEncode({
      ...json, 'ciphertext': base64Encode(ciphertext),
    })));
    await expectLater(codec.decode(changed, password),
      throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'authentication')));
    expect(snapshot.tasks.single.remainingSeconds, 1740);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('Malformed headers, unsupported work factors, truncation, and short passwords are rejected', () async {
    final json = jsonDecode(utf8.decode(encrypted)) as Map<String, dynamic>;
    await expectLater(codec.decode(Uint8List.fromList([1, 2, 3]), password),
      throwsA(isA<RepositoryException>()));
    for (final header in [
      {...json, 'iterations': 1}, {...json, 'version': 1},
      {...json, 'cipher': 'none'}, {...json, 'apiKey': 'forbidden'},
      {...json, 'nonce': base64Encode([1])},
    ]) {
      await expectLater(codec.decode(Uint8List.fromList(utf8.encode(jsonEncode(header))), password),
        throwsA(isA<RepositoryException>()));
    }
    await expectLater(codec.encode(snapshot, 'short'), throwsA(isA<RepositoryException>()));
    await expectLater(codec.decode(Uint8List(BackupCodec.maxBackupBytes + 1), password),
      throwsA(isA<RepositoryException>()));
  });

  test('Old version 2 encrypted backups migrate absent calendar fields without losing actual study', () async {
    final oldPayload = snapshot.toJson();
    final task = (oldPayload['tasks'] as List).single as Map<String, dynamic>;
    for (final field in ['scheduledFor', 'windowStartMinute', 'windowEndMinute',
      'editTargetId', 'editBaseHash']) {
      task.remove(field);
    }
    // Encrypt the historical schema directly; current encode canonicalizes and
    // would otherwise fill its optional fields before this migration is tested.
    final salt = BackupCodec.randomBytes(16);
    final key = await Pbkdf2(macAlgorithm: Hmac.sha256(),
      iterations: BackupCodec.iterations, bits: 256).deriveKey(
        secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    final box = await AesGcm.with256bits().encrypt(utf8.encode(jsonEncode(oldPayload)),
      secretKey: key, nonce: BackupCodec.randomBytes(12),
      aad: utf8.encode('StudyOrbit study library|2|PBKDF2-HMAC-SHA256|600000|AES-256-GCM'));
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'StudyOrbit study library', 'version': 2,
      'kdf': 'PBKDF2-HMAC-SHA256', 'iterations': BackupCodec.iterations,
      'cipher': 'AES-256-GCM', 'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce), 'ciphertext': base64Encode(box.cipherText),
      'tag': base64Encode(box.mac.bytes),
    })));
    final migrated = await codec.decode(bytes, password);
    expect(migrated.tasks.single.scheduledFor, isNull);
    expect(migrated.tasks.single.windowStartMinute, isNull);
    expect(migrated.tasks.single.windowEndMinute, isNull);
    expect(migrated.tasks.single.editTargetId, isEmpty);
    expect(migrated.tasks.single.editBaseHash, isEmpty);
    expect(migrated.tasks.single.spentSeconds, 60);
    expect(migrated.tasks.single.remainingSeconds, 1740);
    expect(migrated.focusRecords.single.focusedSeconds, 60);
    expect(migrated.evidence.single.text, 'Synthetic evidence');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
