import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../utils/theme_constants.dart';
import 'app_notification_service.dart';
import 'server_config_service.dart';
import 'supabase_sync_service.dart';

class RemoteVersionInfo {
  final String latestVersion;
  final String minSupportedVersion;
  final String releaseName;
  final String releaseNotes;
  final String directZipUrl;
  final bool isMandatory;

  RemoteVersionInfo({
    required this.latestVersion,
    required this.minSupportedVersion,
    required this.releaseName,
    required this.releaseNotes,
    required this.directZipUrl,
    required this.isMandatory,
  });
}

class UpdateCheckerService {
  static const String _defaultRepoOwner = 'jiyadpn0';
  static const String _defaultRepoName = 'pharmacy_app';
  static const String defaultCodeVersion = '4.6.3';

  static String _activeVersion = defaultCodeVersion;

  /// Returns the currently active version of the application.
  static String get currentVersion => _activeVersion;

  /// Initializes the version service by reading persisted version overrides.
  static Future<void> init() async {
    try {
      String foundVersion = defaultCodeVersion;

      if (!kDebugMode) {
        // Read version.json in app directory (ground truth for actual files on disk)
        try {
          final appExePath = Platform.resolvedExecutable;
          final appDir = File(appExePath).parent.path;
          final versionFile = File('$appDir${Platform.pathSeparator}version.json');
          if (await versionFile.exists()) {
            final content = await versionFile.readAsString();
            final Map<String, dynamic> data = jsonDecode(content);
            final String fileVer = (data['version'] ?? '').toString().trim();
            if (fileVer.isNotEmpty) {
              foundVersion = fileVer;
            }
          }
        } catch (_) {}
      }

      _activeVersion = foundVersion;
    } catch (_) {}
  }

  /// Persists an installed version tag locally.
  static Future<void> saveInstalledVersion(String version) async {
    final cleanVer = version.replaceAll(RegExp(r'^[vV]'), '').trim();
    if (cleanVer.isEmpty) return;

    _activeVersion = cleanVer;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('installed_app_version', cleanVer);
    } catch (_) {}

