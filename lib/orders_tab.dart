import 'package:flutter/foundation.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'cloud_sync_service.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'escpos_service.dart';
import 'models.dart';
import 'pos_admin_screens.dart';
import 'pos_models.dart';

class OrdersTab extends StatefulWidget {
  final List<KitchenOrder> orders;
  final List<PrinterDevice> printers;
  final PrinterDevice Function(String role) getPrinterByRole;
  final Function(List<KitchenOrder>) onOrdersUpdated;
  final Function(String, {bool error}) onNotify;
  final PosConfig posConfig;
  final Function(PosConfig) onPosConfigChanged;
  final Future<bool> Function() onVerifyAdminPin;

  const OrdersTab({
    super.key,
    required this.orders,
    required this.printers,
    required this.getPrinterByRole,
    required this.onOrdersUpdated,
    required this.onNotify,
    required this.posConfig,
    required this.onPosConfigChanged,
    required this.onVerifyAdminPin,
  });

  @override
  State<OrdersTab> createState() => _OrdersTabState();
}

class _OrdersTabState extends State<OrdersTab> {
  static const String _quickBarId = '__quick_bar__';

  int _modeIndex = 0; // 0 = Ristorante, 1 = Menu Pranzo, 2 = Asporto
  bool _editLayoutMode = false;
  WaiterUser? _activeWaiter;
  Timer? _dayRolloverTimer;
  Timer? _cloudSyncTimer;
  Timer? _bridgePollTimer;
  int _lastCloudRevision = 0;
  final Set<String> _processedJobIds = {};

  // Stato Ristorante
  Map<String, OpenTableTab> _openTables = {};
  String _selectedTableId = _quickBarId;
  String? _lastRealTableId;
  String _selectedCategory = 'Tutti';
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();
  final _orderGeneralNoteCtrl = TextEditingController();
  final _quickStandaloneNoteCtrl = TextEditingController();
  String _quickNoteDept = 'cucina';

  // Stato Menù Pranzo (persistente per tavolo con riepilogo tavoli aperti)
  Map<String, OpenLunchTableTab> _openLunchTables = {};
  String? _lunchSelectedTableId;
  final _lunchGeneralNoteCtrl = TextEditingController();

  // Stato Asporto Persistente
  Map<String, TakeawayTab> _openTakeaways = {};
  String? _selectedTakeawayId;
  String _takeawayCategory = 'Tutti';
  final _newTaCustomerCtrl = TextEditingController();
  final _newTaTimeCtrl = TextEditingController();
  final _taGeneralNoteCtrl = TextEditingController();

  String get _effectiveLunchDay {
    if (widget.posConfig.autoLunchDay) {
      final todayIdx = (DateTime.now().weekday - 1).clamp(0, 6);
      return PosConfig.weekDays[todayIdx];
    }
    return widget.posConfig.manualLunchDay;
  }

  int _courseForCategory(String category) {
    if (category == 'Secondi' || category == 'Contorni' || category == 'Dolci') {
      return 2;
    }
    return 1;
  }

  @override
  void initState() {
    super.initState();
    _initDailyState();
    if (widget.posConfig.tables.isNotEmpty) {
      _selectedTableId = widget.posConfig.tables.first.id;
      _lastRealTableId = _selectedTableId;
      _lunchSelectedTableId = widget.posConfig.tables.first.id;
    }
    if (widget.posConfig.waiters.isNotEmpty) {
      _activeWaiter = widget.posConfig.waiters.first;
    }
    _dayRolloverTimer = Timer.periodic(const Duration(minutes: 1), (_) => _checkDailyReset());
    _initCloudAndBridge();
  }

  int _mobileSubTab = 0; // 0 = Menu, 1 = Conto, 2 = Conti Aperti
  bool _waiterUnlocked = false;
  bool _hasPulledCloudState = false;
  String? _lockSelectedWaiterId;
  final TextEditingController _lockWaiterPinCtrl = TextEditingController();

