import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:intl/intl.dart';
import '../database/db_helper.dart';
import 'backup_service.dart';

class CloudBackupService {
  static final CloudBackupService instance = CloudBackupService._internal();
  CloudBackupService._internal();

  /// Creates a WAL-consistent local database snapshot in the specified backup directory
  Future<File?> createLocalSnapshot({String? destinationDirPath}) async {
    try {
      final dbPath = await getDatabasesPath();
      final sourcePath = join(dbPath, 'pharmacy.db');
      final sourceFile = File(sourcePath);

      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final backupFileName = 'pharmacy_db_backup_$timestamp.db';

      late Directory backupDir;
      if (destinationDirPath != null && destinationDirPath.isNotEmpty) {
        backupDir = Directory(destinationDirPath);
      } else {
        backupDir = Directory(join(dbPath, 'backups'));
      }

      if (!await backupDir.exists()) {
        await backupDir.create(recursive: true);
      }

      final backupFilePath = join(backupDir.path, backupFileName);
      final backupFile = File(backupFilePath);

      bool vacuumSuccess = false;
      try {
        final db = await DbHelper.instance.database;
        final escapedPath = backupFilePath.replaceAll("'", "''");
        await db.execute("VACUUM INTO '$escapedPath';");
        vacuumSuccess = await backupFile.exists();
      } catch (e) {
        debugPrint("CloudBackupService VACUUM INTO fallback: $e");
      }

      if (!vacuumSuccess) {
        if (!await sourceFile.exists()) {
          debugPrint("Backup Error: Database file not found at $sourcePath");
          return null;
        }
        try {
          final db = await DbHelper.instance.database;
          await db.rawQuery('PRAGMA wal_checkpoint(FULL);');
        } catch (_) {}
        await sourceFile.copy(backupFilePath);
      }

      final isValid = await BackupService.verifyDatabaseIntegrity(backupFile);
      if (!isValid) {
        if (await backupFile.exists()) await backupFile.delete();
        debugPrint("CloudBackupService: Snapshot failed SQLite integrity verification.");
        return null;
      }

      debugPrint("Backup successful: ${backupFile.path}");
      return backupFile;
    } catch (e) {
      debugPrint("Backup Snapshot Error: $e");
      return null;
    }
  }

  /// Lists all local snapshots sorted by timestamp descending
  Future<List<FileSystemEntity>> listLocalSnapshots({String? destinationDirPath}) async {
    try {
      final dbPath = await getDatabasesPath();
      final backupDir = Directory(destinationDirPath ?? join(dbPath, 'backups'));

      if (!await backupDir.exists()) return [];

      final files = (await backupDir.list().toList())
          .where((f) => f is File && f.path.endsWith('.db'))
          .toList();
      final modTimes = <String, DateTime>{};
      for (final f in files) {
        try {
          modTimes[f.path] = (await f.stat()).modified;
        } catch (_) {
          modTimes[f.path] = DateTime.fromMillisecondsSinceEpoch(0);
        }
      }
      files.sort((a, b) =>
          (modTimes[b.path] ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(modTimes[a.path] ?? DateTime.fromMillisecondsSinceEpoch(0)));
      return files;
    } catch (e) {
      debugPrint("List Snapshots Error: $e");
      return [];
    }
  }
}
