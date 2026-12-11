import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class CloudSettings {
  bool enabled;
  String venueName;
  String baseUrl;
  String venueId;
  String secretKey;
  String androidApkUrl;
  bool isPrintBridge;

  CloudSettings({
    this.enabled = false,
    this.venueName = 'Ristorante',
    this.baseUrl = 'https://menudelgiorno.online/pos/api.php',
    this.venueId = 'ristorante1',
    this.secretKey = '1234',
    this.androidApkUrl = 'https://menudelgiorno.online/pos/aft-pos.apk',
    this.isPrintBridge = !kIsWeb,
  });

  static String slugifyVenue(String input) {
    final cleaned = input
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return cleaned.isEmpty ? 'ristorante1' : cleaned;
  }

  String get waiterWebQrUrl {
    var webBase = baseUrl.trim();
    if (webBase.endsWith('/api.php')) {
      webBase = webBase.substring(0, webBase.length - 8);
    }
    if (!webBase.endsWith('/')) {
      webBase = '$webBase/';
    }
    return Uri.parse(webBase).replace(queryParameters: {
      'venue': venueId.trim().isEmpty ? 'ristorante1' : venueId.trim(),
      'secret': secretKey.trim().isEmpty ? '1234' : secretKey.trim(),
    }).toString();
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'venueName': venueName,
        'baseUrl': baseUrl,
        'venueId': venueId,
        'secretKey': secretKey,
        'androidApkUrl': androidApkUrl,
        'isPrintBridge': isPrintBridge,
      };

  factory CloudSettings.fromJson(Map<String, dynamic> j) => CloudSettings(
        enabled: j['enabled'] ?? kIsWeb,
        venueName: j['venueName'] ?? 'Ristorante',
        baseUrl: j['baseUrl'] ?? 'https://menudelgiorno.online/pos/api.php',
        venueId: j['venueId'] ?? 'ristorante1',
        secretKey: j['secretKey'] ?? '1234',
        androidApkUrl: j['androidApkUrl'] ?? 'https://menudelgiorno.online/pos/aft-pos.apk',
        isPrintBridge: !kIsWeb && (j['isPrintBridge'] ?? false),
      );
}

class CloudSyncService {
  static const String _prefsKey = 'aft_cloud_settings_v1';
  static CloudSettings current = CloudSettings(enabled: kIsWeb);

  static Future<CloudSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw != null) {
      current = CloudSettings.fromJson(Map<String, dynamic>.from(jsonDecode(raw)));
    } else if (kIsWeb) {
      current = CloudSettings(enabled: true);
    }
    if (kIsWeb) {
      final qp = Uri.base.queryParameters;
      final qVenue = (qp['venue'] ?? '').trim();
      final qSecret = (qp['secret'] ?? '').trim();
      if (qVenue.isNotEmpty) {
        current.enabled = true;
        current.venueId = CloudSettings.slugifyVenue(qVenue);
        if (qSecret.isNotEmpty) {
          current.secretKey = qSecret;
        }
        await save(current);
      }
    }
    return current;
  }

  static Future<void> save(CloudSettings settings) async {
    current = settings;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(settings.toJson()));
  }

  static Future<Map<String, dynamic>?> getState() async {
    if (!current.enabled || current.baseUrl.trim().isEmpty) return null;
    try {
      final uri = Uri.parse(current.baseUrl.trim()).replace(queryParameters: {
        'action': 'get_state',
        'venue': current.venueId.trim(),
        'secret': current.secretKey.trim(),
        '_t': DateTime.now().millisecondsSinceEpoch.toString(),
      });
      final res = await http.get(
        uri,
        headers: const {
          'Cache-Control': 'no-cache, no-store, must-revalidate',
          'Pragma': 'no-cache',
        },
      ).timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        if (d is Map<String, dynamic> && d['ok'] == true) return d;
      }
    } catch (_) {}
    return null;
  }

  static Future<int?> saveState(
    Map<String, dynamic> state, {
    List<String> closedTableIds = const [],
    List<String> closedLunchIds = const [],
    List<String> closedTakeawayIds = const [],
    void Function(Map<String, dynamic> mergedState)? onMergedState,
  }) async {
    if (!current.enabled || current.baseUrl.trim().isEmpty) return null;
    try {
      final res = await http
          .post(
            Uri.parse(current.baseUrl.trim()),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'action': 'save_state',
              'venue': current.venueId.trim(),
              'secret': current.secretKey.trim(),
              'state': state,
              'closedTableIds': closedTableIds,
              'closedLunchIds': closedLunchIds,
              'closedTakeawayIds': closedTakeawayIds,
            }),
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        if (d is Map<String, dynamic> && d['ok'] == true) {
          if (onMergedState != null && d['state'] is Map) {
            onMergedState(Map<String, dynamic>.from(d['state']));
          }
          return (d['revision'] as num?)?.toInt();
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<bool> enqueuePrintJob(Map<String, dynamic> job) async {
    if (!current.enabled || current.baseUrl.trim().isEmpty) return false;
    final res = await http
        .post(
          Uri.parse(current.baseUrl.trim()),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'action': 'enqueue_print',
            'venue': current.venueId.trim(),
            'secret': current.secretKey.trim(),
            'job': job,
          }),
        )
        .timeout(const Duration(seconds: 8));
    if (res.statusCode == 200) {
      final d = jsonDecode(res.body);
      return d is Map<String, dynamic> && d['ok'] == true;
    }
    throw Exception('Server Cloud HTTP ${res.statusCode}');
  }

  static Future<List<Map<String, dynamic>>> pollPrintJobs() async {
    if (!current.enabled || !current.isPrintBridge || kIsWeb) return [];
    try {
      final uri = Uri.parse(current.baseUrl.trim()).replace(queryParameters: {
        'action': 'poll_prints',
        'venue': current.venueId.trim(),
        'secret': current.secretKey.trim(),
      });
      final res = await http.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        if (d is Map<String, dynamic> && d['ok'] == true) {
          return (d['jobs'] as List? ?? [])
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
    } catch (_) {}
    return [];
  }

  static Future<void> ackPrintJob(String jobId) async {
    try {
      await http
          .post(
            Uri.parse(current.baseUrl.trim()),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'action': 'ack_print',
              'venue': current.venueId.trim(),
              'secret': current.secretKey.trim(),
              'jobId': jobId,
            }),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }
}