  Future<void> _initCloudAndBridge() async {
    await CloudSyncService.load();
    if (mounted) setState(() {});
    await _pullCloudState();
    if (CloudSyncService.current.enabled && CloudSyncService.current.isPrintBridge && _lastCloudRevision == 0) {
      _scheduleCloudPush();
    }
    _cloudSyncTimer = Timer.periodic(const Duration(seconds: 3), (_) => _pullCloudState());
    _bridgePollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _pollAndPrintCloudJobs());
  }

  bool _isPushingState = false;
  final Map<String, DateTime> _closedTableUntil = {};
  final Map<String, DateTime> _closedLunchUntil = {};
  final Map<String, DateTime> _closedTakeawayUntil = {};
  String _bridgeLastStatus = 'In attesa di controllo...';

  bool _pendingCloudPush = false;
  Timer? _pushDebounceTimer;

  bool _isClosedRecently(Map<String, DateTime> map, String id) {
    final exp = map[id];
    if (exp == null) return false;
    if (DateTime.now().isAfter(exp)) {
      map.remove(id);
      return false;
    }
    return true;
  }

  void _markClosed(Map<String, DateTime> map, String? id) {
    if (id == null || id.isEmpty) return;
    map[id] = DateTime.now().add(const Duration(seconds: 15));
  }

  void _scheduleCloudPush() {
    if (!CloudSyncService.current.enabled) return;
    _pushDebounceTimer?.cancel();
    _pushDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      _pushCloudState();
    });
  }

  Future<void> _pushCloudState() async {
    if (!CloudSyncService.current.enabled) return;
    if (_isPushingState) {
      _pendingCloudPush = true;
      return;
    }
    _isPushingState = true;
    try {
      // Prima scarica l'ultimo stato dal server per fondere i tavoli degli altri dispositivi
      final remote = await CloudSyncService.getState();
      final mergedTables = <String, OpenTableTab>{};
      final mergedLunch = <String, OpenLunchTableTab>{};
      final mergedTakeaways = <String, TakeawayTab>{};

      if (remote != null && remote['state'] is Map) {
        final st = Map<String, dynamic>.from(remote['state']);
        final rTables = _asMap(st['openTables']);
        rTables.forEach((k, v) {
          if (!_isClosedRecently(_closedTableUntil, k) && v is Map) {
            mergedTables[k] = OpenTableTab.fromJson(Map<String, dynamic>.from(v));
          }
        });
        final rLunch = _asMap(st['openLunchTables']);
        rLunch.forEach((k, v) {
          if (!_isClosedRecently(_closedLunchUntil, k) && v is Map) {
            mergedLunch[k] = OpenLunchTableTab.fromJson(Map<String, dynamic>.from(v));
          }
        });
        final rTake = _asMap(st['openTakeaways']);
        rTake.forEach((k, v) {
          if (!_isClosedRecently(_closedTakeawayUntil, k) && v is Map) {
            mergedTakeaways[k] = TakeawayTab.fromJson(Map<String, dynamic>.from(v));
          }
        });
      }

      // Sovrascrivi/aggiungi i tavoli locali aggiornati su questo dispositivo
      _openTables.forEach((k, v) {
        if (!_isClosedRecently(_closedTableUntil, k)) {
          mergedTables[k] = v;
        }
      });
      _openLunchTables.forEach((k, v) {
        if (!_isClosedRecently(_closedLunchUntil, k)) {
          mergedLunch[k] = v;
        }
      });
      _openTakeaways.forEach((k, v) {
        if (!_isClosedRecently(_closedTakeawayUntil, k)) {
          mergedTakeaways[k] = v;
        }
      });

      _openTables = mergedTables;
      _openLunchTables = mergedLunch;
      _openTakeaways = mergedTakeaways;

      final payload = {
        'posConfig': widget.posConfig.toJson(),
        'openTables': _openTables.map((k, v) => MapEntry(k, v.toJson())),
        'openLunchTables': _openLunchTables.map((k, v) => MapEntry(k, v.toJson())),
        'openTakeaways': _openTakeaways.map((k, v) => MapEntry(k, v.toJson())),
      };
      final rev = await CloudSyncService.saveState(payload);
      if (rev != null && rev > _lastCloudRevision) {
        _lastCloudRevision = rev;
      }
      if (mounted) setState(() {});
    } finally {
      _isPushingState = false;
      if (_pendingCloudPush) {
        _pendingCloudPush = false;
        Future.microtask(_pushCloudState);
      }
    }
  }

  Future<void> _pullCloudState() async {
    if (!CloudSyncService.current.enabled || _isPushingState || _pendingCloudPush) return;
    final wasFirstPull = !_hasPulledCloudState;
    final res = await CloudSyncService.getState();
    _hasPulledCloudState = true;
    if (res == null) {
      if (wasFirstPull && mounted) setState(() {});
      return;
    }
    final rev = (res['revision'] as num?)?.toInt() ?? 0;
    final st = res['state'];
    if (rev != _lastCloudRevision && st is Map) {
      _lastCloudRevision = rev;
      if (st['posConfig'] is Map && !CloudSyncService.current.isPrintBridge) {
        final remoteCfg = PosConfig.fromJson(Map<String, dynamic>.from(st['posConfig']));
        widget.onPosConfigChanged(remoteCfg);
      }
      final tMap = _asMap(st['openTables']);
      final lMap = _asMap(st['openLunchTables']);
      final taMap = _asMap(st['openTakeaways']);

      final nextTables = <String, OpenTableTab>{};
      tMap.forEach((k, v) {
        if (!_isClosedRecently(_closedTableUntil, k) && v is Map) {
          nextTables[k] = OpenTableTab.fromJson(Map<String, dynamic>.from(v));
        }
      });
      final nextLunch = <String, OpenLunchTableTab>{};
      lMap.forEach((k, v) {
        if (!_isClosedRecently(_closedLunchUntil, k) && v is Map) {
          nextLunch[k] = OpenLunchTableTab.fromJson(Map<String, dynamic>.from(v));
        }
      });
      final nextTakeaways = <String, TakeawayTab>{};
      taMap.forEach((k, v) {
        if (!_isClosedRecently(_closedTakeawayUntil, k) && v is Map) {
          nextTakeaways[k] = TakeawayTab.fromJson(Map<String, dynamic>.from(v));
        }
      });

      _openTables = nextTables;
      _openLunchTables = nextLunch;
      _openTakeaways = nextTakeaways;
      if (mounted) setState(() {});
    } else if (wasFirstPull && mounted) {
      setState(() {});
    }
  }

  Future<void> _pollAndPrintCloudJobs() async {
    if (!CloudSyncService.current.enabled || !CloudSyncService.current.isPrintBridge) return;
    final nowH = DateFormat('HH:mm:ss').format(DateTime.now());
    final jobs = await CloudSyncService.pollPrintJobs();
    _bridgeLastStatus = 'Attivo ($nowH) • Locale: ${CloudSyncService.current.venueId} • Coda: ${jobs.length}';
    for (final job in jobs) {
      final jobId = (job['id'] ?? '').toString();
      if (jobId.isEmpty || _processedJobIds.contains(jobId)) continue;
      _processedJobIds.add(jobId);

      try {
        final type = (job['type'] ?? '').toString();
        final role = (job['role'] ?? 'default').toString();
        final printer = widget.getPrinterByRole(role);

        if (type == 'kitchen') {
          final om = Map<String, dynamic>.from(job['order'] ?? {});
          final itemsRaw = (job['items'] as List? ?? []);
          final items = itemsRaw.map((e) {
            final m = Map<String, dynamic>.from(e);
            return OrderItem(
              id: (m['id'] ?? '').toString(),
              name: (m['name'] ?? '').toString(),
              qty: (m['qty'] as num?)?.toInt() ?? 1,
              department: (m['department'] ?? 'cucina').toString(),
              note: (m['note'] ?? '').toString(),
            );
          }).toList();

          final kOrder = KitchenOrder(
            id: (om['id'] ?? jobId).toString(),
            tableOrCustomer: (om['tableOrCustomer'] ?? 'Tavolo Cloud').toString(),
            pickupTime: (om['pickupTime'] ?? '').toString(),
            isPreorder: om['isPreorder'] == true,
            waiterName: (om['waiterName'] ?? '').toString(),
            generalNote: (om['generalNote'] ?? '').toString(),
            createdAt: DateTime.now(),
            items: items,
          );

          await EscPosService.printKitchenTicket(
            printer: printer,
            order: kOrder,
            deptItems: items,
            deptTitle: (job['deptTitle'] ?? role).toString(),
            isUpdate: job['isUpdate'] == true,
          );
          widget.onOrdersUpdated([kOrder, ...widget.orders]);
        } else if (type == 'note') {
          await EscPosService.printStandaloneNote(
            printer: printer,
            deptTitle: (job['deptTitle'] ?? role).toString(),
            tableOrCustomer: (job['tableOrCustomer'] ?? '').toString(),
            noteText: (job['noteText'] ?? '').toString(),
            waiterName: (job['waiterName'] ?? '').toString(),
          );
        } else if (type == 'preconto') {
          final lines = (job['lines'] as List? ?? [])
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          await EscPosService.printPreconto(
            printer: printer,
            restaurantName: (job['restaurantName'] ?? widget.posConfig.restaurantName).toString(),
            tableName: (job['tableName'] ?? '').toString(),
            roomName: (job['roomName'] ?? '').toString(),
            covers: (job['covers'] as num?)?.toInt() ?? 0,
            coverPrice: (job['coverPrice'] as num?)?.toDouble() ?? 0.0,
            lines: lines,
            waiterName: (job['waiterName'] ?? '').toString(),
            splitCount: (job['splitCount'] as num?)?.toInt() ?? 1,
          );
        }

        await CloudSyncService.ackPrintJob(jobId);
        widget.onNotify('Stampa remota da 5G/iPhone eseguita ($role)!');
      } catch (e) {
        _processedJobIds.remove(jobId);
        widget.onNotify('Errore ponte stampa Cloud: $e', error: true);
      }
    }
  }

  Future<void> _openCloudSettingsDialog() async {
    final authorized = await widget.onVerifyAdminPin();
    if (!authorized || !mounted) return;

    final cfg = CloudSyncService.current;
    bool enabled = cfg.enabled;
    bool isBridge = cfg.isPrintBridge;
    bool savedOnce = cfg.enabled && cfg.venueId.trim().isNotEmpty;
    String savedName = cfg.venueName.trim();
    String savedVenueId = cfg.venueId.trim();
    String savedSecret = cfg.secretKey.trim();

    final venueNameCtrl = TextEditingController(text: cfg.venueName);
    final venueIdCtrl = TextEditingController(text: cfg.venueId);
    final secretCtrl = TextEditingController(text: cfg.secretKey);
    final urlCtrl = TextEditingController(text: cfg.baseUrl);
    final apkCtrl = TextEditingController(text: cfg.androidApkUrl);

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final currentSlug = CloudSettings.slugifyVenue(venueIdCtrl.text);
          final currentName = venueNameCtrl.text.trim();
          final currentSecret = secretCtrl.text.trim();
          final isSameSavedClient = savedOnce &&
              enabled &&
              currentName == savedName &&
              currentSlug == savedVenueId &&
              currentSecret == savedSecret;

          final previewSettings = CloudSettings(
            enabled: enabled,
            venueName: currentName,
            baseUrl: urlCtrl.text.trim(),
            venueId: currentSlug,
            secretKey: currentSecret,
            androidApkUrl: apkCtrl.text.trim(),
            isPrintBridge: isBridge,
          );
          final webQrData = previewSettings.waiterWebQrUrl;
          final apkQrData = apkCtrl.text.trim();

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.qr_code_2, color: Color(0xFF0F62FE)),
                SizedBox(width: 8),
                Expanded(child: Text('Configurazione Cliente & QR Palmari')),
              ],
            ),
            content: SizedBox(
              width: 560,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Attiva Cloud Multi-Palmare', style: TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: const Text('Collega iPhone Web App e Android a questa cassa'),
                      value: enabled,
                      onChanged: (v) => setDlg(() => enabled = v),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: venueNameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nome Ristorante / Cliente (es. Pizzeria Da Mario)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (val) {
                        setDlg(() {
                          venueIdCtrl.text = CloudSettings.slugifyVenue(val);
                        });
                      },
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: venueIdCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Spazio Server (ID Univoco)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => setDlg(() {}),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: secretCtrl,
                            decoration: const InputDecoration(
                              labelText: 'PIN Locale',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => setDlg(() {}),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () async {
                        final cleanName = venueNameCtrl.text.trim().isEmpty ? 'Ristorante' : venueNameCtrl.text.trim();
                        final cleanVenueId = CloudSettings.slugifyVenue(venueIdCtrl.text);
                        final cleanSecret = secretCtrl.text.trim().isEmpty ? '1234' : secretCtrl.text.trim();
                        final sameVenueAsBefore = CloudSyncService.current.venueId == cleanVenueId;

                        final saved = CloudSettings(
                          enabled: enabled,
                          venueName: cleanName,
                          baseUrl: urlCtrl.text.trim(),
                          venueId: cleanVenueId,
                          secretKey: cleanSecret,
                          androidApkUrl: apkCtrl.text.trim(),
                          isPrintBridge: isBridge,
                        );
                        await CloudSyncService.save(saved);
                        widget.posConfig.restaurantName = cleanName;
                        widget.onPosConfigChanged(widget.posConfig);

                        if (enabled) {
                          if (sameVenueAsBefore) {
                            await _pullCloudState();
                          }
                          if (isBridge) {
                            await _pushCloudState();
                            await _pollAndPrintCloudJobs();
                          } else if (!sameVenueAsBefore) {
                            await _pullCloudState();
                          }
                        }

                        if (mounted) setState(() {});
                        setDlg(() {
                          savedOnce = enabled && cleanVenueId.isNotEmpty;
                          savedName = cleanName;
                          savedVenueId = cleanVenueId;
                          savedSecret = cleanSecret;
                        });
                        widget.onNotify('Cliente "${saved.venueName}" salvato (${saved.venueId})!');
                      },
                      icon: const Icon(Icons.qr_code),
                      label: const Text('Salva Cliente & Ottieni QR Code'),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Questa è la CASSA CENTRALE (Ponte Stampa)', style: TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: Text(
                        isBridge ? _bridgeLastStatus : 'Attiva SOLO sul PC/Mac/Tablet collegato alle stampanti',
                        style: TextStyle(fontSize: 12, color: isBridge ? Colors.green.shade800 : Colors.grey.shade700),
                      ),
                      value: isBridge,
                      onChanged: (v) => setDlg(() => isBridge = v),
                    ),
                    if (isBridge) ...[
                      const SizedBox(height: 4),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await CloudSyncService.save(previewSettings);
                          await _pollAndPrintCloudJobs();
                          setDlg(() {});
                          widget.onNotify('Controllo ponte eseguito: $_bridgeLastStatus');
                        },
                        icon: const Icon(Icons.print, size: 18),
                        label: const Text('Controlla & Stampa Coda Adesso'),
                      ),
                    ],
                    if (isSameSavedClient) ...[
                      const Divider(height: 24),
                      const Text(
                        'QR CODE PER I CAMERIERI (Inquadra con la fotocamera)',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.blue.shade200),
                              ),
                              child: Column(
                                children: [
                                  const Text(
                                    '1. iPhone / Web App',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                  ),
                                  const SizedBox(height: 6),
                                  Container(
                                    color: Colors.white,
                                    padding: const EdgeInsets.all(6),
                                    child: QrImageView(
                                      data: webQrData,
                                      version: QrVersions.auto,
                                      size: 145,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    webQrData,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 10, color: Colors.black87),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.green.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.green.shade200),
                              ),
                              child: Column(
                                children: [
                                  const Text(
                                    '2. Scarica App Android',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                  ),
                                  const SizedBox(height: 6),
                                  Container(
                                    color: Colors.white,
                                    padding: const EdgeInsets.all(6),
                                    child: QrImageView(
                                      data: apkQrData.isEmpty ? webQrData : apkQrData,
                                      version: QrVersions.auto,
                                      size: 145,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    apkQrData,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 10, color: Colors.black87),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Chiudi'),
              ),
              if (isSameSavedClient && !kIsWeb)
                OutlinedButton.icon(
                  onPressed: () async {
                    try {
                      final printer = widget.getPrinterByRole('default');
                      await EscPosService.printClientQrSheet(
                        printer: printer,
                        venueName: currentName.isEmpty ? 'Ristorante' : currentName,
                        venueId: currentSlug,
                        webQrUrl: webQrData,
                        androidApkUrl: apkQrData,
                      );
                      widget.onNotify('Foglio QR Code inviato alla stampante (${printer.name})!');
                    } catch (e) {
                      widget.onNotify('Errore stampa QR: $e', error: true);
                    }
                  },
                  icon: const Icon(Icons.print),
                  label: const Text('Stampa QR su Scontrino'),
                ),
            ],
          );
        },
      ),
    );
  }


  Future<void> _initDailyState() async {
    final prefs = await SharedPreferences.getInstance();
    final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final savedDay = prefs.getString('active_business_day') ?? todayKey;

    if (savedDay != todayKey) {
      await prefs.setString('active_business_day', todayKey);
      await prefs.remove('open_tables_map');
      await prefs.remove('open_lunch_tables_map');
      await prefs.remove('open_takeaways_map');
      _openTables = {};
      _openLunchTables = {};
      _openTakeaways = {};
      widget.onOrdersUpdated([]);
      setState(() {});
      return;
    }

    await prefs.setString('active_business_day', todayKey);

    final rawTables = prefs.getString('open_tables_map');
    if (rawTables != null) {
      final decoded = Map<String, dynamic>.from(jsonDecode(rawTables));
      _openTables = decoded.map(
        (k, v) => MapEntry(k, OpenTableTab.fromJson(Map<String, dynamic>.from(v))),
      );
    }

    final rawLunch = prefs.getString('open_lunch_tables_map');
    if (rawLunch != null) {
      final decoded = Map<String, dynamic>.from(jsonDecode(rawLunch));
      _openLunchTables = decoded.map(
        (k, v) => MapEntry(k, OpenLunchTableTab.fromJson(Map<String, dynamic>.from(v))),
      );
    }

    final rawTa = prefs.getString('open_takeaways_map');
    if (rawTa != null) {
      final decoded = Map<String, dynamic>.from(jsonDecode(rawTa));
      _openTakeaways = decoded.map(
        (k, v) => MapEntry(k, TakeawayTab.fromJson(Map<String, dynamic>.from(v))),
      );
      if (_openTakeaways.isNotEmpty) {
        _selectedTakeawayId = _openTakeaways.keys.first;
      }
    }
    setState(() {});
  }

  Future<void> _checkDailyReset() async {
    final prefs = await SharedPreferences.getInstance();
    final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final savedDay = prefs.getString('active_business_day') ?? todayKey;
    if (savedDay != todayKey) {
      await _initDailyState();
      widget.onNotify('Nuovo giorno rilevato: tavoli, asporto e comande del giorno precedente resettati.');
    }
  }

  Future<void> _saveOpenTables() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_business_day', DateFormat('yyyy-MM-dd').format(DateTime.now()));
    await prefs.setString(
      'open_tables_map',
      jsonEncode(_openTables.map((k, v) => MapEntry(k, v.toJson()))),
    );
    setState(() {});
    _pushCloudState();
  }

  Future<void> _saveOpenLunchTables() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_business_day', DateFormat('yyyy-MM-dd').format(DateTime.now()));
    await prefs.setString(
      'open_lunch_tables_map',
      jsonEncode(_openLunchTables.map((k, v) => MapEntry(k, v.toJson()))),
    );
    setState(() {});
    _pushCloudState();
  }

  Future<void> _saveOpenTakeaways() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_business_day', DateFormat('yyyy-MM-dd').format(DateTime.now()));
    await prefs.setString(
      'open_takeaways_map',
      jsonEncode(_openTakeaways.map((k, v) => MapEntry(k, v.toJson()))),
    );
    setState(() {});
    _pushCloudState();
  }

  Future<int?> _askPrecontoSplitDialog(int defaultCovers) async {
    int splitPeople = defaultCovers > 1 ? defaultCovers : 2;
    final ctrl = TextEditingController(text: '$splitPeople');

    return showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Modalità Stampa Preconto'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, 1),
                icon: const Icon(Icons.receipt_long),
                label: const Text('Stampa Conto Unico'),
              ),
              const SizedBox(height: 14),
              const Divider(),
              const SizedBox(height: 8),
              const Text(
                'Oppure dividi il conto alla romana:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () {
                      if (splitPeople > 2) {
                        setDlg(() {
                          splitPeople--;
                          ctrl.text = '$splitPeople';
                        });
                      }
                    },
                  ),
                  SizedBox(
                    width: 80,
                    child: TextField(
                      controller: ctrl,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Persone',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) {
                        final parsed = int.tryParse(v.trim());
                        if (parsed != null && parsed >= 2) {
                          splitPeople = parsed;
                        }
                      },
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: () {
                      setDlg(() {
                        splitPeople++;
                        ctrl.text = '$splitPeople';
                      });
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: () {
                  final n = int.tryParse(ctrl.text.trim()) ?? splitPeople;
                  Navigator.pop(ctx, n < 2 ? 2 : n);
                },
                icon: const Icon(Icons.group),
                label: Text('Stampa Conto Separato ($splitPeople pers.)'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Annulla')),
          ],
        ),
      ),
    );
  }

  void _toggleFavoriteProduct(PosProduct prod, [bool? forceValue]) {
    prod.isFavorite = forceValue ?? !prod.isFavorite;
    widget.onPosConfigChanged(widget.posConfig);
    setState(() {});
  }

  Future<void> _selectWaiterWithPassword() async {
    if (widget.posConfig.waiters.isEmpty) {
      widget.onNotify('Nessun cameriere configurato. Aggiungilo da Gestione.', error: true);
      return;
    }
    WaiterUser chosen = _activeWaiter ?? widget.posConfig.waiters.first;
    final passCtrl = TextEditingController();

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Cambio Cameriere'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                value: chosen.id,
                decoration: const InputDecoration(labelText: 'Seleziona Cameriere', border: OutlineInputBorder()),
                items: widget.posConfig.waiters
                    .map((w) => DropdownMenuItem(value: w.id, child: Text(w.name)))
                    .toList(),
                onChanged: (id) {
                  setDlg(() {
                    chosen = widget.posConfig.waiters.firstWhere((w) => w.id == id);
                  });
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Password / PIN Cameriere',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(
              onPressed: () {
                if (passCtrl.text.trim() == chosen.pin) {
                  setState(() => _activeWaiter = chosen);
                  Navigator.pop(ctx);
                  widget.onNotify('Cameriere attivo: ${chosen.name}');
                } else {
                  widget.onNotify('Password cameriere errata!', error: true);
                }
              },
              child: const Text('Accedi'),
            ),
          ],
        ),
      ),
    );
  }

  OpenTableTab _getOrCreateActiveTab() {
    if (_selectedTableId == _quickBarId) {
      _closedTableUntil.remove(_selectedTableId);
    return _openTables.putIfAbsent(
        _quickBarId,
        () => OpenTableTab(
          tableId: _quickBarId,
          tableName: 'Conto Veloce',
          roomName: 'Banco',
          covers: 0,
          waiterName: _activeWaiter?.name ?? '',
          openedAt: DateTime.now(),
          lines: [],
        ),
      );
    }

    final table = widget.posConfig.tables.firstWhere(
      (t) => t.id == _selectedTableId,
      orElse: () => RestaurantTable(id: 't_default', roomId: 'r1', name: 'Tavolo 1'),
    );
    final room = widget.posConfig.rooms.firstWhere(
      (r) => r.id == table.roomId,
      orElse: () => DiningRoom(id: 'r1', name: 'Sala'),
    );
    _closedTableUntil.remove(_selectedTableId);
    return _openTables.putIfAbsent(
      table.id,
      () => OpenTableTab(
        tableId: table.id,
        tableName: table.name,
        roomName: room.name,
        covers: 2,
        waiterName: _activeWaiter?.name ?? '',
        openedAt: DateTime.now(),
        lines: [],
      ),
    );
  }

  void _addProductToTable(PosProduct prod) {
    final tab = _getOrCreateActiveTab();
    tab.waiterName = _activeWaiter?.name ?? tab.waiterName;
    final idx = tab.lines.indexWhere((l) => l.productId == prod.id && l.note.isEmpty);
    if (idx >= 0) {
      tab.lines[idx].qty++;
    } else {
      tab.lines.add(TableOrderLine(
        id: 'line_${DateTime.now().microsecondsSinceEpoch}',
        productId: prod.id,
        name: prod.name,
        price: prod.price,
        vatRate: prod.vatRate,
        department: prod.department,
        course: _courseForCategory(prod.category),
        qty: 1,
      ));
    }
    _saveOpenTables();
  }

  Future<String?> _editNoteDialog(String title, String initialNote) async {
    final ctrl = TextEditingController(text: initialNote);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Nota: $title'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Es. Ben cotto, senza cipolla, poco ghiaccio...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Salva Nota')),
        ],
      ),
    );
  }

  Future<String?> _askSendModeDialog({
    required bool hasCourse1Unprinted,
    required bool hasCourse2Unprinted,
    required bool course1AlreadyPrinted,
    required bool course2AlreadyPrinted,
    required bool hasBrandNewItems,
    required bool hasOlderUnprintedItems,
  }) async {
    final hasBothCourses = hasCourse1Unprinted && hasCourse2Unprinted;
    final showAdditionsButton = hasBrandNewItems && hasOlderUnprintedItems;

    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Come vuoi inviare la comanda?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasBothCourses)
              const Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: Text(
                  'Sono presenti sia 1ª Portata (Primi / Pizze / Bibite) che 2ª Portata (Secondi / Contorni). Scegli cosa mandare ora:',
                  style: TextStyle(fontSize: 13),
                ),
              ),
            if (showAdditionsButton)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.teal.shade700),
                  onPressed: () => Navigator.pop(ctx, 'additions'),
                  icon: const Icon(Icons.person_add_alt_1),
                  label: const Text('Invia solo le aggiunte (nuovi piatti)'),
                ),
              ),
            if (hasCourse1Unprinted || course1AlreadyPrinted)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.icon(
                  onPressed: () async {
                    if (!hasCourse1Unprinted && course1AlreadyPrinted) {
                      final resend = await showDialog<bool>(
                        context: ctx,
                        builder: (c2) => AlertDialog(
                          title: const Text('1ª Portata già stampata'),
                          content: const Text('La 1ª Portata risulta già stampata nei reparti. Vuoi mandarla di nuovo?'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c2, false), child: const Text('No')),
                            FilledButton(onPressed: () => Navigator.pop(c2, true), child: const Text('Sì, Ristampa 1ª')),
                          ],
                        ),
                      );
                      if (resend != true) return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx, 'course1');
                  },
                  icon: const Icon(Icons.looks_one),
                  label: Text(hasCourse1Unprinted
                      ? 'Invia 1ª Portata (Primi / Pizze / Bar)'
                      : 'Ristampa 1ª Portata (già inviata)'),
                ),
              ),
            if (hasCourse2Unprinted || course2AlreadyPrinted)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.tonalIcon(
                  onPressed: () async {
                    if (!hasCourse2Unprinted && course2AlreadyPrinted) {
                      final resend = await showDialog<bool>(
                        context: ctx,
                        builder: (c2) => AlertDialog(
                          title: const Text('2ª Portata già stampata'),
                          content: const Text('La 2ª Portata risulta già stampata nei reparti. Vuoi mandarla di nuovo?'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c2, false), child: const Text('No')),
                            FilledButton(onPressed: () => Navigator.pop(c2, true), child: const Text('Sì, Ristampa 2ª')),
                          ],
                        ),
                      );
                      if (resend != true) return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx, 'course2');
                  },
                  icon: const Icon(Icons.looks_two),
                  label: Text(hasCourse2Unprinted
                      ? 'Invia 2ª Portata (Secondi / Contorni)'
                      : 'Ristampa 2ª Portata (già inviata)'),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ElevatedButton.icon(
                onPressed: () => Navigator.pop(ctx, 'all'),
                icon: const Icon(Icons.print),
                label: const Text('Stampa Tutto Insieme'),
              ),
            ),
            OutlinedButton.icon(
              onPressed: hasBrandNewItems ? () => Navigator.pop(ctx, 'silent') : null,
              icon: const Icon(Icons.print_disabled),
              label: Text(hasBrandNewItems
                  ? 'Invia senza stampare (solo su conto)'
                  : 'Invia senza stampare (già registrato)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Annulla')),
        ],
      ),
    );
  }

  Future<void> _sendUnsentTableItems() async {
    if (!_openTables.containsKey(_selectedTableId)) return;
    final tab = _openTables[_selectedTableId]!;
    final unprinted = tab.lines.where((l) => l.unprintedQty > 0).toList();
    final brandNew = tab.lines.where((l) => l.brandNewQty > 0).toList();
    final genNote = _orderGeneralNoteCtrl.text.trim();

    final hasCourse1Unprinted = unprinted.any((l) => l.course == 1);
    final hasCourse2Unprinted = unprinted.any((l) => l.course == 2);
    final course1AlreadyPrinted = tab.lines.any((l) => l.course == 1 && l.sentQty > 0);
    final course2AlreadyPrinted = tab.lines.any((l) => l.course == 2 && l.sentQty > 0);
    final hasOlderUnprintedItems = tab.lines.any((l) => l.silentQty > 0 && l.unprintedQty > 0);

    if (unprinted.isEmpty && genNote.isEmpty && !course1AlreadyPrinted && !course2AlreadyPrinted) {
      widget.onNotify('Nessuna portata o nota da inviare ai reparti.');
      return;
    }

    final choice = await _askSendModeDialog(
      hasCourse1Unprinted: hasCourse1Unprinted,
      hasCourse2Unprinted: hasCourse2Unprinted,
      course1AlreadyPrinted: course1AlreadyPrinted,
      course2AlreadyPrinted: course2AlreadyPrinted,
      hasBrandNewItems: brandNew.isNotEmpty,
      hasOlderUnprintedItems: hasOlderUnprintedItems,
    );
    if (choice == null) return;

    if (choice == 'silent') {
      for (final l in brandNew) {
        l.silentQty = (l.qty - l.sentQty).clamp(0, 999);
      }
      _orderGeneralNoteCtrl.clear();
      await _saveOpenTables();
      widget.onNotify('Registrato sul conto senza stampare (puoi comunque inviarlo in stampa più tardi).');
      return;
    }

    List<TableOrderLine> targetLines;
    String courseTag = '';
    bool isReprint = false;
    bool onlyAdditions = false;

    if (choice == 'additions') {
      targetLines = brandNew;
      courseTag = ' [AGGIUNTA]';
      onlyAdditions = true;
    } else if (choice == 'course1') {
      courseTag = ' [1ª PORTATA]';
      if (hasCourse1Unprinted) {
        targetLines = unprinted.where((l) => l.course == 1).toList();
      } else {
        targetLines = tab.lines.where((l) => l.course == 1 && l.sentQty > 0).toList();
        isReprint = true;
      }
    } else if (choice == 'course2') {
      courseTag = ' [2ª PORTATA]';
      if (hasCourse2Unprinted) {
        targetLines = unprinted.where((l) => l.course == 2).toList();
      } else {
        targetLines = tab.lines.where((l) => l.course == 2 && l.sentQty > 0).toList();
        isReprint = true;
      }
    } else {
      targetLines = unprinted.isNotEmpty ? unprinted : tab.lines.where((l) => l.sentQty > 0).toList();
      if (unprinted.isEmpty) isReprint = true;
    }

    final orderItems = targetLines
        .map((l) => OrderItem(
              id: l.id,
              name: l.name,
              qty: isReprint ? l.sentQty : (onlyAdditions ? l.brandNewQty : l.unprintedQty),
              department: l.department,
              note: l.note,
            ))
        .toList();

    if (orderItems.isEmpty && genNote.isEmpty) {
      widget.onNotify('Nessun articolo da stampare per la selezione scelta.');
      return;
    }

    final kOrder = KitchenOrder(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      tableOrCustomer: _selectedTableId == _quickBarId
          ? 'CONTO VELOCE$courseTag'
          : '${tab.tableName} (${tab.roomName}) - Coperti: ${tab.covers}$courseTag',
      waiterName: _activeWaiter?.name ?? '',
      generalNote: genNote,
      createdAt: DateTime.now(),
      items: orderItems,
    );

    try {
      for (final dept in ['bar', 'pizzeria', 'cucina']) {
        final dItems = orderItems.where((i) => i.department == dept).toList();
        if (dItems.isNotEmpty) {
          await EscPosService.printKitchenTicket(
            printer: widget.getPrinterByRole(dept),
            order: kOrder,
            deptItems: dItems,
            deptTitle: dept,
            isUpdate: isReprint || onlyAdditions,
          );
        }
      }
      if (!isReprint) {
        for (final l in targetLines) {
          l.sentQty = l.qty;
          l.silentQty = 0;
        }
      }
      _orderGeneralNoteCtrl.clear();
      await _saveOpenTables();
      widget.onOrdersUpdated([kOrder, ...widget.orders]);
      widget.onNotify(isReprint ? 'Portata ristampata ai reparti!' : 'Comanda inviata ai reparti!');
    } catch (e) {
      widget.onNotify('Errore stampa comanda: $e', error: true);
    }
  }

  Future<void> _printTablePreconto() async {
    if (!_openTables.containsKey(_selectedTableId)) {
      widget.onNotify('Nessun articolo presente nel conto attivo.', error: true);
      return;
    }
    final tab = _openTables[_selectedTableId]!;
    final isQuick = _selectedTableId == _quickBarId;
    final splitCount = await _askPrecontoSplitDialog(isQuick ? 2 : tab.covers);
    if (splitCount == null) return;

    try {
      await EscPosService.printPreconto(
        printer: widget.getPrinterByRole('default'),
        restaurantName: widget.posConfig.restaurantName,
        tableName: tab.tableName,
        roomName: tab.roomName,
        covers: isQuick ? 0 : tab.covers,
        coverPrice: isQuick ? 0.0 : widget.posConfig.coverChargePrice,
        lines: tab.lines
            .map((l) => {'qty': l.qty, 'name': l.name, 'total': l.total})
            .toList(),
        waiterName: _activeWaiter?.name ?? tab.waiterName,
        splitCount: splitCount,
      );
      widget.onNotify(splitCount > 1
          ? 'Preconto diviso per $splitCount persone stampato per ${tab.tableName}!'
          : 'Preconto stampato per ${tab.tableName}!');
    } catch (e) {
      widget.onNotify('Errore stampa preconto: $e', error: true);
    }
  }

  Future<void> _confirmAndCloseTable() async {
    if (!_openTables.containsKey(_selectedTableId)) return;
    final name = _openTables[_selectedTableId]!.tableName;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Conferma Chiusura Conto'),
        content: Text('Sei sicuro di voler chiudere "$name" e azzerare il conto?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sì, Chiudi'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final closedId = _selectedTableId;
      if (closedId != null) _markClosed(_closedTableUntil, closedId);
      _openTables.remove(_selectedTableId);
      await _saveOpenTables();
      widget.onNotify('Conto chiuso e "$name" liberato.');
    }
  }

  final GlobalKey<ScaffoldState> _mobileScaffoldKey = GlobalKey<ScaffoldState>();

  String _modeLabel() {
    switch (_modeIndex) {
      case 1:
        return 'Menù Pranzo';
      case 2:
        return 'Asporto';
      default:
        return 'Ristorante';
    }
  }

  Future<void> _openMobilePairVenueDialog() async {
    final linkCtrl = TextEditingController();
    final venueCtrl = TextEditingController(text: CloudSyncService.current.venueId);
    final secretCtrl = TextEditingController(text: CloudSyncService.current.secretKey);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Collega Palmare al Ristorante'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: linkCtrl,
              decoration: const InputDecoration(
                labelText: 'Incolla Link QR Cassa (opzionale)',
                hintText: 'https://menudelgiorno.online/pos/?venue=...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (val) {
                final uri = Uri.tryParse(val.trim());
                if (uri != null) {
                  final v = (uri.queryParameters['venue'] ?? '').trim();
                  final s = (uri.queryParameters['secret'] ?? '').trim();
                  if (v.isNotEmpty) venueCtrl.text = v;
                  if (s.isNotEmpty) secretCtrl.text = s;
                }
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: venueCtrl,
              decoration: const InputDecoration(
                labelText: 'ID Locale (es. pizzeria_da_mario)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: secretCtrl,
              decoration: const InputDecoration(
                labelText: 'PIN Locale',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
            onPressed: () async {
              final s = CloudSyncService.current;
              s.enabled = true;
              s.isPrintBridge = false;
              s.venueId = CloudSettings.slugifyVenue(venueCtrl.text);
              s.secretKey = secretCtrl.text.trim().isEmpty ? '1234' : secretCtrl.text.trim();
              await CloudSyncService.save(s);
              if (ctx.mounted) Navigator.pop(ctx);
              await _pullCloudState();
              if (mounted) setState(() {});
              widget.onNotify('Collegato al locale ${s.venueId}!');
            },
            child: const Text('Collega'),
          ),
        ],
      ),
    );
  }

  Widget _buildWaiterLockScreen() {
    final waiters = widget.posConfig.waiters;
    if (_lockSelectedWaiterId != null && !waiters.any((w) => w.id == _lockSelectedWaiterId)) {
      _lockSelectedWaiterId = null;
    }
    final isSyncingInitial = CloudSyncService.current.enabled && !_hasPulledCloudState;

    return Scaffold(
      backgroundColor: const Color(0xFFF3F6FB),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                elevation: 4,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.badge_outlined, size: 48, color: Color(0xFF0F62FE)),
                      const SizedBox(height: 10),
                      Text(
                        widget.posConfig.restaurantName.toUpperCase(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Spazio: ${CloudSyncService.current.venueId} • Accesso Riservato Staff',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                      const Divider(height: 28),
                      const Text(
                        'Scegli Cameriere per entrare',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 14),
                      if (isSyncingInitial) ...[
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 20),
                          child: Column(
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 12),
                              Text('Caricamento staff del ristorante...', style: TextStyle(color: Colors.black54)),
                            ],
                          ),
                        ),
                      ] else if (waiters.isEmpty) ...[
                        const Text(
                          'Nessun cameriere configurato su questo ristorante. Aggiungilo dalla Cassa Centrale in Gestione -> Camerieri.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.redAccent),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await _pullCloudState();
                          },
                          icon: const Icon(Icons.refresh),
                          label: const Text('Riprova Sincronizzazione'),
                        ),
                      ] else ...[
                        DropdownButtonFormField<String>(
                          value: _lockSelectedWaiterId,
                          hint: const Text('Seleziona il tuo nome...'),
                          decoration: const InputDecoration(
                            labelText: 'Cameriere',
                            prefixIcon: Icon(Icons.person),
                            border: OutlineInputBorder(),
                          ),
                          items: waiters
                              .map((w) => DropdownMenuItem(value: w.id, child: Text(w.name)))
                              .toList(),
                          onChanged: (id) => setState(() => _lockSelectedWaiterId = id),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _lockWaiterPinCtrl,
                          obscureText: true,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'PIN Cameriere (o PIN Admin)',
                            prefixIcon: Icon(Icons.lock),
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) {
                            if (_lockSelectedWaiterId == null) {
                              widget.onNotify('Seleziona prima il tuo nome!', error: true);
                              return;
                            }
                            final chosen = waiters.firstWhere((w) => w.id == _lockSelectedWaiterId);
                            final entered = _lockWaiterPinCtrl.text.trim();
                            if (entered.isNotEmpty && (entered == chosen.pin || entered == widget.posConfig.adminPin)) {
                              _lockWaiterPinCtrl.clear();
                              setState(() {
                                _activeWaiter = chosen;
                                _waiterUnlocked = true;
                              });
                              widget.onNotify('Benvenuto ${chosen.name}!');
                            } else {
                              widget.onNotify('PIN Cameriere non valido!', error: true);
                            }
                          },
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () {
                            if (_lockSelectedWaiterId == null) {
                              widget.onNotify('Seleziona prima il tuo nome!', error: true);
                              return;
                            }
                            final chosen = waiters.firstWhere((w) => w.id == _lockSelectedWaiterId);
                            final entered = _lockWaiterPinCtrl.text.trim();
                            if (entered.isNotEmpty && (entered == chosen.pin || entered == widget.posConfig.adminPin)) {
                              _lockWaiterPinCtrl.clear();
                              setState(() {
                                _activeWaiter = chosen;
                                _waiterUnlocked = true;
                              });
                              widget.onNotify('Benvenuto ${chosen.name}!');
                            } else {
                              widget.onNotify('PIN Cameriere non valido!', error: true);
                            }
                          },
                          icon: const Icon(Icons.login),
                          label: const Text('Entra nel Servizio'),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton.icon(
                            onPressed: () async {
                              await _pullCloudState();
                            },
                            icon: const Icon(Icons.sync, size: 16),
                            label: const Text('Aggiorna Staff', style: TextStyle(fontSize: 12)),
                          ),
                          if (!kIsWeb)
                            TextButton.icon(
                              onPressed: _openMobilePairVenueDialog,
                              icon: const Icon(Icons.qr_code_scanner, size: 16),
                              label: const Text('Cambia Locale', style: TextStyle(fontSize: 12)),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 750;
    final requiresWaiterLock = kIsWeb || !CloudSyncService.current.isPrintBridge;
    if (requiresWaiterLock && !_waiterUnlocked) {
      return _buildWaiterLockScreen();
    }

    if (isMobile) {
      return Scaffold(
        key: _mobileScaffoldKey,
        drawer: Drawer(
          child: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Text(
                  widget.posConfig.restaurantName.toUpperCase(),
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                ),
                const SizedBox(height: 4),
                Text(
                  'Cameriere: ${_activeWaiter?.name ?? "Non selezionato"}',
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
                ),
                const Divider(height: 20),
                const Text('MODALITÀ SERVIZIO', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey)),
                const SizedBox(height: 6),
                ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  selected: _modeIndex == 0,
                  selectedTileColor: const Color(0xFF0F62FE).withValues(alpha: 0.12),
                  leading: const Icon(Icons.table_restaurant),
                  title: const Text('Ristorante (Tavoli)', style: TextStyle(fontWeight: FontWeight.bold)),
                  onTap: () {
                    setState(() => _modeIndex = 0);
                    Navigator.pop(context);
                  },
                ),
                ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  selected: _modeIndex == 1,
                  selectedTileColor: const Color(0xFF0F62FE).withValues(alpha: 0.12),
                  leading: const Icon(Icons.lunch_dining),
                  title: const Text('Menù Pranzo', style: TextStyle(fontWeight: FontWeight.bold)),
                  onTap: () {
                    setState(() => _modeIndex = 1);
                    Navigator.pop(context);
                  },
                ),
                ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  selected: _modeIndex == 2,
                  selectedTileColor: const Color(0xFF0F62FE).withValues(alpha: 0.12),
                  leading: const Icon(Icons.takeout_dining),
                  title: const Text('Asporto', style: TextStyle(fontWeight: FontWeight.bold)),
                  onTap: () {
                    setState(() => _modeIndex = 2);
                    Navigator.pop(context);
                  },
                ),
                const Divider(height: 20),
                const Text('IMPOSTAZIONI & SYNC', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey)),
                ListTile(
                  dense: true,
                  leading: Icon(
                    CloudSyncService.current.enabled ? Icons.cloud_done : Icons.cloud_off,
                    color: CloudSyncService.current.enabled ? Colors.green : Colors.grey,
                  ),
                  title: Text(CloudSyncService.current.isPrintBridge ? 'Cloud + Ponte Stampa' : 'Cloud & Sync 5G'),
                  subtitle: Text(CloudSyncService.current.venueId),
                  onTap: () {
                    Navigator.pop(context);
                    _openCloudSettingsDialog();
                  },
                ),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.badge),
                  title: Text('Cameriere: ${_activeWaiter?.name ?? "Seleziona"}'),
                  onTap: () {
                    Navigator.pop(context);
                    _selectWaiterWithPassword();
                  },
                ),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.refresh),
                  title: const Text('Aggiorna dati dal Cloud ora'),
                  onTap: () {
                    Navigator.pop(context);
                    _pullCloudState();
                    widget.onNotify('Sincronizzazione Cloud aggiornata');
                  },
                ),
              ],
            ),
          ),
        ),
        body: Column(
          children: [
            Container(
              color: const Color(0xFFF3F6FA),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Menu laterale',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    icon: const Icon(Icons.menu, size: 22),
                    onPressed: () => _mobileScaffoldKey.currentState?.openDrawer(),
                  ),
                  Text(
                    _modeLabel(),
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                  const Spacer(),
                  InkWell(
                    onTap: _openCloudSettingsDialog,
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: CloudSyncService.current.enabled ? Colors.green.shade50 : Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: CloudSyncService.current.enabled ? Colors.green.shade400 : Colors.grey.shade400,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CloudSyncService.current.enabled ? Icons.cloud_done : Icons.cloud_off,
                            size: 13,
                            color: CloudSyncService.current.enabled ? Colors.green.shade700 : Colors.grey,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _activeWaiter?.name ?? 'Cloud',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: IndexedStack(
                index: _modeIndex,
                children: [
                  _buildRestaurantWorkspace(),
                  _buildLunchMenuWorkspace(),
                  _buildTakeawayWorkspace(),
                ],
              ),
            ),
          ],
        ),
      );
    }


    return Column(
      children: [
        Container(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.restaurant, color: Color(0xFF0F62FE)),
                  const SizedBox(width: 8),
                  Text(
                    widget.posConfig.restaurantName,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, icon: Icon(Icons.table_restaurant), label: Text('Ristorante')),
                  ButtonSegment(value: 1, icon: Icon(Icons.lunch_dining), label: Text('Menù Pranzo')),
                  ButtonSegment(value: 2, icon: Icon(Icons.takeout_dining), label: Text('Asporto')),
                ],
                selected: {_modeIndex},
                onSelectionChanged: (s) => setState(() => _modeIndex = s.first),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ActionChip(
                    avatar: Icon(
                      CloudSyncService.current.enabled ? Icons.cloud_done : Icons.cloud_off,
                      size: 18,
                      color: CloudSyncService.current.enabled ? Colors.green : Colors.grey,
                    ),
                    label: Text(CloudSyncService.current.isPrintBridge ? 'Cloud + Ponte' : 'Cloud 5G'),
                    onPressed: _openCloudSettingsDialog,
                  ),
                  const SizedBox(width: 6),
                  ActionChip(
                    avatar: const Icon(Icons.badge, size: 18),
                    label: Text('Cameriere: ${_activeWaiter?.name ?? "Seleziona"}'),
                    onPressed: _selectWaiterWithPassword,
                  ),
                  const SizedBox(width: 6),
                  FilterChip(
                    avatar: Icon(_editLayoutMode ? Icons.check : Icons.dashboard_customize, size: 17),
                    label: Text(_editLayoutMode ? 'Fine Modifica' : 'Modifica Schermata'),
                    selected: _editLayoutMode,
                    onSelected: (v) async {
                      if (v) {
                        final ok = await widget.onVerifyAdminPin();
                        if (!ok) return;
                      }
                      setState(() => _editLayoutMode = v);
                    },
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final ok = await widget.onVerifyAdminPin();
                      if (!ok || !mounted) return;
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PosAdminScreen(
                            config: widget.posConfig,
                            onSave: (cfg) {
                              widget.onPosConfigChanged(cfg);
                              _pushCloudState();
                            },
                          ),
                        ),
                      );
                      setState(() {});
                    },
                    icon: const Icon(Icons.lock_outline, size: 18),
                    label: const Text('Gestione Sala/Menu'),
                  ),
                ],
              ),
            ],
          ),
        ),

        if (_editLayoutMode)
          Container(
            width: double.infinity,
            color: Colors.amber.withValues(alpha: 0.2),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Personalizza Schermata:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                FilterChip(
                  label: const Text('Colonna Preferiti'),
                  selected: widget.posConfig.showFavoritesPanel,
                  onSelected: (v) {
                    widget.posConfig.showFavoritesPanel = v;
                    widget.onPosConfigChanged(widget.posConfig);
                    setState(() {});
                  },
                ),
                FilterChip(
                  label: const Text('Colonna Conti Aperti'),
                  selected: widget.posConfig.showOpenTablesPanel,
                  onSelected: (v) {
                    widget.posConfig.showOpenTablesPanel = v;
                    widget.onPosConfigChanged(widget.posConfig);
                    setState(() {});
                  },
                ),
                FilterChip(
                  label: const Text('Barra Nota Rapida'),
                  selected: widget.posConfig.showQuickNoteBar,
                  onSelected: (v) {
                    widget.posConfig.showQuickNoteBar = v;
                    widget.onPosConfigChanged(widget.posConfig);
                    setState(() {});
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.swap_horiz, size: 16),
                  label: const Text('Inverti Sinistra/Destra'),
                  onPressed: () {
                    widget.posConfig.swapSidePanels = !widget.posConfig.swapSidePanels;
                    widget.onPosConfigChanged(widget.posConfig);
                    setState(() {});
                  },
                ),
              ],
            ),
          ),

        Expanded(
          child: IndexedStack(
            index: _modeIndex,
            children: [
              _buildRestaurantWorkspace(),
              _buildLunchMenuWorkspace(),
              _buildTakeawayWorkspace(),
            ],
          ),
        ),
      ],
    );
  }

  // ==========================================================================
  // MODALITÀ 1: RISTORANTE + CONTO VELOCE SEPARATO A SINISTRA DEI TAVOLI
  // ==========================================================================
  List<PosProduct> _searchProducts() {
    final q = _normSearch(_searchQuery.trim());
    return widget.posConfig.products.where((p) => _normSearch(p.name).contains(q)).toList();
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      child: TextField(
        controller: _searchCtrl,
        onChanged: (v) => setState(() => _searchQuery = v),
        decoration: InputDecoration(
          hintText: 'Cerca prodotto...',
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: _searchQuery.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _searchQuery = '');
                  },
                ),
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    );
  }

  Widget _buildRestaurantWorkspace() {
    final isMobile = MediaQuery.of(context).size.width < 750;
    final favorites = widget.posConfig.products.where((p) => p.isFavorite).toList();
    final categories = ['Tutti', 'Preferiti', 'Antipasti', 'Primi', 'Secondi', 'Contorni', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'];
    final filteredProducts = _searchQuery.trim().isNotEmpty
        ? _searchProducts()
        : _selectedCategory == 'Tutti'
        ? widget.posConfig.products
        : (_selectedCategory == 'Preferiti'
            ? favorites
            : widget.posConfig.products.where((p) => p.category == _selectedCategory).toList());

    final activeTab = _openTables[_selectedTableId];
    final isQuickBar = _selectedTableId == _quickBarId;
    final currentCovers = isQuickBar ? 0 : (_openTables[_selectedTableId]?.covers ?? 2);
    final coverCost = isQuickBar ? 0.0 : (currentCovers * widget.posConfig.coverChargePrice);
    final tableGrandTotal = (activeTab?.itemsTotal ?? 0.0) + (activeTab != null ? coverCost : 0.0);

    if (isMobile) {
      return _buildMobileRestaurantWorkspace(categories, filteredProducts, activeTab, currentCovers, tableGrandTotal, isQuickBar);
    }

    final desktopCats = ['Tutti', 'Antipasti', 'Primi', 'Secondi', 'Contorni', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'];
    final desktopProds = _searchQuery.trim().isNotEmpty
        ? _searchProducts()
        : _selectedCategory == 'Tutti' || _selectedCategory == 'Preferiti'
        ? widget.posConfig.products
        : widget.posConfig.products.where((p) => p.category == _selectedCategory).toList();

    final favPanel = SizedBox(width: 215, child: _buildFavoritesSidebar(favorites));
    final openPanel = SizedBox(width: 245, child: _buildOpenTablesSidebar());
    final centerPanel = Expanded(
      flex: 3,
      child: _buildCenterMenuAndOrder(desktopCats, desktopProds, activeTab, currentCovers, tableGrandTotal, isQuickBar),
    );

    final leftWidget = widget.posConfig.swapSidePanels
        ? (widget.posConfig.showOpenTablesPanel ? openPanel : null)
        : (widget.posConfig.showFavoritesPanel ? favPanel : null);
    final rightWidget = widget.posConfig.swapSidePanels
        ? (widget.posConfig.showFavoritesPanel ? favPanel : null)
        : (widget.posConfig.showOpenTablesPanel ? openPanel : null);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (leftWidget != null) ...[
          leftWidget,
          const VerticalDivider(width: 1),
        ],
        centerPanel,
        if (rightWidget != null) ...[
          const VerticalDivider(width: 1),
          rightWidget,
        ],
      ],
    );
  }

  Widget _buildMobileRestaurantWorkspace(
    List<String> categories,
    List<PosProduct> products,
    OpenTableTab? activeTab,
    int currentCovers,
    double tableGrandTotal,
    bool isQuickBar,
  ) {
    final totalItemsCount = activeTab?.lines.fold<int>(0, (sum, l) => sum + l.qty) ?? 0;
    final tableItems = widget.posConfig.tables.map((t) {
      final r = widget.posConfig.rooms.firstWhere(
        (rm) => rm.id == t.roomId,
        orElse: () => DiningRoom(id: '', name: ''),
      );
      return DropdownMenuItem(value: t.id, child: Text('${t.name} (${r.name})'));
    }).toList();

    final dropdownTableId = (!isQuickBar && widget.posConfig.tables.any((t) => t.id == _selectedTableId))
        ? _selectedTableId
        : (widget.posConfig.tables.any((t) => t.id == _lastRealTableId)
            ? _lastRealTableId
            : (widget.posConfig.tables.isNotEmpty ? widget.posConfig.tables.first.id : null));

    return Column(
      children: [
        // Barra superiore compatta: Tavolo + Coperti + Aperti (N) + Conto Veloce
        Container(
          color: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  value: dropdownTableId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: isQuickBar ? 'Conto Veloce attivo' : 'Tavolo',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    border: const OutlineInputBorder(),
                  ),
                  items: tableItems,
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _lastRealTableId = v;
                        _selectedTableId = v;
                        _mobileSubTab = 0;
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 5),
              if (!isQuickBar)
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade400),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        padding: const EdgeInsets.all(3),
                        constraints: const BoxConstraints(),
                        icon: const Icon(Icons.remove, size: 16),
                        onPressed: () {
                          final tab = _getOrCreateActiveTab();
                          if (tab.covers > 0) tab.covers--;
                          _saveOpenTables();
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Text('$currentCovers', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      ),
                      IconButton(
                        padding: const EdgeInsets.all(3),
                        constraints: const BoxConstraints(),
                        icon: const Icon(Icons.add, size: 16),
                        onPressed: () {
                          final tab = _getOrCreateActiveTab();
                          tab.covers++;
                          _saveOpenTables();
                        },
                      ),
                    ],
                  ),
                ),
              const SizedBox(width: 5),
              // Pulsante Conti Aperti con contatore
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  backgroundColor: _mobileSubTab == 2 ? Colors.deepOrange : Colors.orange.shade50,
                  foregroundColor: _mobileSubTab == 2 ? Colors.white : Colors.deepOrange.shade800,
                ),
                onPressed: () => setState(() => _mobileSubTab = _mobileSubTab == 2 ? 0 : 2),
                icon: const Icon(Icons.table_bar, size: 16),
                label: Text('Aperti (${_openTables.length})', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                tooltip: 'Conto Veloce',
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                style: IconButton.styleFrom(
                  backgroundColor: isQuickBar ? Colors.orange.shade700 : null,
                  foregroundColor: isQuickBar ? Colors.white : Colors.orange.shade800,
                ),
                onPressed: () => setState(() {
                  _selectedTableId = _quickBarId;
                  _mobileSubTab = 0;
                }),
                icon: const Icon(Icons.flash_on, size: 18),
              ),
            ],
          ),
        ),

        // Contenuto centrale:
        // 0 = Menu (con pillola Conto in alto se ci sono articoli)
        // 1 = Dettaglio Conto del tavolo selezionato (con tasto Indietro ai Tavoli Aperti)
        // 2 = Lista Tavoli Aperti (toccando un tavolo apre la vista 1)
        Expanded(
          child: _mobileSubTab == 0
              ? Column(
                  children: [
                    if (totalItemsCount > 0)
                      Container(
                        width: double.infinity,
                        color: Colors.green.shade50,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        child: Row(
                          children: [
                            Icon(Icons.shopping_cart_checkout, size: 16, color: Colors.green.shade800),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${activeTab?.tableName ?? "Tavolo"}: $totalItemsCount art. • EUR ${tableGrandTotal.toStringAsFixed(2)}',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.green.shade900),
                              ),
                            ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.green.shade700,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () => setState(() => _mobileSubTab = 1),
                              child: const Text('Apri Conto →', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                      ),
                    _buildSearchBar(),
                    SizedBox(
                      height: 38,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        scrollDirection: Axis.horizontal,
                        itemCount: categories.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) {
                          final c = categories[i];
                          return ChoiceChip(
                            label: Text(c, style: const TextStyle(fontSize: 12)),
                            selected: _selectedCategory == c,
                            onSelected: (_) => setState(() => _selectedCategory = c),
                          );
                        },
                      ),
                    ),
                    Expanded(
                      child: GridView.builder(
                        padding: const EdgeInsets.all(8),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          childAspectRatio: 1.18,
                          crossAxisSpacing: 6,
                          mainAxisSpacing: 6,
                        ),
                        itemCount: products.length,
                        itemBuilder: (_, i) {
                          final prod = products[i];
                          final isBar = prod.department == 'bar';
                          return Material(
                            color: isBar ? const Color(0xFFE0F2FE) : Colors.white,
                            borderRadius: BorderRadius.circular(10),
                            elevation: 1,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () {
                                _addProductToTable(prod);
                                widget.onNotify('+ ${prod.name}');
                              },
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isBar ? Colors.lightBlue.shade400 : Colors.grey.shade300,
                                  ),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      prod.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'EUR ${prod.price.toStringAsFixed(2)}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: isBar ? Colors.blue.shade800 : const Color(0xFF0F62FE),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                )
              : (_mobileSubTab == 1
                  ? Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        children: [
                          // Barra di navigazione del Conto: torna ai Tavoli Aperti oppure aggiungi piatti
                          Row(
                            children: [
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                ),
                                onPressed: () => setState(() => _mobileSubTab = 2),
                                icon: const Icon(Icons.arrow_back, size: 16),
                                label: const Text('Tavoli Aperti', style: TextStyle(fontSize: 12)),
                              ),
                              const SizedBox(width: 6),
                              FilledButton.tonalIcon(
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                ),
                                onPressed: () => setState(() => _mobileSubTab = 0),
                                icon: const Icon(Icons.add_shopping_cart, size: 16),
                                label: const Text('+ Piatti', style: TextStyle(fontSize: 12)),
                              ),
                              const Spacer(),
                              FilledButton.tonalIcon(
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                ),
                                onPressed: _printTablePreconto,
                                icon: const Icon(Icons.receipt, size: 16),
                                label: const Text('Preconto', style: TextStyle(fontSize: 12)),
                              ),
                              if (activeTab != null) ...[
                                const SizedBox(width: 4),
                                IconButton(
                                  tooltip: 'Chiudi Tavolo',
                                  onPressed: () async {
                                    await _confirmAndCloseTable();
                                    if (mounted) setState(() => _mobileSubTab = 2);
                                  },
                                  icon: const Icon(Icons.delete_forever, color: Colors.red),
                                ),
                              ],
                            ],
                          ),
                          const Divider(height: 10),
                          Expanded(
                            child: activeTab == null || activeTab.lines.isEmpty
                                ? const Center(child: Text('Nessun articolo nel conto. Tocca "+ Piatti" per aggiungere.'))
                                : ListView.separated(
                                    itemCount: activeTab.lines.length,
                                    separatorBuilder: (_, __) => const Divider(height: 1),
                                    itemBuilder: (_, idx) {
                                      final line = activeTab.lines[idx];
                                      return Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 6),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: InkWell(
                                                onTap: () async {
                                                  final res = await _editNoteDialog(line.name, line.note);
                                                  if (res != null) {
                                                    line.note = res;
                                                    _saveOpenTables();
                                                  }
                                                },
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      '${line.name} [${line.course == 2 ? "2ª" : "1ª"}]',
                                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                                    ),
                                                    Text(
                                                      line.note.isNotEmpty ? '✎ ${line.note}' : '+ aggiungi nota',
                                                      style: const TextStyle(
                                                        color: Colors.red,
                                                        fontWeight: FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(),
                                              icon: Icon(
                                                line.course == 2 ? Icons.looks_two : Icons.looks_one,
                                                color: line.course == 2 ? Colors.deepPurple : Colors.teal,
                                              ),
                                              onPressed: () {
                                                line.course = line.course == 1 ? 2 : 1;
                                                _saveOpenTables();
                                              },
                                            ),
                                            const SizedBox(width: 6),
                                            IconButton(
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(),
                                              icon: const Icon(Icons.remove_circle_outline),
                                              onPressed: () {
                                                if (line.qty > 1) {
                                                  line.qty--;
                                                  if (line.sentQty > line.qty) line.sentQty = line.qty;
                                                } else {
                                                  activeTab.lines.removeAt(idx);
                                                }
                                                _saveOpenTables();
                                              },
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 6),
                                              child: Text('${line.qty}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                                            ),
                                            IconButton(
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(),
                                              icon: const Icon(Icons.add_circle_outline),
                                              onPressed: () {
                                                line.qty++;
                                                _saveOpenTables();
                                              },
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          const SizedBox(height: 6),
                          TextField(
                            controller: _orderGeneralNoteCtrl,
                            decoration: const InputDecoration(
                              hintText: 'Note generali comanda...',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.green.shade600,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                              ),
                              onPressed: _sendUnsentTableItems,
                              icon: const Icon(Icons.print),
                              label: Text(
                                'STAMPA COMANDA • EUR ${tableGrandTotal.toStringAsFixed(2)}',
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Column(
                      children: [
                        Container(
                          width: double.infinity,
                          color: Colors.orange.shade50,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: Row(
                            children: [
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                ),
                                onPressed: () => setState(() => _mobileSubTab = 0),
                                icon: const Icon(Icons.arrow_back, size: 16),
                                label: const Text('Torna al Menu', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              ),
                              const Spacer(),
                              IconButton(
                                tooltip: 'Aggiorna conti dal Cloud',
                                icon: const Icon(Icons.refresh, size: 20),
                                onPressed: () async {
                                  await _pullCloudState();
                                  widget.onNotify('Conti aperti aggiornati');
                                },
                              ),
                            ],
                          ),
                        ),
                        Expanded(child: _buildOpenTablesSidebar()),
                      ],
                    )),
        ),
      ],
    );
  }

  Widget _buildFavoritesSidebar(List<PosProduct> favorites) {
    return DragTarget<PosProduct>(
      onAcceptWithDetails: (details) {
        _toggleFavoriteProduct(details.data, true);
        widget.onNotify('${details.data.name} aggiunto ai Preferiti!');
      },
      builder: (context, candidateData, rejectedData) {
        final isHovering = candidateData.isNotEmpty;
        return Container(
          decoration: BoxDecoration(
            color: isHovering ? Colors.amber.withValues(alpha: 0.18) : Colors.blueGrey.withValues(alpha: 0.04),
            border: isHovering ? Border.all(color: Colors.amber, width: 2) : null,
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.star, color: Colors.amber, size: 18),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text('PREFERITI (Trascina qui)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: favorites.isEmpty
                    ? const Center(
                        child: Text(
                          'Trascina qui un piatto o una bibita dal menu oppure premi la stellina',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      )
                    : ListView.builder(
                        itemCount: favorites.length,
                        itemBuilder: (_, i) {
                          final f = favorites[i];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: ElevatedButton(
                                    style: ElevatedButton.styleFrom(
                                      alignment: Alignment.centerLeft,
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                                    ),
                                    onPressed: () => _addProductToTable(f),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                        Text('EUR ${f.price.toStringAsFixed(2)}', style: const TextStyle(fontSize: 11)),
                                      ],
                                    ),
                                  ),
                                ),
                                IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                  tooltip: 'Rimuovi dai preferiti',
                                  icon: const Icon(Icons.close, size: 16, color: Colors.grey),
                                  onPressed: () => _toggleFavoriteProduct(f, false),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCenterMenuAndOrder(
    List<String> categories,
    List<PosProduct> products,
    OpenTableTab? activeTab,
    int currentCovers,
    double tableGrandTotal,
    bool isQuickBar,
  ) {
    final tableItems = widget.posConfig.tables.map((t) {
      final r = widget.posConfig.rooms.firstWhere(
        (rm) => rm.id == t.roomId,
        orElse: () => DiningRoom(id: '', name: ''),
      );
      return DropdownMenuItem(value: t.id, child: Text('${t.name} (${r.name})'));
    }).toList();

    final dropdownTableId = (!isQuickBar && widget.posConfig.tables.any((t) => t.id == _selectedTableId))
        ? _selectedTableId
        : (widget.posConfig.tables.any((t) => t.id == _lastRealTableId)
            ? _lastRealTableId
            : (widget.posConfig.tables.isNotEmpty ? widget.posConfig.tables.first.id : null));

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          color: Colors.white,
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              isQuickBar
                  ? FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.orange.shade700,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      ),
                      onPressed: () {},
                      icon: const Icon(Icons.flash_on, size: 18),
                      label: const Text('Conto Veloce', style: TextStyle(fontWeight: FontWeight.bold)),
                    )
                  : OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      ),
                      onPressed: () => setState(() => _selectedTableId = _quickBarId),
                      icon: const Icon(Icons.flash_on, size: 18, color: Colors.orange),
                      label: const Text('Conto Veloce', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
              SizedBox(
                width: 225,
                child: DropdownButtonFormField<String>(
                  value: dropdownTableId,
                  decoration: InputDecoration(
                    labelText: isQuickBar ? 'Seleziona Tavolo (ora su Conto Veloce)' : 'Tavolo Attivo',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  items: tableItems,
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _lastRealTableId = v;
                        _selectedTableId = v;
                      });
                    }
                  },
                ),
              ),
              if (!isQuickBar)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade400),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.people, size: 18),
                      const SizedBox(width: 4),
                      const Text('Coperti:', style: TextStyle(fontWeight: FontWeight.bold)),
                      IconButton(
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: () {
                          setState(() {
                            final tab = _getOrCreateActiveTab();
                            if (tab.covers > 0) tab.covers--;
                          });
                          _saveOpenTables();
                        },
                      ),
                      Text('$currentCovers', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: () {
                          setState(() {
                            final tab = _getOrCreateActiveTab();
                            tab.covers++;
                          });
                          _saveOpenTables();
                        },
                      ),
                    ],
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _printTablePreconto,
                icon: const Icon(Icons.receipt),
                label: const Text('Stampa Preconto'),
              ),
              if (activeTab != null)
                OutlinedButton.icon(
                  onPressed: _confirmAndCloseTable,
                  icon: const Icon(Icons.check_circle_outline, color: Colors.red),
                  label: Text(isQuickBar ? 'Azzera Conto Veloce' : 'Chiudi Tavolo'),
                ),
            ],
          ),
        ),

        _buildSearchBar(),
        SizedBox(
          height: 42,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            scrollDirection: Axis.horizontal,
            itemCount: categories.length,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final c = categories[i];
              return ChoiceChip(
                label: Text(c),
                selected: _selectedCategory == c,
                onSelected: (_) => setState(() => _selectedCategory = c),
              );
            },
          ),
        ),

        Expanded(
          flex: 3,
          child: GridView.builder(
            padding: const EdgeInsets.all(10),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 170,
              childAspectRatio: 0.90,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: products.length,
            itemBuilder: (_, i) {
              final prod = products[i];
              final cardContent = Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _addProductToTable(prod),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            prod.imageBase64.isNotEmpty
                                ? Image.memory(base64Decode(prod.imageBase64), fit: BoxFit.cover)
                                : Container(
                                    color: Colors.blueGrey.shade50,
                                    child: Icon(
                                      prod.department == 'bar' ? Icons.local_bar : Icons.restaurant,
                                      size: 32,
                                      color: Colors.blueGrey,
                                    ),
                                  ),
                            Positioned(
                              top: 2,
                              right: 2,
                              child: IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                tooltip: prod.isFavorite ? 'Togli dai Preferiti' : 'Aggiungi ai Preferiti',
                                icon: Icon(
                                  prod.isFavorite ? Icons.star : Icons.star_border,
                                  color: prod.isFavorite ? Colors.amber : Colors.blueGrey,
                                  size: 22,
                                ),
                                onPressed: () => _toggleFavoriteProduct(prod),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(prod.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                            Text('EUR ${prod.price.toStringAsFixed(2)}', style: const TextStyle(fontSize: 12, color: Color(0xFF0F62FE), fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );

              return LongPressDraggable<PosProduct>(
                data: prod,
                feedback: Material(
                  elevation: 6,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    color: Colors.amber.shade100,
                    child: Text('+ Preferiti: ${prod.name}', style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
                child: cardContent,
              );
            },
          ),
        ),

        if (widget.posConfig.showQuickNoteBar)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            child: Row(
              children: [
                DropdownButton<String>(
                  value: _quickNoteDept,
                  items: const [
                    DropdownMenuItem(value: 'cucina', child: Text('Cucina')),
                    DropdownMenuItem(value: 'pizzeria', child: Text('Pizzeria')),
                    DropdownMenuItem(value: 'bar', child: Text('Bar')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _quickNoteDept = v);
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _quickStandaloneNoteCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Nota rapida diretta al reparto (stampa subito senza articoli)...',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: () async {
                    if (_quickStandaloneNoteCtrl.text.trim().isEmpty) return;
                    final tName = activeTab?.tableName ??
                        (isQuickBar
                            ? 'Conto Veloce'
                            : widget.posConfig.tables
                                .firstWhere((t) => t.id == _selectedTableId, orElse: () => RestaurantTable(id: '', roomId: '', name: 'Tavolo'))
                                .name);
                    try {
                      await EscPosService.printStandaloneNote(
                        printer: widget.getPrinterByRole(_quickNoteDept),
                        deptTitle: _quickNoteDept,
                        tableOrCustomer: tName,
                        noteText: _quickStandaloneNoteCtrl.text,
                        waiterName: _activeWaiter?.name ?? '',
                      );
                      _quickStandaloneNoteCtrl.clear();
                      widget.onNotify('Nota inviata direttamente in stampa!');
                    } catch (e) {
                      widget.onNotify('Errore stampa nota: $e', error: true);
                    }
                  },
                  icon: const Icon(Icons.send),
                  label: const Text('Stampa Nota'),
                ),
              ],
            ),
          ),

        Container(
          height: 205,
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            border: Border(top: BorderSide(color: Colors.grey.shade300)),
          ),
          padding: const EdgeInsets.all(8),
          child: Column(
            children: [
              Expanded(
                child: activeTab == null || activeTab.lines.isEmpty
                    ? const Center(child: Text('Tocca un piatto, una bibita o un preferito per aggiungerlo al conto'))
                    : ListView.builder(
                        itemCount: activeTab.lines.length,
                        itemBuilder: (_, idx) {
                          final line = activeTab.lines[idx];
                          final courseBadge = line.course == 2 ? ' [2ª]' : ' [1ª]';
                          final statusStr = line.brandNewQty > 0
                              ? ' (NUOVO: ${line.brandNewQty})'
                              : (line.sentQty > 0 ? ' [Inviato]' : ' [Senza stampa]');
                          return Row(
                            children: [
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                icon: const Icon(Icons.remove_circle, size: 18),
                                onPressed: () {
                                  if (line.qty > 1) {
                                    line.qty--;
                                    if (line.sentQty > line.qty) line.sentQty = line.qty;
                                    if (line.sentQty + line.silentQty > line.qty) {
                                      line.silentQty = (line.qty - line.sentQty).clamp(0, 999);
                                    }
                                  } else {
                                    activeTab.lines.removeAt(idx);
                                  }
                                  _saveOpenTables();
                                },
                              ),
                              const SizedBox(width: 6),
                              Text('${line.qty}x ', style: const TextStyle(fontWeight: FontWeight.bold)),
                              Expanded(
                                child: Text(
                                  '${line.name}$courseBadge${line.note.isNotEmpty ? " [${line.note}]" : ""}$statusStr',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                tooltip: 'Cambia 1ª / 2ª portata',
                                icon: Icon(
                                  line.course == 2 ? Icons.looks_two : Icons.looks_one,
                                  size: 19,
                                  color: line.course == 2 ? Colors.deepPurple : Colors.teal,
                                ),
                                onPressed: () {
                                  line.course = line.course == 1 ? 2 : 1;
                                  _saveOpenTables();
                                },
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                tooltip: 'Aggiungi nota al singolo prodotto',
                                icon: Icon(
                                  Icons.edit_note,
                                  size: 20,
                                  color: line.note.isNotEmpty ? Colors.deepOrange : Colors.blueGrey,
                                ),
                                onPressed: () async {
                                  final res = await _editNoteDialog(line.name, line.note);
                                  if (res != null) {
                                    line.note = res;
                                    _saveOpenTables();
                                  }
                                },
                              ),
                              const SizedBox(width: 8),
                              Text('EUR ${line.total.toStringAsFixed(2)}'),
                            ],
                          );
                        },
                      ),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _orderGeneralNoteCtrl,
                decoration: const InputDecoration(
                  hintText: 'Nota generale in fondo a tutta la comanda (stampata solo se compilata)...',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    isQuickBar
                        ? 'Totale Conto Veloce: EUR ${tableGrandTotal.toStringAsFixed(2)}'
                        : 'Totale Tavolo (incl. coperti): EUR ${tableGrandTotal.toStringAsFixed(2)}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  FilledButton.icon(
                    onPressed: _sendUnsentTableItems,
                    icon: const Icon(Icons.print),
                    label: const Text('INVIA COMANDA AI REPARTI'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOpenTablesSidebar() {
    final openList = _openTables.values.toList();
    return Container(
      color: Colors.orange.withValues(alpha: 0.04),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long, color: Colors.deepOrange, size: 18),
              const SizedBox(width: 6),
              Text('CONTI APERTI (${openList.length})', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: openList.isEmpty
                ? const Center(
                    child: Text(
                      'Nessun tavolo o conto aperto',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    itemCount: openList.length,
                    itemBuilder: (_, i) {
                      final tab = openList[i];
                      final isQuick = tab.tableId == _quickBarId;
                      final tot = tab.itemsTotal + (isQuick ? 0.0 : (tab.covers * widget.posConfig.coverChargePrice));
                      final isSel = tab.tableId == _selectedTableId;
                      return Card(
                        color: isSel ? Theme.of(context).colorScheme.primaryContainer : null,
                        child: ListTile(
                          dense: true,
                          title: Text(tab.tableName, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            isQuick
                                ? 'Banco • EUR ${tot.toStringAsFixed(2)}'
                                : '${tab.roomName} • ${tab.covers} cop.\nEUR ${tot.toStringAsFixed(2)}',
                          ),
                          isThreeLine: !isQuick,
                          onTap: () => setState(() {
                            _selectedTableId = tab.tableId;
                            if (tab.tableId != _quickBarId) _lastRealTableId = tab.tableId;
                            _mobileSubTab = 1;
                          }),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // MODALITÀ 2: MENÙ PRANZO CON TAVOLI APERTI, PRECONTO E CHIUSURA TAVOLO
  // ==========================================================================
  OpenLunchTableTab _getOrCreateLunchTab(String tableId) {
    final table = widget.posConfig.tables.firstWhere(
      (t) => t.id == tableId,
      orElse: () => RestaurantTable(id: tableId, roomId: 'r1', name: 'Tavolo Pranzo'),
    );
    final room = widget.posConfig.rooms.firstWhere(
      (r) => r.id == table.roomId,
      orElse: () => DiningRoom(id: 'r1', name: 'Sala'),
    );
    return _openLunchTables.putIfAbsent(
      tableId,
      () => OpenLunchTableTab(
        tableId: tableId,
        tableName: table.name,
        roomName: room.name,
        covers: 2,
      ),
    );
  }

  Future<void> _printLunchPreconto(OpenLunchTableTab tab) async {
    final formulaLines = <Map<String, dynamic>>[];
    for (final f in widget.posConfig.lunchFormulas) {
      final cnt = tab.formulaCounts[f.id] ?? 0;
      if (cnt > 0) {
        formulaLines.add({
          'qty': cnt,
          'name': f.name,
          'total': cnt * f.price,
        });
      }
    }
    if (formulaLines.isEmpty) {
      widget.onNotify('Seleziona almeno una formula/pacchetto pranzo per stampare il preconto.', error: true);
      return;
    }

    final splitCount = await _askPrecontoSplitDialog(tab.covers);
    if (splitCount == null) return;

    try {
      await EscPosService.printPreconto(
        printer: widget.getPrinterByRole('default'),
        restaurantName: widget.posConfig.restaurantName,
        tableName: '${tab.tableName} (PRANZO)',
        roomName: tab.roomName,
        covers: tab.covers,
        coverPrice: 0.0,
        lines: formulaLines,
        waiterName: _activeWaiter?.name ?? '',
        splitCount: splitCount,
      );
      widget.onNotify('Preconto Menù Pranzo stampato per ${tab.tableName}!');
    } catch (e) {
      widget.onNotify('Errore stampa preconto pranzo: $e', error: true);
    }
  }

  Future<void> _confirmAndCloseLunchTable(String tableId) async {
    final tab = _openLunchTables[tableId];
    if (tab == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Chiudi Tavolo Menù Pranzo'),
        content: Text('Sei sicuro di voler chiudere il tavolo pranzo "${tab.tableName}" e azzerare il conto?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sì, Chiudi Tavolo'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      _markClosed(_closedLunchUntil, tableId);
      _openLunchTables.remove(tableId);
      await _saveOpenLunchTables();
      widget.onNotify('Tavolo pranzo "${tab.tableName}" chiuso.');
    }
  }

  Future<void> _sendLunchOrder(String validLunchTable) async {
    final tab = _getOrCreateLunchTab(validLunchTable);
    final unprinted = tab.lines.where((l) => l.unprintedQty > 0).toList();
    final brandNew = tab.lines.where((l) => l.brandNewQty > 0).toList();
    final note = _lunchGeneralNoteCtrl.text.trim();

    final hasC1 = unprinted.any((l) => l.course == 1);
    final hasC2 = unprinted.any((l) => l.course == 2);
    final c1Sent = tab.lines.any((l) => l.course == 1 && l.sentQty > 0);
    final c2Sent = tab.lines.any((l) => l.course == 2 && l.sentQty > 0);

    if (unprinted.isEmpty && note.isEmpty && !c1Sent && !c2Sent) {
      widget.onNotify('Seleziona almeno una portata o scrivi una nota da mandare.', error: true);
      return;
    }

    final choice = await _askSendModeDialog(
      hasCourse1Unprinted: hasC1,
      hasCourse2Unprinted: hasC2,
      course1AlreadyPrinted: c1Sent,
      course2AlreadyPrinted: c2Sent,
      hasBrandNewItems: brandNew.isNotEmpty,
      hasOlderUnprintedItems: tab.lines.any((l) => l.silentQty > 0 && l.unprintedQty > 0),
    );
    if (choice == null) return;

    if (choice == 'silent') {
      for (final l in brandNew) {
        l.silentQty = (l.qty - l.sentQty).clamp(0, 999);
      }
      _lunchGeneralNoteCtrl.clear();
      await _saveOpenLunchTables();
      widget.onNotify('Comanda pranzo registrata senza stampare.');
      return;
    }

    List<TableOrderLine> targetLines;
    String courseTag = '';
    bool isReprint = false;
    if (choice == 'additions') {
      targetLines = brandNew;
      courseTag = ' [AGGIUNTA]';
    } else if (choice == 'course1') {
      courseTag = ' [1ª PORTATA]';
      if (hasC1) {
        targetLines = unprinted.where((l) => l.course == 1).toList();
      } else {
        targetLines = tab.lines.where((l) => l.course == 1 && l.sentQty > 0).toList();
        isReprint = true;
      }
    } else if (choice == 'course2') {
      courseTag = ' [2ª PORTATA]';
      if (hasC2) {
        targetLines = unprinted.where((l) => l.course == 2).toList();
      } else {
        targetLines = tab.lines.where((l) => l.course == 2 && l.sentQty > 0).toList();
        isReprint = true;
      }
    } else {
      targetLines = unprinted.isNotEmpty ? unprinted : tab.lines.where((l) => l.sentQty > 0).toList();
      if (unprinted.isEmpty) isReprint = true;
    }

    final selectedItems = targetLines
        .map((l) => OrderItem(
              id: l.id,
              name: l.name,
              qty: isReprint ? l.sentQty : (choice == 'additions' ? l.brandNewQty : l.unprintedQty),
              department: l.department,
              note: l.note,
            ))
        .toList();

    final chosenFormulas = <String>[];
    for (final f in widget.posConfig.lunchFormulas) {
      final cnt = tab.formulaCounts[f.id] ?? 0;
      if (cnt > 0) chosenFormulas.add('${cnt}x ${f.name}');
    }

    try {
      if (selectedItems.isEmpty && note.isNotEmpty) {
        await EscPosService.printStandaloneNote(
          printer: widget.getPrinterByRole('cucina'),
          deptTitle: 'CUCINA - MENU PRANZO',
          tableOrCustomer: '${tab.tableName} (${tab.covers} pers.)',
          noteText: note,
          waiterName: _activeWaiter?.name ?? '',
        );
      } else {
        final kOrder = KitchenOrder(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          tableOrCustomer: '${tab.tableName} (${tab.covers} pers.)$courseTag',
          waiterName: _activeWaiter?.name ?? '',
          generalNote: [
            if (chosenFormulas.isNotEmpty) 'Formule: ${chosenFormulas.join(", ")}',
            if (note.isNotEmpty) note,
          ].join(' | '),
          createdAt: DateTime.now(),
          items: selectedItems,
        );
        for (final dept in ['bar', 'cucina']) {
          final dItems = selectedItems.where((i) => i.department == dept).toList();
          if (dItems.isNotEmpty) {
            await EscPosService.printKitchenTicket(
              printer: widget.getPrinterByRole(dept),
              order: kOrder,
              deptItems: dItems,
              deptTitle: '$dept (PRANZO)',
              isUpdate: isReprint,
            );
          }
        }
        widget.onOrdersUpdated([kOrder, ...widget.orders]);
      }
      if (!isReprint) {
        for (final l in targetLines) {
          l.sentQty = l.qty;
          l.silentQty = 0;
        }
      }
      _lunchGeneralNoteCtrl.clear();
      await _saveOpenLunchTables();
      widget.onNotify('Comanda Menù Pranzo inviata (tavolo salvato nei tavoli aperti)!');
    } catch (e) {
      widget.onNotify('Errore stampa pranzo: $e', error: true);
    }
  }

  Widget _buildLunchDishTile(LunchMenuEntry item, String sec, String validLunchTable, OpenLunchTableTab? activeLunchTab, {bool mobile = false}) {
    final lineIdx = activeLunchTab?.lines.indexWhere((l) => l.productId == item.id) ?? -1;
    final existingLine = (lineIdx >= 0 && activeLunchTab != null) ? activeLunchTab.lines[lineIdx] : null;
    final q = existingLine?.qty ?? 0;
    final sentQ = existingLine?.sentQty ?? 0;
    final dNote = existingLine?.note ?? '';

    return Container(
      margin: EdgeInsets.symmetric(vertical: mobile ? 3 : 2),
      padding: EdgeInsets.symmetric(horizontal: mobile ? 8 : 2, vertical: mobile ? 6 : 2),
      decoration: mobile
          ? BoxDecoration(
              color: q > 0 ? const Color(0xFF0F62FE).withValues(alpha: 0.08) : Colors.grey.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: q > 0 ? const Color(0xFF0F62FE).withValues(alpha: 0.4) : Colors.grey.shade300),
            )
          : null,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () {
                final tab = _getOrCreateLunchTab(validLunchTable);
                final lIdx = tab.lines.indexWhere((l) => l.productId == item.id);
                if (lIdx >= 0) {
                  tab.lines[lIdx].qty++;
                } else {
                  tab.lines.add(TableOrderLine(
                    id: 'ln_${DateTime.now().microsecondsSinceEpoch}',
                    productId: item.id,
                    name: item.name,
                    price: 0,
                    department: item.department,
                    course: (sec == 'Secondi' || sec == 'Contorni') ? 2 : 1,
                    qty: 1,
                  ));
                }
                _saveOpenLunchTables();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '${item.name}${dNote.isNotEmpty ? " [$dNote]" : ""}${sentQ > 0 ? " (inv:$sentQ)" : ""}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: mobile ? 16 : 15,
                    color: sentQ > 0 && sentQ == q ? Colors.green.shade800 : Colors.black87,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            padding: EdgeInsets.all(mobile ? 6 : 0),
            constraints: const BoxConstraints(),
            icon: Icon(Icons.edit_note, size: mobile ? 26 : 22, color: dNote.isNotEmpty ? Colors.deepOrange : Colors.grey),
            onPressed: () async {
              final res = await _editNoteDialog(item.name, dNote);
              if (res != null) {
                final tab = _getOrCreateLunchTab(validLunchTable);
                final lIdx = tab.lines.indexWhere((l) => l.productId == item.id);
                if (lIdx >= 0) {
                  tab.lines[lIdx].note = res;
                } else {
                  tab.lines.add(TableOrderLine(
                    id: 'ln_${DateTime.now().microsecondsSinceEpoch}',
                    productId: item.id,
                    name: item.name,
                    price: 0,
                    department: item.department,
                    course: (sec == 'Secondi' || sec == 'Contorni') ? 2 : 1,
                    qty: 1,
                    note: res,
                  ));
                }
                _saveOpenLunchTables();
              }
            },
          ),
          IconButton(
            padding: EdgeInsets.all(mobile ? 6 : 0),
            constraints: const BoxConstraints(),
            icon: Icon(Icons.remove_circle_outline, size: mobile ? 28 : 22),
            onPressed: () {
              final tab = _openLunchTables[validLunchTable];
              if (tab == null) return;
              final lIdx = tab.lines.indexWhere((l) => l.productId == item.id);
              if (lIdx >= 0) {
                if (tab.lines[lIdx].qty > 1) {
                  tab.lines[lIdx].qty--;
                  if (tab.lines[lIdx].sentQty > tab.lines[lIdx].qty) {
                    tab.lines[lIdx].sentQty = tab.lines[lIdx].qty;
                  }
                } else {
                  tab.lines.removeAt(lIdx);
                }
                _saveOpenLunchTables();
              }
            },
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: mobile ? 8 : 4),
            child: Text('$q', style: TextStyle(fontWeight: FontWeight.w900, fontSize: mobile ? 18 : 16)),
          ),
          IconButton(
            padding: EdgeInsets.all(mobile ? 6 : 0),
            constraints: const BoxConstraints(),
            icon: Icon(Icons.add_circle, size: mobile ? 30 : 24, color: const Color(0xFF0F62FE)),
            onPressed: () {
              final tab = _getOrCreateLunchTab(validLunchTable);
              final lIdx = tab.lines.indexWhere((l) => l.productId == item.id);
              if (lIdx >= 0) {
                tab.lines[lIdx].qty++;
              } else {
                tab.lines.add(TableOrderLine(
                  id: 'ln_${DateTime.now().microsecondsSinceEpoch}',
                  productId: item.id,
                  name: item.name,
                  price: 0,
                  department: item.department,
                  course: (sec == 'Secondi' || sec == 'Contorni') ? 2 : 1,
                  qty: 1,
                ));
              }
              _saveOpenLunchTables();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLunchMenuWorkspace() {
    final activeDay = _effectiveLunchDay;
    final sections = ['Primi', 'Secondi', 'Contorni', 'Bibite & Caffè'];
    final isMobile = MediaQuery.of(context).size.width < 850;

    final validLunchTable = widget.posConfig.tables.any((t) => t.id == _lunchSelectedTableId)
        ? _lunchSelectedTableId!
        : (widget.posConfig.tables.isNotEmpty ? widget.posConfig.tables.first.id : 't_lunch_1');

    final activeLunchTab = _openLunchTables[validLunchTable];
    final currentCovers = activeLunchTab?.covers ?? 2;
    final lunchTotal = activeLunchTab?.totalWithFormulas(widget.posConfig.lunchFormulas) ?? 0.0;

    if (isMobile) {
      return Column(
        children: [
          if (_openLunchTables.isNotEmpty)
            Container(
              height: 40,
              color: Colors.indigo.withValues(alpha: 0.06),
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                scrollDirection: Axis.horizontal,
                itemCount: _openLunchTables.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final lt = _openLunchTables.values.elementAt(i);
                  final isSel = lt.tableId == validLunchTable;
                  return ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      '${lt.tableName} (${lt.covers}p)',
                      style: TextStyle(fontSize: 12, fontWeight: isSel ? FontWeight.bold : FontWeight.normal),
                    ),
                    selected: isSel,
                    onSelected: (_) => setState(() => _lunchSelectedTableId = lt.tableId),
                  );
                },
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(10),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: validLunchTable,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Tavolo',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          border: OutlineInputBorder(),
                        ),
                        items: widget.posConfig.tables.map((t) {
                          final r = widget.posConfig.rooms.firstWhere(
                            (rm) => rm.id == t.roomId,
                            orElse: () => DiningRoom(id: '', name: ''),
                          );
                          return DropdownMenuItem(
                            value: t.id,
                            child: Text('${t.name} (${r.name})', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                          );
                        }).toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => _lunchSelectedTableId = v);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade400),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.people, size: 16),
                          IconButton(
                            padding: const EdgeInsets.all(4),
                            constraints: const BoxConstraints(),
                            icon: const Icon(Icons.remove_circle_outline, size: 20),
                            onPressed: () {
                              final tab = _getOrCreateLunchTab(validLunchTable);
                              if (tab.covers > 1) tab.covers--;
                              _saveOpenLunchTables();
                            },
                          ),
                          Text('$currentCovers', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                          IconButton(
                            padding: const EdgeInsets.all(4),
                            constraints: const BoxConstraints(),
                            icon: const Icon(Icons.add_circle_outline, size: 20),
                            onPressed: () {
                              final tab = _getOrCreateLunchTab(validLunchTable);
                              tab.covers++;
                              _saveOpenLunchTables();
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      'Totale: EUR ${lunchTotal.toStringAsFixed(2)}',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: Color(0xFF0F62FE)),
                    ),
                    const Spacer(),
                    if (activeLunchTab != null) ...[
                      IconButton(
                        tooltip: 'Preconto Pranzo',
                        icon: const Icon(Icons.receipt, color: Color(0xFF0F62FE)),
                        onPressed: () => _printLunchPreconto(activeLunchTab),
                      ),
                      IconButton(
                        tooltip: 'Chiudi Tavolo',
                        icon: const Icon(Icons.check_circle_outline, color: Colors.red),
                        onPressed: () => _confirmAndCloseLunchTable(validLunchTable),
                      ),
                    ],
                  ],
                ),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Formule Menù Pranzo:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: widget.posConfig.lunchFormulas.map((f) {
                          final cnt = activeLunchTab?.formulaCounts[f.id] ?? 0;
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: cnt > 0 ? Theme.of(context).colorScheme.primaryContainer : Colors.white,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.grey.shade400),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('${f.name} (${f.price.toStringAsFixed(2)}€)',
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                                IconButton(
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  constraints: const BoxConstraints(),
                                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                                  onPressed: () {
                                    final tab = _getOrCreateLunchTab(validLunchTable);
                                    if ((tab.formulaCounts[f.id] ?? 0) > 0) {
                                      tab.formulaCounts[f.id] = (tab.formulaCounts[f.id] ?? 0) - 1;
                                      _saveOpenLunchTables();
                                    }
                                  },
                                ),
                                Text('$cnt', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                IconButton(
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  constraints: const BoxConstraints(),
                                  icon: const Icon(Icons.add_circle, size: 20, color: Color(0xFF0F62FE)),
                                  onPressed: () {
                                    final tab = _getOrCreateLunchTab(validLunchTable);
                                    tab.formulaCounts[f.id] = (tab.formulaCounts[f.id] ?? 0) + 1;
                                    _saveOpenLunchTables();
                                  },
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                ...sections.map((sec) {
                  final items = widget.posConfig.lunchEntries
                      .where((e) => e.dayOfWeek == activeDay && e.section == sec)
                      .toList();
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.restaurant_menu, size: 22, color: Color(0xFF0F62FE)),
                              const SizedBox(width: 8),
                              Text(
                                sec.toUpperCase(),
                                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: Color(0xFF0F62FE)),
                              ),
                            ],
                          ),
                          const Divider(height: 12),
                          if (items.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text('Nessun piatto inserito per oggi', style: TextStyle(color: Colors.grey, fontSize: 13)),
                            )
                          else
                            ...items.map((item) => _buildLunchDishTile(item, sec, validLunchTable, activeLunchTab, mobile: true)),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _lunchGeneralNoteCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Nota cucina pranzo...',
                      border: OutlineInputBorder(),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: () => _sendLunchOrder(validLunchTable),
                  icon: const Icon(Icons.print, size: 18),
                  label: const Text('INVIA'),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 3,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 215,
                      child: DropdownButtonFormField<String>(
                        value: validLunchTable,
                        decoration: const InputDecoration(labelText: 'Tavolo Ristorante', isDense: true, border: OutlineInputBorder()),
                        items: widget.posConfig.tables.map((t) {
                          final r = widget.posConfig.rooms.firstWhere(
                            (rm) => rm.id == t.roomId,
                            orElse: () => DiningRoom(id: '', name: ''),
                          );
                          return DropdownMenuItem(value: t.id, child: Text('${t.name} (${r.name})'));
                        }).toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => _lunchSelectedTableId = v);
                        },
                      ),
                    ),
                    const Chip(
                      avatar: Icon(Icons.restaurant_menu, size: 16),
                      label: Text('Menù del giorno', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.people, size: 18),
                        const SizedBox(width: 4),
                        const Text('Persone:', style: TextStyle(fontWeight: FontWeight.bold)),
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () {
                            final tab = _getOrCreateLunchTab(validLunchTable);
                            if (tab.covers > 1) tab.covers--;
                            _saveOpenLunchTables();
                          },
                        ),
                        Text('$currentCovers', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        IconButton(
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: () {
                            final tab = _getOrCreateLunchTab(validLunchTable);
                            tab.covers++;
                            _saveOpenLunchTables();
                          },
                        ),
                      ],
                    ),
                    if (activeLunchTab != null) ...[
                      FilledButton.tonalIcon(
                        onPressed: () => _printLunchPreconto(activeLunchTab),
                        icon: const Icon(Icons.receipt),
                        label: const Text('Preconto Pranzo'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _confirmAndCloseLunchTable(validLunchTable),
                        icon: const Icon(Icons.check_circle_outline, color: Colors.red),
                        label: const Text('Chiudi Tavolo'),
                      ),
                    ],
                    Text('Totale: EUR ${lunchTotal.toStringAsFixed(2)}',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF0F62FE))),
                  ],
                ),
                const SizedBox(height: 8),

                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Seleziona Formule / Pacchetti scelti al tavolo (anche combinabili tra loro):',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: widget.posConfig.lunchFormulas.map((f) {
                          final cnt = activeLunchTab?.formulaCounts[f.id] ?? 0;
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: cnt > 0 ? Theme.of(context).colorScheme.primaryContainer : Colors.white,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.grey.shade400),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('${f.name} (EUR ${f.price.toStringAsFixed(2)})',
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                                IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                  icon: const Icon(Icons.remove_circle_outline, size: 18),
                                  onPressed: () {
                                    final tab = _getOrCreateLunchTab(validLunchTable);
                                    if ((tab.formulaCounts[f.id] ?? 0) > 0) {
                                      tab.formulaCounts[f.id] = (tab.formulaCounts[f.id] ?? 0) - 1;
                                      _saveOpenLunchTables();
                                    }
                                  },
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                  child: Text('$cnt', style: const TextStyle(fontWeight: FontWeight.bold)),
                                ),
                                IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                  icon: const Icon(Icons.add_circle, size: 18, color: Color(0xFF0F62FE)),
                                  onPressed: () {
                                    final tab = _getOrCreateLunchTab(validLunchTable);
                                    tab.formulaCounts[f.id] = (tab.formulaCounts[f.id] ?? 0) + 1;
                                    _saveOpenLunchTables();
                                  },
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: sections.map((sec) {
                      final items = widget.posConfig.lunchEntries
                          .where((e) => e.dayOfWeek == activeDay && e.section == sec)
                          .toList();
                      return Expanded(
                        child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    const Icon(Icons.restaurant_menu, size: 20, color: Color(0xFF0F62FE)),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        sec.toUpperCase(),
                                        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17, color: Color(0xFF0F62FE)),
                                      ),
                                    ),
                                  ],
                                ),
                                const Divider(thickness: 1.5),
                                Expanded(
                                  child: ListView.builder(
                                    itemCount: items.length,
                                    itemBuilder: (_, idx) => _buildLunchDishTile(items[idx], sec, validLunchTable, activeLunchTab, mobile: false),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 8),

                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _lunchGeneralNoteCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nota generale comanda pranzo (inviabile anche da sola senza cliccare piatti)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      onPressed: () => _sendLunchOrder(validLunchTable),
                      icon: const Icon(Icons.print),
                      label: const Text('INVIA PRANZO / NOTA'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const VerticalDivider(width: 1),
        SizedBox(
          width: 255,
          child: Container(
            color: Colors.indigo.withValues(alpha: 0.04),
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.lunch_dining, color: Colors.indigo, size: 18),
                    const SizedBox(width: 6),
                    Text('TAVOLI PRANZO APERTI (${_openLunchTables.length})',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _openLunchTables.isEmpty
                      ? const Center(
                          child: Text(
                            'Nessun tavolo pranzo aperto.\nSeleziona un tavolo e aggiungi formule o piatti.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                        )
                      : ListView.builder(
                          itemCount: _openLunchTables.length,
                          itemBuilder: (_, i) {
                            final lt = _openLunchTables.values.elementAt(i);
                            final tot = lt.totalWithFormulas(widget.posConfig.lunchFormulas);
                            final isSel = lt.tableId == validLunchTable;
                            final totalDishes = lt.lines.fold<int>(0, (sum, l) => sum + l.qty);
                            return Card(
                              color: isSel ? Theme.of(context).colorScheme.primaryContainer : null,
                              child: ListTile(
                                dense: true,
                                title: Text(lt.tableName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                subtitle: Text(
                                  '${lt.roomName} • ${lt.covers} pers. • $totalDishes piatti\nEUR ${tot.toStringAsFixed(2)}',
                                ),
                                isThreeLine: true,
                                trailing: IconButton(
                                  icon: const Icon(Icons.close, size: 18, color: Colors.red),
                                  tooltip: 'Chiudi tavolo pranzo',
                                  onPressed: () => _confirmAndCloseLunchTable(lt.tableId),
                                ),
                                onTap: () => setState(() => _lunchSelectedTableId = lt.tableId),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ==========================================================================
  // MODALITÀ 3: ASPORTO PERSISTENTE CON PRECONTO + SCELTA STAMPA
  // ==========================================================================
  void _createNewTakeawayCustomer() {
    final name = _newTaCustomerCtrl.text.trim().isEmpty
        ? 'Cliente Asporto #${_openTakeaways.length + 1}'
        : _newTaCustomerCtrl.text.trim();
    final time = _newTaTimeCtrl.text.trim();
    final id = 'ta_ord_${DateTime.now().millisecondsSinceEpoch}';

    _openTakeaways[id] = TakeawayTab(
      id: id,
      customerName: name,
      pickupTime: time,
      waiterName: _activeWaiter?.name ?? '',
      openedAt: DateTime.now(),
      lines: [],
    );
    _selectedTakeawayId = id;
    _newTaCustomerCtrl.clear();
    _newTaTimeCtrl.clear();
    _saveOpenTakeaways();
  }

  void _addProductToTakeaway(PosProduct prod) {
    if (_selectedTakeawayId == null || !_openTakeaways.containsKey(_selectedTakeawayId)) {
      _createNewTakeawayCustomer();
    }
    final tab = _openTakeaways[_selectedTakeawayId!]!;
    final idx = tab.lines.indexWhere((l) => l.productId == prod.id && l.note.isEmpty);
    if (idx >= 0) {
      tab.lines[idx].qty++;
    } else {
      tab.lines.add(TableOrderLine(
        id: 'ta_line_${DateTime.now().microsecondsSinceEpoch}',
        productId: prod.id,
        name: prod.name,
        price: prod.price,
        vatRate: prod.vatRate,
        department: prod.department,
        course: _courseForCategory(prod.category),
        qty: 1,
      ));
    }
    _saveOpenTakeaways();
  }

  Future<void> _sendUnsentTakeawayItems() async {
    if (_selectedTakeawayId == null || !_openTakeaways.containsKey(_selectedTakeawayId)) return;
    final tab = _openTakeaways[_selectedTakeawayId!]!;
    final unsent = tab.lines.where((l) => l.unprintedQty > 0).toList();
    final note = _taGeneralNoteCtrl.text.trim();

    if (unsent.isEmpty && note.isEmpty) {
      widget.onNotify('Nessun nuovo prodotto o nota da inviare per questo cliente.');
      return;
    }

    final choice = await _askSendModeDialog(
      hasCourse1Unprinted: unsent.any((l) => l.course == 1),
      hasCourse2Unprinted: unsent.any((l) => l.course == 2),
      course1AlreadyPrinted: false,
      course2AlreadyPrinted: false,
      hasBrandNewItems: unsent.isNotEmpty,
      hasOlderUnprintedItems: false,
    );
    if (choice == null) return;

    if (choice == 'silent') {
      for (final l in unsent) {
        l.silentQty = (l.qty - l.sentQty).clamp(0, 999);
      }
      _taGeneralNoteCtrl.clear();
      await _saveOpenTakeaways();
      widget.onNotify('Asporto registrato senza stampare.');
      return;
    }

    final targetLines = choice == 'course1'
        ? unsent.where((l) => l.course == 1).toList()
        : (choice == 'course2' ? unsent.where((l) => l.course == 2).toList() : unsent);

    final items = targetLines
        .map((l) => OrderItem(
              id: l.id,
              name: l.name,
              qty: l.unprintedQty,
              department: l.department,
              note: l.note,
            ))
        .toList();

    final kOrder = KitchenOrder(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      tableOrCustomer: 'ASPORTO: ${tab.customerName}',
      pickupTime: tab.pickupTime,
      isPreorder: tab.pickupTime.isNotEmpty,
      waiterName: _activeWaiter?.name ?? '',
      generalNote: note,
      createdAt: DateTime.now(),
      items: items,
    );

    try {
      for (final dept in ['bar', 'pizzeria', 'cucina']) {
        final dItems = items.where((x) => x.department == dept).toList();
        if (dItems.isNotEmpty) {
          await EscPosService.printKitchenTicket(
            printer: widget.getPrinterByRole(dept),
            order: kOrder,
            deptItems: dItems,
            deptTitle: '$dept - ASPORTO',
          );
        }
      }
      for (final l in targetLines) {
        l.sentQty = l.qty;
        l.silentQty = 0;
      }
      _taGeneralNoteCtrl.clear();
      await _saveOpenTakeaways();
      widget.onOrdersUpdated([kOrder, ...widget.orders]);
      widget.onNotify('Comanda Asporto inviata (cliente mantenuto aperto per preconto)!');
    } catch (e) {
      widget.onNotify('Errore stampa asporto: $e', error: true);
    }
  }

  Future<void> _printTakeawayPreconto() async {
    if (_selectedTakeawayId == null || !_openTakeaways.containsKey(_selectedTakeawayId)) return;
    final tab = _openTakeaways[_selectedTakeawayId!]!;
    final splitCount = await _askPrecontoSplitDialog(2);
    if (splitCount == null) return;

    try {
      await EscPosService.printPreconto(
        printer: widget.getPrinterByRole('default'),
        restaurantName: widget.posConfig.restaurantName,
        tableName: 'ASPORTO: ${tab.customerName}',
        roomName: tab.pickupTime.isNotEmpty ? 'Ritiro ${tab.pickupTime}' : 'Asporto',
        covers: 0,
        coverPrice: 0.0,
        lines: tab.lines.map((l) => {'qty': l.qty, 'name': l.name, 'total': l.total}).toList(),
        waiterName: _activeWaiter?.name ?? tab.waiterName,
        splitCount: splitCount,
      );
      widget.onNotify('Preconto Asporto stampato per ${tab.customerName}!');
    } catch (e) {
      widget.onNotify('Errore stampa preconto asporto: $e', error: true);
    }
  }

  Future<void> _confirmAndDeleteTakeaway(String id) async {
    final tab = _openTakeaways[id];
    if (tab == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Chiudi ed Elimina Cliente Asporto'),
        content: Text('Sei sicuro di voler chiudere ed eliminare l\'asporto di "${tab.customerName}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sì, Elimina'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      _markClosed(_closedTakeawayUntil, id);
      _openTakeaways.remove(id);
      if (_selectedTakeawayId == id) {
        _selectedTakeawayId = _openTakeaways.isNotEmpty ? _openTakeaways.keys.first : null;
      }
      await _saveOpenTakeaways();
      widget.onNotify('Asporto "${tab.customerName}" chiuso.');
    }
  }

  Widget _buildTakeawayWorkspace() {
    final taProducts = _takeawayCategory == 'Tutti'
        ? widget.posConfig.takeawayProducts
        : widget.posConfig.takeawayProducts.where((p) => p.category == _takeawayCategory).toList();
    final categories = ['Tutti', 'Antipasti', 'Primi', 'Secondi', 'Contorni', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'];
    final activeTa = _selectedTakeawayId != null ? _openTakeaways[_selectedTakeawayId] : null;
    final isMobile = MediaQuery.of(context).size.width < 850;

    if (isMobile) {
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            color: Colors.teal.withValues(alpha: 0.06),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _newTaCustomerCtrl,
                        decoration: const InputDecoration(
                          hintText: 'Nome Cliente',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _newTaTimeCtrl,
                        decoration: const InputDecoration(
                          hintText: 'Ora (20:15)',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    FilledButton(
                      onPressed: _createNewTakeawayCustomer,
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10)),
                      child: const Text('+ Apri'),
                    ),
                  ],
                ),
                if (_openTakeaways.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 36,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _openTakeaways.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (_, i) {
                        final ta = _openTakeaways.values.elementAt(i);
                        final isSel = ta.id == _selectedTakeawayId;
                        return InputChip(
                          visualDensity: VisualDensity.compact,
                          selected: isSel,
                          label: Text(
                            '${ta.customerName}${ta.pickupTime.isNotEmpty ? " (${ta.pickupTime})" : ""}',
                            style: TextStyle(fontSize: 12, fontWeight: isSel ? FontWeight.bold : FontWeight.normal),
                          ),
                          onSelected: (_) => setState(() => _selectedTakeawayId = ta.id),
                          onDeleted: () => _confirmAndDeleteTakeaway(ta.id),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              scrollDirection: Axis.horizontal,
              itemCount: categories.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final c = categories[i];
                return ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(c, style: const TextStyle(fontSize: 12)),
                  selected: _takeawayCategory == c,
                  onSelected: (_) => setState(() => _takeawayCategory = c),
                );
              },
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              itemCount: taProducts.length,
              itemBuilder: (_, i) {
                final prod = taProducts[i];
                return Card(
                  margin: const EdgeInsets.only(bottom: 6),
                  child: ListTile(
                    dense: true,
                    title: Text(prod.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    subtitle: Text('${prod.category} • EUR ${prod.price.toStringAsFixed(2)}', style: const TextStyle(fontSize: 12)),
                    trailing: FilledButton.tonalIcon(
                      onPressed: () => _addProductToTakeaway(prod),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Aggiungi'),
                    ),
                    onTap: () => _addProductToTakeaway(prod),
                  ),
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (activeTa != null && activeTa.lines.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 115),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: activeTa.lines.length,
                      itemBuilder: (_, idx) {
                        final line = activeTa.lines[idx];
                        return Row(
                          children: [
                            IconButton(
                              padding: const EdgeInsets.all(2),
                              constraints: const BoxConstraints(),
                              icon: const Icon(Icons.remove_circle, size: 20),
                              onPressed: () {
                                if (line.qty > 1) {
                                  line.qty--;
                                  if (line.sentQty > line.qty) line.sentQty = line.qty;
                                } else {
                                  activeTa.lines.removeAt(idx);
                                }
                                _saveOpenTakeaways();
                              },
                            ),
                            Text(' ${line.qty}x ', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                            Expanded(
                              child: Text(
                                '${line.name}${line.note.isNotEmpty ? " [${line.note}]" : ""}${line.unprintedQty > 0 ? " (NUOVO)" : ""}',
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            IconButton(
                              padding: const EdgeInsets.all(2),
                              constraints: const BoxConstraints(),
                              icon: Icon(Icons.edit_note, size: 20, color: line.note.isNotEmpty ? Colors.deepOrange : Colors.blueGrey),
                              onPressed: () async {
                                final res = await _editNoteDialog(line.name, line.note);
                                if (res != null) {
                                  line.note = res;
                                  _saveOpenTakeaways();
                                }
                              },
                            ),
                            Text(' ${line.total.toStringAsFixed(2)}€', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                          ],
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _taGeneralNoteCtrl,
                        decoration: const InputDecoration(
                          hintText: 'Nota comanda asporto...',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    if (activeTa != null) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Preconto',
                        icon: const Icon(Icons.receipt, color: Color(0xFF0F62FE)),
                        onPressed: _printTakeawayPreconto,
                      ),
                    ],
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      onPressed: _sendUnsentTakeawayItems,
                      icon: const Icon(Icons.print, size: 18),
                      label: Text(activeTa == null ? 'INVIA' : 'INVIA (${activeTa.total.toStringAsFixed(2)}€)'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 3,
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                color: Colors.white,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 210,
                      child: TextField(
                        controller: _newTaCustomerCtrl,
                        decoration: const InputDecoration(labelText: 'Nuovo Cliente Asporto', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    SizedBox(
                      width: 140,
                      child: TextField(
                        controller: _newTaTimeCtrl,
                        decoration: const InputDecoration(labelText: 'Ora Ritiro (20:15)', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _createNewTakeawayCustomer,
                      icon: const Icon(Icons.person_add),
                      label: const Text('Apri Cliente'),
                    ),
                    if (activeTa != null) ...[
                      FilledButton.tonalIcon(
                        onPressed: _printTakeawayPreconto,
                        icon: const Icon(Icons.receipt),
                        label: Text('Preconto (${activeTa.customerName})'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _confirmAndDeleteTakeaway(activeTa.id),
                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                        label: const Text('Chiudi Cliente'),
                      ),
                    ],
                  ],
                ),
              ),

              SizedBox(
                height: 42,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  scrollDirection: Axis.horizontal,
                  itemCount: categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (_, i) {
                    final c = categories[i];
                    return ChoiceChip(
                      label: Text(c),
                      selected: _takeawayCategory == c,
                      onSelected: (_) => setState(() => _takeawayCategory = c),
                    );
                  },
                ),
              ),

              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.all(10),
                  itemCount: taProducts.length,
                  itemBuilder: (_, i) {
                    final prod = taProducts[i];
                    return Card(
                      child: ListTile(
                        title: Text(prod.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text('${prod.category} • EUR ${prod.price.toStringAsFixed(2)}'),
                        trailing: FilledButton.tonalIcon(
                          onPressed: () => _addProductToTakeaway(prod),
                          icon: const Icon(Icons.add),
                          label: const Text('Aggiungi'),
                        ),
                      ),
                    );
                  },
                ),
              ),

              Container(
                height: 205,
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  border: Border(top: BorderSide(color: Colors.grey.shade300)),
                ),
                padding: const EdgeInsets.all(8),
                child: Column(
                  children: [
                    Expanded(
                      child: activeTa == null || activeTa.lines.isEmpty
                          ? const Center(child: Text('Apri o seleziona un cliente asporto e aggiungi i prodotti'))
                          : ListView.builder(
                              itemCount: activeTa.lines.length,
                              itemBuilder: (_, idx) {
                                final line = activeTa.lines[idx];
                                return Row(
                                  children: [
                                    IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      icon: const Icon(Icons.remove_circle, size: 18),
                                      onPressed: () {
                                        if (line.qty > 1) {
                                          line.qty--;
                                          if (line.sentQty > line.qty) line.sentQty = line.qty;
                                        } else {
                                          activeTa.lines.removeAt(idx);
                                        }
                                        _saveOpenTakeaways();
                                      },
                                    ),
                                    const SizedBox(width: 6),
                                    Text('${line.qty}x ', style: const TextStyle(fontWeight: FontWeight.bold)),
                                    Expanded(
                                      child: Text(
                                        '${line.name}${line.note.isNotEmpty ? " [${line.note}]" : ""}${line.unprintedQty > 0 ? " (NUOVO: ${line.unprintedQty})" : " [Inviato]"}',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      icon: Icon(Icons.edit_note, size: 20, color: line.note.isNotEmpty ? Colors.deepOrange : Colors.blueGrey),
                                      onPressed: () async {
                                        final res = await _editNoteDialog(line.name, line.note);
                                        if (res != null) {
                                          line.note = res;
                                          _saveOpenTakeaways();
                                        }
                                      },
                                    ),
                                    const SizedBox(width: 8),
                                    Text('EUR ${line.total.toStringAsFixed(2)}'),
                                  ],
                                );
                              },
                            ),
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: _taGeneralNoteCtrl,
                      decoration: const InputDecoration(
                        hintText: 'Nota generale in fondo alla comanda Asporto (stampata solo se compilata)...',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          activeTa == null
                              ? 'Nessun cliente selezionato'
                              : '${activeTa.customerName} — Totale: EUR ${activeTa.total.toStringAsFixed(2)}',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        FilledButton.icon(
                          onPressed: _sendUnsentTakeawayItems,
                          icon: const Icon(Icons.print),
                          label: const Text('INVIA COMANDA ASPORTO'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        SizedBox(
          width: 255,
          child: Container(
            color: Colors.teal.withValues(alpha: 0.04),
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.takeout_dining, color: Colors.teal, size: 18),
                    const SizedBox(width: 6),
                    Text('ASPORTI APERTI (${_openTakeaways.length})',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _openTakeaways.isEmpty
                      ? const Center(
                          child: Text(
                            'Nessun cliente asporto aperto.\nRestano qui finché non li elimini.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                        )
                      : ListView.builder(
                          itemCount: _openTakeaways.length,
                          itemBuilder: (_, i) {
                            final ta = _openTakeaways.values.elementAt(i);
                            final isSel = ta.id == _selectedTakeawayId;
                            return Card(
                              color: isSel ? Theme.of(context).colorScheme.primaryContainer : null,
                              child: ListTile(
                                dense: true,
                                title: Text(ta.customerName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                subtitle: Text(
                                  '${ta.pickupTime.isNotEmpty ? "Ritiro ${ta.pickupTime} • " : ""}EUR ${ta.total.toStringAsFixed(2)}',
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.close, size: 18, color: Colors.red),
                                  tooltip: 'Chiudi ed elimina cliente',
                                  onPressed: () => _confirmAndDeleteTakeaway(ta.id),
                                ),
                                onTap: () => setState(() => _selectedTakeawayId = ta.id),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

Map<String, dynamic> _asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};


String _normSearch(String s) {
  const from = 'àáâäèéêëìíîïòóôöùúûüç';
  const to = 'aaaaeeeeiiiioooouuuuc';
  var r = s.toLowerCase();
  for (var i = 0; i < from.length; i++) {
    r = r.replaceAll(from[i], to[i]);
  }
  return r;
}
