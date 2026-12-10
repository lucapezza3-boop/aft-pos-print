import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class CloudSettings {
  bool enabled;
  String baseUrl;
  String venueId;
  String secretKey;
  bool isPrintBridge;

  CloudSettings({
    this.enabled = false,
    this.baseUrl = 'https://menudelgiorno.online/pos/api.php',
    this.venueId = 'ristorante1',
    this.secretKey = '1234',
    this.isPrintBridge = !kIsWeb,
  });

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'baseUrl': baseUrl,
        'venueId': venueId,
        'secretKey': secretKey,
        'isPrintBridge': isPrintBridge,
      };

  factory CloudSettings.fromJson(Map<String, dynamic> j) => CloudSettings(
        enabled: j['enabled'] ?? kIsWeb,
        baseUrl: j['baseUrl'] ?? 'https://menudelgiorno.online/pos/api.php',
        venueId: j['venueId'] ?? 'ristorante1',
        secretKey: j['secretKey'] ?? '1234',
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
      });
      final res = await http.get(uri).timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic> && decoded['ok'] == true) {
          return decoded;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<int?> saveState(Map<String, dynamic> state) async {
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
            }),
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic> && decoded['ok'] == true) {
          return (decoded['revision'] as num?)?.toInt();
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
      final decoded = jsonDecode(res.body);
      return decoded is Map<String, dynamic> && decoded['ok'] == true;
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
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic> && decoded['ok'] == true) {
          return (decoded['jobs'] as List? ?? [])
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