    try {
      final appExePath = Platform.resolvedExecutable;
      final appDir = File(appExePath).parent.path;
      final versionFile = File('$appDir${Platform.pathSeparator}version.json');
      await versionFile.writeAsString(jsonEncode({'version': cleanVer}));
    } catch (_) {}
  }

  /// Compares two semver strings (returns > 0 if v1 > v2, < 0 if v1 < v2, 0 if equal).
  static int compareSemver(String v1, String v2) {
    String clean(String v) => v.replaceAll(RegExp(r'^[vV]'), '').split('+').first.split('-').first.trim();
    List<int> parts1 = clean(v1).split('.').map((e) => int.tryParse(e) ?? 0).toList();
    List<int> parts2 = clean(v2).split('.').map((e) => int.tryParse(e) ?? 0).toList();

    for (int i = 0; i < 3; i++) {
      int p1 = i < parts1.length ? parts1[i] : 0;
      int p2 = i < parts2.length ? parts2[i] : 0;
      if (p1 > p2) return 1;
      if (p1 < p2) return -1;
    }
    return 0;
  }

  static bool isVersionNewer(String latestTag, String currentVersion) {
    return compareSemver(latestTag, currentVersion) > 0;
  }

  /// Queries the remote Supabase `app_versions` table for version policies and mandatory minimums.
  static Future<RemoteVersionInfo?> fetchSupabaseVersionPolicy({
    @visibleForTesting http.Client? httpClient,
  }) async {
    final config = ServerConfigService.instance;
    final url = ServerConfigService.cleanServerUrl(config.supabaseUrl);
    final key = config.supabaseAnonKey.trim();
    if (url.isEmpty || key.isEmpty) return null;

    try {
      final uri = Uri.parse('$url/rest/v1/app_versions?select=*&order=created_at.desc&limit=1');
      final client = httpClient ?? config.httpClient;
      final res = await client
          .get(uri, headers: config.restHeaders)
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
          final row = decoded.first as Map;
          final String latestVer = (row['version'] ?? '').toString().trim();
          final String minVer = (row['min_supported_version'] ?? '1.0.0').toString().trim();
          final bool isMandatory = row['is_mandatory'] == true || compareSemver(minVer, currentVersion) > 0;
          return RemoteVersionInfo(
            latestVersion: latestVer,
            minSupportedVersion: minVer,
            releaseName: (row['release_name'] ?? 'PharmaPro ERP Update').toString(),
            releaseNotes: (row['release_notes'] ?? '').toString(),
            directZipUrl: (row['download_url'] ?? '').toString(),
            isMandatory: isMandatory,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Checks GitHub Releases or Supabase for updates.
  static Future<void> checkForUpdates(
    BuildContext context, {
    bool silent = false,
    String? repoPath,
    @visibleForTesting http.Client? httpClient,
  }) async {
    if (kDebugMode && silent && httpClient == null) return;

    final prefs = await SharedPreferences.getInstance();
    String targetRepo = repoPath?.trim() ?? '';
    if (targetRepo.isEmpty || !targetRepo.contains('/')) {
      targetRepo = prefs.getString('github_repo_path') ?? '$_defaultRepoOwner/$_defaultRepoName';
    }

    bool loadingDialogOpen = false;
    BuildContext? loadingDialogContext;

    void closeLoadingDialog() {
      if (!loadingDialogOpen) return;
      loadingDialogOpen = false;
      final dialogCtx = loadingDialogContext;
      loadingDialogContext = null;
      if (dialogCtx != null && dialogCtx.mounted) {
        Navigator.of(dialogCtx).pop();
      } else if (context.mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    if (!silent && context.mounted) {
      loadingDialogOpen = true;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          loadingDialogContext = ctx;
          final c = AppColors.of(ctx);
          return Center(
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: 380,
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: c.cardBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 38,
                      child: Center(
                        child: Text(
                          "Checking for Updates ($targetRepo)...",
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: c.primaryText),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    }

    try {
      // 1. Check Supabase remote version control policy
      RemoteVersionInfo? cloudPolicy;
      try {
        cloudPolicy = await fetchSupabaseVersionPolicy(httpClient: httpClient);
      } catch (_) {}

      final client = httpClient ?? ServerConfigService.instance.httpClient;
      final url = Uri.parse('https://api.github.com/repos/$targetRepo/releases/latest');
      final response = await client.get(
        url,
        headers: const {
          'User-Agent': 'PharmacyERP-Updater',
          'Accept': 'application/vnd.github.v3+json',
        },
      ).timeout(const Duration(seconds: 10));

      closeLoadingDialog();

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Unexpected GitHub release response format.');
        }
        final Map<String, dynamic> releaseData = decoded;

        final String tagName = (releaseData['tag_name'] ?? '').toString();
        final String releaseName = (releaseData['name'] ?? tagName).toString();
        final String htmlUrl = (releaseData['html_url'] ?? '').toString();
        final String body = (releaseData['body'] ?? 'No release notes provided.').toString();
        final String publishedAt = (releaseData['published_at'] ?? '').toString();

        String directZipUrl = '';
        if (releaseData['assets'] is List && (releaseData['assets'] as List).isNotEmpty) {
          for (var asset in (releaseData['assets'] as List)) {
            if (asset is! Map) continue;
            final String downloadUrl = (asset['browser_download_url'] ?? '').toString();
            if (downloadUrl.toLowerCase().endsWith('.zip')) {
              directZipUrl = downloadUrl;
              break;
            }
          }
        }
        if (directZipUrl.isEmpty && releaseData['zipball_url'] != null) {
          directZipUrl = releaseData['zipball_url'].toString();
        }
        if (directZipUrl.isEmpty && tagName.isNotEmpty) {
          directZipUrl = 'https://github.com/$targetRepo/archive/refs/tags/$tagName.zip';
        }

        final cleanLatest = tagName.replaceAll(RegExp(r'^[vV]'), '').trim();
        final bool isMandatory = (cloudPolicy != null && cloudPolicy.isMandatory) ||
            (cloudPolicy != null && compareSemver(cloudPolicy.minSupportedVersion, currentVersion) > 0);

        if (cleanLatest.isNotEmpty && isVersionNewer(cleanLatest, currentVersion)) {
          AppNotificationService.instance.addNotification(
            title: isMandatory ? "CRITICAL SOFTWARE UPDATE REQUIRED" : "Software Update Available",
            message: "New version v$cleanLatest ($releaseName) is available to install.",
            type: NotificationType.security,
            actionRoute: "server",
          );
          if (context.mounted) {
            _showUpdateAvailableDialog(
              context: context,
              latestVersion: cleanLatest.startsWith('v') ? cleanLatest : 'v$cleanLatest',
              releaseName: releaseName,
              htmlUrl: htmlUrl,
              directZipUrl: directZipUrl,
              body: body,
              publishedAt: publishedAt,
              isMandatory: isMandatory,
            );
          }
        } else if (!silent && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Software is fully up to date! (v$currentVersion)'),
              backgroundColor: Colors.green.shade800,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } else if (cloudPolicy != null &&
          cloudPolicy.latestVersion.isNotEmpty &&
          isVersionNewer(cloudPolicy.latestVersion, currentVersion)) {
        // Fallback: If GitHub API had rate limiting or error, but Supabase Cloud Policy has newer version
        AppNotificationService.instance.addNotification(
          title: cloudPolicy.isMandatory ? "CRITICAL SOFTWARE UPDATE REQUIRED" : "Software Update Available",
          message: "New version v${cloudPolicy.latestVersion} (${cloudPolicy.releaseName}) is available to install.",
          type: NotificationType.security,
          actionRoute: "server",
        );
        if (context.mounted) {
          _showUpdateAvailableDialog(
            context: context,
            latestVersion: 'v${cloudPolicy.latestVersion}',
            releaseName: cloudPolicy.releaseName,
            htmlUrl: 'https://github.com/$targetRepo/releases',
            directZipUrl: cloudPolicy.directZipUrl.isNotEmpty
                ? cloudPolicy.directZipUrl
                : 'https://github.com/$targetRepo/releases/download/v${cloudPolicy.latestVersion}/PharmacyERP_v${cloudPolicy.latestVersion}_Portable.zip',
            body: cloudPolicy.releaseNotes,
            publishedAt: '',
            isMandatory: cloudPolicy.isMandatory,
          );
        }
      } else if (!silent && context.mounted) {
        _showErrorDialog(
          context,
          "GitHub API Error",
          "Returned status code ${response.statusCode} for repository '$targetRepo'.",
        );
      }
    } catch (e) {
      closeLoadingDialog();
      if (!silent && context.mounted) {
        _showErrorDialog(
          context,
          "Connection Error",
          "Unable to check for updates: ${e.toString().replaceAll('Exception: ', '')}",
        );
      }
    }
  }

  static void _showUpdateAvailableDialog({
    required BuildContext context,
    required String latestVersion,
    required String releaseName,
    required String htmlUrl,
    required String directZipUrl,
    required String body,
    required String publishedAt,
    bool isMandatory = false,
  }) {
    String formattedDate = publishedAt;
    try {
      if (publishedAt.isNotEmpty) {
        final dt = DateTime.parse(publishedAt);
        formattedDate = DateFormat('MMM dd, yyyy').format(dt);
      }
    } catch (_) {}

    showDialog(
      context: context,
      barrierDismissible: !isMandatory,
      builder: (ctx) {
        final c = AppColors.of(ctx);
        final Color infoBg = isMandatory
            ? (c.isDark ? Colors.red.shade900.withValues(alpha: 0.25) : Colors.red.shade50)
            : (c.isDark ? Colors.blue.shade900.withValues(alpha: 0.25) : Colors.blue.shade50);
        final Color infoBorder = isMandatory
            ? (c.isDark ? Colors.red.shade700 : Colors.red.shade200)
            : (c.isDark ? Colors.blue.shade700 : Colors.blue.shade200);
        final Color headlineColor = isMandatory
            ? (c.isDark ? Colors.red.shade300 : Colors.red.shade900)
            : c.primaryText;
        final Color versionAccentColor = isMandatory
            ? (c.isDark ? Colors.red.shade300 : Colors.red.shade900)
            : (c.isDark ? Colors.blue.shade300 : Colors.blue.shade900);

        return PopScope(
          canPop: !isMandatory,
          child: AlertDialog(
            backgroundColor: c.surface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: isMandatory ? Colors.red.withValues(alpha: 0.15) : Colors.blue.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    isMandatory ? Icons.warning_rounded : Icons.system_update_rounded,
                    color: isMandatory ? (c.isDark ? Colors.red.shade300 : Colors.red.shade700) : Colors.blue,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    isMandatory ? "Critical Update Required" : "New Update Available!",
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: headlineColor,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isMandatory) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: infoBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: infoBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.lock_clock_rounded,
                            color: c.isDark ? Colors.red.shade300 : Colors.red.shade700,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              "This update includes essential database and sync fixes. Updating is mandatory to prevent data conflicts between PCs.",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: c.isDark ? Colors.red.shade200 : Colors.red.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: infoBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: infoBorder),
                    ),
                    child: Row(
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text("Current: v$currentVersion", style: TextStyle(fontWeight: FontWeight.w600, color: c.secondaryText)),
                            const SizedBox(height: 4),
                            Text("Latest: $latestVersion", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: versionAccentColor)),
                          ],
                        ),
                        const Spacer(),
                        if (formattedDate.isNotEmpty)
                          Chip(
                            avatar: const Icon(Icons.calendar_today_rounded, size: 14),
                            label: Text(formattedDate, style: const TextStyle(fontSize: 11)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(releaseName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: c.primaryText)),
                  const SizedBox(height: 8),
                  Text("RELEASE NOTES:", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.secondaryText)),
                  const SizedBox(height: 6),
                  Container(
                    constraints: const BoxConstraints(maxHeight: 180),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.inputBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.border),
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        body.isEmpty ? "No release details provided." : body,
                        style: TextStyle(fontSize: 12, height: 1.4, color: c.primaryText),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              if (!isMandatory)
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text("LATER", style: TextStyle(color: c.secondaryText, fontWeight: FontWeight.bold)),
                ),
              if (htmlUrl.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () async {
                    if (!isMandatory) Navigator.pop(ctx);
                    final Uri uri = Uri.parse(htmlUrl);
                    if (await canLaunchUrl(uri)) {
                      await launchUrl(uri, mode: LaunchMode.externalApplication);
                    }
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 14),
                  label: const Text("Open in Browser", style: TextStyle(fontSize: 12)),
                ),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  performDirectInAppUpdate(context, directZipUrl, latestVersion);
                },
                icon: const Icon(Icons.download_rounded, size: 16),
                label: Text(
                  isMandatory ? "UPDATE NOW (MANDATORY)" : "UPDATE DIRECTLY IN APP",
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: isMandatory ? Colors.red.shade800 : Colors.blue.shade800,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static const Set<String> _trustedRedirectHosts = {
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
    'github-releases.githubusercontent.com',
  };

  /// Only HTTPS downloads from this project's own GitHub releases (or the
  /// GitHub CDN hosts they redirect to) may be installed. A URL read from the
  /// cloud database is never trusted on its own.
  @visibleForTesting
  static bool isTrustedUpdateUrl(Uri uri, {bool isRedirectHop = false}) {
    if (uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (_trustedRedirectHosts.contains(host)) return isRedirectHop;
    if (host != 'github.com') return false;
    return uri.path.toLowerCase().startsWith('/${_defaultRepoOwner.toLowerCase()}/');
  }

  /// Extracts the 64-hex SHA-256 from a checksum file ("<hash>" or "<hash>  name").
  @visibleForTesting
  static String? parseSha256(String text) {
    final m = RegExp(r'\b([A-Fa-f0-9]{64})\b').firstMatch(text);
    return m?.group(1)?.toLowerCase();
  }

  static Future<String> _fetchChecksum(http.Client client, Uri zipUri) async {
    Uri target = zipUri.replace(path: '${zipUri.path}.sha256', query: '');
    for (int i = 0; i < 5; i++) {
      final req = http.Request('GET', target)..headers['User-Agent'] = 'PharmacyERP-Updater';
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.containsKey('location')) {
        await res.stream.drain<void>();
        target = target.resolve(res.headers['location']!);
        if (!isTrustedUpdateUrl(target, isRedirectHop: true)) {
          throw Exception('Update checksum redirected to an untrusted host.');
        }
        continue;
      }
      if (res.statusCode != 200) {
        throw Exception('Update checksum file (.sha256) is not published for this release.');
      }
      final body = await res.stream.bytesToString();
      final hash = parseSha256(body);
      if (hash == null) throw Exception('Update checksum file is malformed.');
      return hash;
    }
    throw Exception('Too many redirects fetching update checksum.');
  }

  /// Performs a direct in-app update by downloading the update package,
  /// updating local version info, and spawning a detached updater process.
  static Future<void> performDirectInAppUpdate(
    BuildContext context,
    String zipUrl,
    String targetVersion, {
    @visibleForTesting http.Client? httpClient,
    @visibleForTesting Directory? tempDirOverride,
    @visibleForTesting bool skipTrustChecks = false,
  }) async {
    final progressNotifier = ValueNotifier<double>(0.0);
    final statusNotifier = ValueNotifier<String>("Connecting to update server...");

    bool progressDialogOpen = true;
    BuildContext? progressDialogContext;

    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        progressDialogContext = ctx;
        final c = AppColors.of(ctx);
        return AlertDialog(
          backgroundColor: c.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              const Icon(Icons.system_update_rounded, color: Colors.blue, size: 28),
              const SizedBox(width: 12),
              Text("Updating PharmaPro ERP", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: c.primaryText)),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 32,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ValueListenableBuilder<String>(
                      valueListenable: statusNotifier,
                      builder: (context, statusText, _) => Text(
                        statusText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.primaryText),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ValueListenableBuilder<double>(
                  valueListenable: progressNotifier,
                  builder: (context, progress, _) => Column(
                    children: [
                      LinearProgressIndicator(value: progress > 0 ? progress : null, minHeight: 8, borderRadius: BorderRadius.circular(4)),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Text("${(progress * 100).toStringAsFixed(0)}%", style: TextStyle(fontWeight: FontWeight.bold, color: c.secondaryText, fontSize: 11)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    unawaited(
      dialogFuture.whenComplete(() {
        progressNotifier.dispose();
        statusNotifier.dispose();
      }),
    );

    void closeProgressDialog() {
      if (!progressDialogOpen) return;
      progressDialogOpen = false;
      final dCtx = progressDialogContext;
      progressDialogContext = null;
      if (dCtx != null && dCtx.mounted) {
        Navigator.of(dCtx).pop();
      } else if (context.mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    final http.Client client = httpClient ?? http.Client();
    final bool shouldCloseClient = httpClient == null;

    try {
      Uri targetUri = Uri.parse(zipUrl);
      final Uri originalZipUri = targetUri;
      if (!skipTrustChecks && !isTrustedUpdateUrl(targetUri)) {
        throw Exception('Refusing to install an update from an untrusted source (${targetUri.host}).');
      }
      http.StreamedResponse? response;

      int redirectCount = 0;
      while (redirectCount < 5) {
        final request = http.Request('GET', targetUri);
        request.headers['User-Agent'] = 'PharmacyERP-Updater';
        request.headers['Accept'] = 'application/octet-stream, application/zip, */*';

        response = await client.send(request).timeout(const Duration(seconds: 30));

        if (response.statusCode >= 300 && response.statusCode < 400 && response.headers.containsKey('location')) {
          final location = response.headers['location']!;
          await response.stream.drain<void>();
          targetUri = targetUri.resolve(location);
          if (!skipTrustChecks && !isTrustedUpdateUrl(targetUri, isRedirectHop: true)) {
            throw Exception('Update download redirected to an untrusted host (${targetUri.host}).');
          }
          redirectCount++;
        } else {
          break;
        }
      }

      if (response == null || response.statusCode != 200) {
        throw Exception("Download failed with HTTP status code ${response?.statusCode ?? 404}");
      }

      final contentLength = response.contentLength ?? 0;
      final tempDir = tempDirOverride ?? Directory.systemTemp;
      final zipFile = File('${tempDir.path}${Platform.pathSeparator}PharmaPro_Update.zip');
      final extractDir = Directory('${tempDir.path}${Platform.pathSeparator}PharmaPro_Extracted');

      if (await extractDir.exists()) {
        await extractDir.delete(recursive: true);
      }
      await extractDir.create(recursive: true);

      final sink = zipFile.openWrite();
      int downloaded = 0;
      try {
        await response.stream.forEach((chunk) {
          sink.add(chunk);
          downloaded += chunk.length;
          if (contentLength > 0) {
            progressNotifier.value = (downloaded / contentLength).toDouble().clamp(0.0, 0.94);
            statusNotifier.value =
                "Downloading update (${(downloaded / (1024 * 1024)).toStringAsFixed(1)} MB / ${(contentLength / (1024 * 1024)).toStringAsFixed(1)} MB)...";
          } else {
            statusNotifier.value = "Downloading update (${(downloaded / (1024 * 1024)).toStringAsFixed(1)} MB)...";
          }
        });
      } finally {
        await sink.flush();
        await sink.close();
      }

      if (downloaded == 0) {
        throw Exception("Downloaded update package is empty (0 bytes).");
      }

      if (!skipTrustChecks) {
        statusNotifier.value = "Verifying update integrity...";
        final expected = await _fetchChecksum(client, originalZipUri);
        final actual = (await crypto.sha256.bind(zipFile.openRead()).first).toString();
        if (actual != expected) {
          try {
            await zipFile.delete();
          } catch (_) {}
          throw Exception('Update package failed SHA-256 verification. Installation aborted.');
        }
      }

      statusNotifier.value = "Unpacking update files...";
      progressNotifier.value = 0.95;

      final extractResult = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        'Expand-Archive -Path "${zipFile.path}" -DestinationPath "${extractDir.path}" -Force',
      ]);

      if (extractResult.exitCode != 0) {
        throw Exception("Failed to extract update package: ${extractResult.stderr}");
      }

      // Recursively locate the folder containing application binaries (pharmacy_app.exe or flutter_windows.dll)
      Directory sourceDir = extractDir;
      bool foundBinaries = false;
      try {
        final exeCandidates = extractDir.listSync(recursive: true).whereType<File>().where((f) {
          final name = f.uri.pathSegments.last.toLowerCase();
          return name == 'pharmacy_app.exe' || name == 'flutter_windows.dll';
        }).toList();
        if (exeCandidates.isNotEmpty) {
          sourceDir = exeCandidates.first.parent;
          foundBinaries = true;
        }
      } catch (_) {}

      final String sourceFolderPath = sourceDir.path;
      final bool hasMainExe = File('$sourceFolderPath${Platform.pathSeparator}pharmacy_app.exe').existsSync();
      final bool hasFlutterDll = File('$sourceFolderPath${Platform.pathSeparator}flutter_windows.dll').existsSync();
      if (!foundBinaries || (!hasMainExe && !hasFlutterDll)) {
        throw Exception(
          "Update archive is invalid or incomplete: missing pharmacy_app.exe and flutter_windows.dll.",
        );
      }

      final cleanVer = targetVersion.replaceAll(RegExp(r'^[vV]'), '').trim();
      statusNotifier.value = "Applying update (v$cleanVer) and restarting application...";
      progressNotifier.value = 1.0;

      // Cancel active cloud sync jobs and allow HTTP connections to drain cleanly before restart
      try {
        SupabaseSyncService.instance.cancelSync();
        await Future.delayed(const Duration(milliseconds: 500));
      } catch (_) {}

      // Write version.json into the source update directory so robocopy transfers it along with binaries
      try {
        final sourceVersionFile = File('$sourceFolderPath${Platform.pathSeparator}version.json');
        await sourceVersionFile.writeAsString(jsonEncode({'version': cleanVer}));
      } catch (_) {}

      final appExePath = Platform.resolvedExecutable;
      final appExeFile = File(appExePath);
      final appDir = appExeFile.parent.path;
      final exeName = appExeFile.uri.pathSegments.last;

      if (Platform.isWindows) {
        // 1. Only ever run the updater already installed locally; never an
        //    executable that arrived inside the downloaded package.
        final localUpdater = File('$appDir${Platform.pathSeparator}updater.exe');
        final updaterToUse = localUpdater.existsSync() ? localUpdater : null;

        if (updaterToUse != null) {
          // Copy updater to a unique temp path so it is neither in source/target nor locked by an earlier run
          final tempUpdater = File(
            '${tempDir.path}${Platform.pathSeparator}PharmaPro_Updater_${DateTime.now().millisecondsSinceEpoch}.exe',
          );
          await updaterToUse.copy(tempUpdater.path);

          await Process.start(
            tempUpdater.path,
            ['--source', sourceFolderPath, '--target', appDir, '--exe', appExePath],
            mode: ProcessStartMode.detached,
          );
          exit(0);
        }

        // 2. Fallback to resilient robocopy batch script
        final scriptFile = File('${tempDir.path}${Platform.pathSeparator}apply_pharmacy_update.bat');
        final scriptContent = '''
@echo off
setlocal
set "EXE_NAME=$exeName"
set "SRC=$sourceFolderPath"
set "DEST=$appDir"
set "TARGET_EXE=$appExePath"

timeout /t 2 /nobreak > nul
taskkill /F /IM "%EXE_NAME%" > nul 2>&1

:wait_loop
timeout /t 1 /nobreak > nul
tasklist /FI "IMAGENAME eq %EXE_NAME%" 2>NUL | find /I "%EXE_NAME%" >NUL
if "%ERRORLEVEL%"=="0" goto wait_loop

timeout /t 1 /nobreak > nul

:: Use robocopy for robust replacement of files and directories
robocopy "%SRC%" "%DEST%" /E /IS /IT /NP /NJH /NJS /R:3 /W:1 > nul
if %ERRORLEVEL% LEQ 7 goto start_app

:: Fallback using PowerShell Copy-Item with Administrator elevation
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile -Command Copy-Item -Path ''%SRC%\\*'' -Destination ''%DEST%'' -Recurse -Force'"

:start_app
start "" "%TARGET_EXE%"
del "%~f0"
''';
        await scriptFile.writeAsString(scriptContent);
        await Process.start('cmd.exe', ['/c', scriptFile.path], mode: ProcessStartMode.detached);
        exit(0);
      } else {
        closeProgressDialog();
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Update downloaded to ${zipFile.path}. Please replace application files manually.')),
          );
        }
      }
    } catch (e) {
      closeProgressDialog();
      if (context.mounted) {
        _showErrorDialog(context, "Direct Update Failed", "Unable to download or apply update directly.\n\nError: $e");
      }
    } finally {
      if (shouldCloseClient) {
        client.close();
      }
    }
  }

  static void _showErrorDialog(BuildContext context, String title, String message) {
    showDialog(
      context: context,
      builder: (ctx) {
        final c = AppColors.of(ctx);
        return AlertDialog(
          backgroundColor: c.surface,
          title: Row(
            children: [
              const Icon(Icons.error_outline_rounded, color: Colors.orange),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: c.primaryText)),
              ),
            ],
          ),
          content: Text(message, style: TextStyle(fontSize: 13, color: c.primaryText)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text("OK", style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
  }
}
