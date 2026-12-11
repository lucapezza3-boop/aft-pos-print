import 'cloud_sync_service.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'escpos_service.dart';
import 'models.dart';
import 'orders_tab.dart';
import 'pos_models.dart';
import 'sync_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AftPosPrintApp());
}

class AftPosPrintApp extends StatelessWidget {
  const AftPosPrintApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AFT Pos-Print',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF0F62FE),
        useMaterial3: true,
        brightness: Brightness.light,
      ),
      home: const MainShell(),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _tabIndex = 0;
  bool _isAppUnlocked = kIsWeb;
  final TextEditingController _startupPinCtrl = TextEditingController();
  final SyncService _sync = SyncService();

  List<PrinterDevice> _printers = [
    PrinterDevice(id: 'p1', name: 'Stampante Principale / Cassa', ip: '192.168.1.200', role: 'default'),
    PrinterDevice(id: 'p2', name: 'Stampante Bar / Bibite', ip: '192.168.1.200', role: 'bar'),
    PrinterDevice(id: 'p3', name: 'Stampante Pizzeria', ip: '192.168.1.200', role: 'pizzeria'),
    PrinterDevice(id: 'p4', name: 'Stampante Cucina', ip: '192.168.1.200', role: 'cucina'),
  ];

  ReceiptConfig _receiptConfig = ReceiptConfig();
  PosConfig _posConfig = PosConfig.defaults();
  List<KitchenOrder> _orders = [];

  @override
  void initState() {
    super.initState();
    _loadState();
    _sync.onOrdersChanged = (updated) {
      setState(() => _orders = updated);
      _saveOrders();
    };
  }

  Future<void> _loadState() async {
    final prefs = await SharedPreferences.getInstance();
    final pStr = prefs.getString('printers');
    if (pStr != null) {
      _printers = (jsonDecode(pStr) as List)
          .map((e) => PrinterDevice.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    final rStr = prefs.getString('receipt_config');
    if (rStr != null) {
      _receiptConfig = ReceiptConfig.decode(rStr);
    }
    final posStr = prefs.getString('pos_config');
    if (posStr != null) {
      _posConfig = PosConfig.decode(posStr);
    }
    final oStr = prefs.getString('orders');
    if (oStr != null) {
      _orders = (jsonDecode(oStr) as List)
          .map((e) => KitchenOrder.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      _sync.orders = _orders;
    }

    final savedMaster = prefs.getBool('is_master') ?? true;
    final savedMasterIp = prefs.getString('master_ip') ?? '';
    if (savedMaster) {
      await _sync.startMaster();
    } else if (savedMasterIp.isNotEmpty) {
      await _sync.connectToMaster(savedMasterIp);
    }
    setState(() {});
  }

  Future<void> _savePrinters() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('printers', jsonEncode(_printers.map((e) => e.toJson()).toList()));
    setState(() {});
  }

  Future<void> _savePosConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pos_config', _posConfig.encode());
    setState(() {});
  }

  Future<bool> _verifyAdminPin() async {
    final ctrl = TextEditingController();
    bool ok = false;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Accesso Protetto (PIN Admin)'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Inserisci Codice PIN Admin',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) {
            if (ctrl.text.trim() == _posConfig.adminPin) {
              ok = true;
              Navigator.pop(ctx);
            } else {
              _showMsg('Codice PIN non valido!', error: true);
            }
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim() == _posConfig.adminPin) {
                ok = true;
                Navigator.pop(ctx);
              } else {
                _showMsg('Codice PIN non valido!', error: true);
              }
            },
            child: const Text('Sblocca'),
          ),
        ],
      ),
    );
    return ok;
  }

  Future<void> _saveReceiptConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('receipt_config', _receiptConfig.encode());
    setState(() {});
  }

  Future<void> _saveOrders() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('orders', jsonEncode(_orders.map((e) => e.toJson()).toList()));
    _sync.broadcastOrders(_orders);
    setState(() {});
  }

  PrinterDevice _getPrinterByRole(String role) {
    return _printers.firstWhere(
      (p) => p.role == role,
      orElse: () => _printers.first,
    );
  }

  void _showMsg(String msg, {bool error = false}) {
    if (!mounted) return;
    final isNarrow = MediaQuery.of(context).size.width < 750;
    final topOffset = MediaQuery.of(context).size.height - (isNarrow ? 150 : 120);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontWeight: FontWeight.bold)),
          backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.only(
            left: 12,
            right: 12,
            bottom: topOffset > 60 ? topOffset : 60,
          ),
          duration: const Duration(milliseconds: 1400),
        ),
      );
  }

  String _formattedItalianDateTime() {
    final now = DateTime.now();
    const days = ['Lunedì', 'Martedì', 'Mercoledì', 'Giovedì', 'Venerdì', 'Sabato', 'Domenica'];
    final dayName = days[(now.weekday - 1).clamp(0, 6)];
    final dateStr = DateFormat('dd/MM/yyyy').format(now);
    final timeStr = DateFormat('HH:mm:ss').format(now);
    return '$dayName $dateStr • $timeStr';
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAppUnlocked) {
      return Scaffold(
        backgroundColor: const Color(0xFFF3F6FB),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Card(
              elevation: 4,
              margin: const EdgeInsets.all(20),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.lock_outline, size: 48, color: Color(0xFF0F62FE)),
                    const SizedBox(height: 12),
                    Text(
                      _posConfig.restaurantName.toUpperCase(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Cassa Centrale Protetta • Inserisci Password Admin',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: Colors.black54),
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _startupPinCtrl,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Password / PIN Amministratore',
                        prefixIcon: Icon(Icons.vpn_key),
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) {
                        if (_startupPinCtrl.text.trim() == _posConfig.adminPin) {
                          _startupPinCtrl.clear();
                          setState(() => _isAppUnlocked = true);
                        } else {
                          _showMsg('Password Amministratore errata!', error: true);
                        }
                      },
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () {
                        if (_startupPinCtrl.text.trim() == _posConfig.adminPin) {
                          _startupPinCtrl.clear();
                          setState(() => _isAppUnlocked = true);
                        } else {
                          _showMsg('Password Amministratore errata!', error: true);
                        }
                      },
                      icon: const Icon(Icons.lock_open),
                      label: const Text('Sblocca Cassa'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final tabEntries = <({Widget page, NavigationDestination dest, bool isExtra})>[
      (
        page: OrdersTab(
          orders: _orders,
          printers: _printers,
          getPrinterByRole: _getPrinterByRole,
          onOrdersUpdated: (list) {
            _orders = list;
            _saveOrders();
          },
          onNotify: _showMsg,
          posConfig: _posConfig,
          onPosConfigChanged: (cfg) {
            setState(() {
              _posConfig = cfg;
            });
            _savePosConfig();
            if (CloudSyncService.current.enabled && CloudSyncService.current.isPrintBridge) {
              CloudSyncService.saveState({
                'posConfig': _posConfig.toJson(),
              });
            }
          },
          onVerifyAdminPin: _verifyAdminPin,
        ),
        dest: const NavigationDestination(icon: Icon(Icons.restaurant_menu), label: 'Comande'),
        isExtra: false,
      ),
      if (_posConfig.showReceiptsTab)
        (
          page: ReceiptsTab(
            config: _receiptConfig,
            printer: _getPrinterByRole('default'),
            onConfigChanged: (cfg) {
              _receiptConfig = cfg;
              _saveReceiptConfig();
            },
            onNotify: _showMsg,
          ),
          dest: const NavigationDestination(icon: Icon(Icons.receipt_long), label: 'Scontrini'),
          isExtra: true,
        ),
      if (_posConfig.showLabelsTab)
        (
          page: LabelsTab(
            printer: _getPrinterByRole('default'),
            onNotify: _showMsg,
          ),
          dest: const NavigationDestination(icon: Icon(Icons.qr_code_2), label: 'Etichette'),
          isExtra: true,
        ),
      if (_posConfig.showSettingsTab)
        (
          page: SettingsTab(
            printers: _printers,
            sync: _sync,
            onPrintersChanged: (list) {
              _printers = list;
              _savePrinters();
            },
            onNotify: _showMsg,
          ),
          dest: const NavigationDestination(icon: Icon(Icons.print), label: 'Stampanti & Rete'),
          isExtra: true,
        ),
    ];

    final safeIndex = _tabIndex.clamp(0, tabEntries.length - 1);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            StreamBuilder<int>(
              stream: Stream.periodic(const Duration(seconds: 1), (x) => x),
              builder: (_, __) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F62FE).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.access_time, size: 16, color: Color(0xFF0F62FE)),
                    const SizedBox(width: 6),
                    Text(
                      _formattedItalianDateTime(),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF0F62FE)),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            const Text('AFT Pos-Print', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          ],
        ),
        actions: [
          AnimatedBuilder(
            animation: _sync,
            builder: (_, __) => Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Chip(
                avatar: Icon(
                  _sync.isMaster ? Icons.hub : Icons.sync,
                  size: 16,
                  color: _sync.isConnected ? Colors.green : Colors.orange,
                ),
                label: Text(
                  _sync.isMaster
                      ? 'Centrale (${_sync.localIp})'
                      : (_sync.isConnected ? 'Sync: ${_sync.masterIp}' : 'Offline'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          )
        ],
      ),
      body: tabEntries[safeIndex].page,
      bottomNavigationBar: tabEntries.length > 1
          ? NavigationBar(
              selectedIndex: safeIndex,
              onDestinationSelected: (i) async {
                if (i == safeIndex) return;
                if (tabEntries[i].isExtra && _posConfig.requirePinForExtraTabs) {
                  final ok = await _verifyAdminPin();
                  if (!ok) return;
                }
                setState(() => _tabIndex = i);
              },
              destinations: tabEntries.map((e) => e.dest).toList(),
            )
          : null,
    );
  }
}

class ReceiptsTab extends StatefulWidget {
  final ReceiptConfig config;
  final PrinterDevice printer;
  final Function(ReceiptConfig) onConfigChanged;
  final Function(String, {bool error}) onNotify;

  const ReceiptsTab({
    super.key,
    required this.config,
    required this.printer,
    required this.onConfigChanged,
    required this.onNotify,
  });

  @override
  State<ReceiptsTab> createState() => _ReceiptsTabState();
}

class _ReceiptsTabState extends State<ReceiptsTab> {
  final List<ReceiptItem> _items = [];
  final _prodNameCtrl = TextEditingController();
  final _prodPriceCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: '0');
  int _prodQty = 1;
  int _prodVat = 22;
  String _paymentMethod = 'Contanti';
  DateTime _selectedDateTime = DateTime.now();

  double get _subtotal => _items.fold(0.0, (sum, e) => sum + e.total);
  double get _discount => double.tryParse(_discountCtrl.text.replaceAll(',', '.')) ?? 0.0;
  double get _total => (_subtotal - _discount).clamp(0.0, double.infinity);

  void _openConfigDialog() {
    final nameCtrl = TextEditingController(text: widget.config.businessName);
    final addrCtrl = TextEditingController(text: widget.config.address);
    final vatCtrl = TextEditingController(text: widget.config.vatNumber);
    final phoneCtrl = TextEditingController(text: widget.config.phone);
    final docCtrl = TextEditingController(text: widget.config.docNumber.toString());
    final returnCtrl = TextEditingController(text: widget.config.returnPolicy);
    final footerCtrl = TextEditingController(text: widget.config.footerNotes);
    String logoB64 = widget.config.logoBase64;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Intestazione, Dati e Norme Scontrino'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      ElevatedButton.icon(
                        onPressed: () async {
                          final res = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
                          if (res != null && res.files.single.bytes != null) {
                            setDlgState(() => logoB64 = base64Encode(res.files.single.bytes!));
                          }
                        },
                        icon: const Icon(Icons.image),
                        label: const Text('Carica Logo'),
                      ),
                      const SizedBox(width: 8),
                      if (logoB64.isNotEmpty)
                        TextButton(
                          onPressed: () => setDlgState(() => logoB64 = ''),
                          child: const Text('Rimuovi Logo', style: TextStyle(color: Colors.red)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Ragione Sociale / Nome')),
                  TextField(controller: addrCtrl, decoration: const InputDecoration(labelText: 'Indirizzo completo')),
                  TextField(controller: vatCtrl, decoration: const InputDecoration(labelText: 'Partita IVA / Codice Fiscale')),
                  TextField(controller: phoneCtrl, decoration: const InputDecoration(labelText: 'Telefono / Email / Sito')),
                  TextField(
                    controller: docCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Prossimo Numero Documento'),
                  ),
                  TextField(
                    controller: returnCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'Garanzie e condizioni di reso'),
                  ),
                  TextField(
                    controller: footerCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Norme operatore / cliente e piè di pagina'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(
              onPressed: () {
                widget.onConfigChanged(ReceiptConfig(
                  businessName: nameCtrl.text,
                  address: addrCtrl.text,
                  vatNumber: vatCtrl.text,
                  phone: phoneCtrl.text,
                  logoBase64: logoB64,
                  docNumber: int.tryParse(docCtrl.text) ?? 1,
                  returnPolicy: returnCtrl.text,
                  footerNotes: footerCtrl.text,
                ));
                Navigator.pop(ctx);
              },
              child: const Text('Salva Modello'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: ListTile(
              title: Text(widget.config.businessName, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('${widget.config.vatNumber} • Doc. N. ${widget.config.docNumber}'),
              trailing: FilledButton.tonalIcon(
                onPressed: _openConfigDialog,
                icon: const Icon(Icons.tune),
                label: const Text('Modifica Intestazione & Resi'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Inserimento prodotto
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Aggiungi Voce / Prodotto', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _prodNameCtrl,
                          decoration: const InputDecoration(labelText: 'Descrizione articolo', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 1,
                        child: TextField(
                          controller: _prodPriceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Prezzo €', border: OutlineInputBorder()),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Text('Q.tà: '),
                      IconButton(
                        onPressed: () => setState(() => _prodQty = _prodQty > 1 ? _prodQty - 1 : 1),
                        icon: const Icon(Icons.remove),
                      ),
                      Text('$_prodQty', style: const TextStyle(fontWeight: FontWeight.bold)),
                      IconButton(
                        onPressed: () => setState(() => _prodQty++),
                        icon: const Icon(Icons.add),
                      ),
                      const SizedBox(width: 12),
                      const Text('IVA: '),
                      DropdownButton<int>(
                        value: _prodVat,
                        items: const [
                          DropdownMenuItem(value: 0, child: Text('0%')),
                          DropdownMenuItem(value: 4, child: Text('4%')),
                          DropdownMenuItem(value: 5, child: Text('5%')),
                          DropdownMenuItem(value: 10, child: Text('10%')),
                          DropdownMenuItem(value: 22, child: Text('22%')),
                        ],
                        onChanged: (v) => setState(() => _prodVat = v!),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: () {
                          final price = double.tryParse(_prodPriceCtrl.text.replaceAll(',', '.')) ?? 0.0;
                          if (_prodNameCtrl.text.trim().isEmpty || price <= 0) return;
                          setState(() {
                            _items.add(ReceiptItem(
                              name: _prodNameCtrl.text.trim(),
                              qty: _prodQty,
                              unitPrice: price,
                              vatRate: _prodVat,
                            ));
                            _prodNameCtrl.clear();
                            _prodPriceCtrl.clear();
                            _prodQty = 1;
                          });
                        },
                        icon: const Icon(Icons.add_shopping_cart),
                        label: const Text('Inserisci'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          // Lista articoli
          ..._items.asMap().entries.map((entry) {
            final idx = entry.key;
            final it = entry.value;
            return ListTile(
              title: Text('${it.qty}x ${it.name}'),
              subtitle: Text('IVA ${it.vatRate}% • Unit: €${it.unitPrice.toStringAsFixed(2)}'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('€ ${it.total.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: () => setState(() => _items.removeAt(idx)),
                  ),
                ],
              ),
            );
          }),
          const Divider(),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _discountCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Buono Sconto / Sconto (€)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _paymentMethod,
                  decoration: const InputDecoration(labelText: 'Pagamento', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'Contanti', child: Text('Contanti')),
                    DropdownMenuItem(value: 'Carta / POS', child: Text('Carta / POS')),
                    DropdownMenuItem(value: 'Satispay', child: Text('Satispay')),
                    DropdownMenuItem(value: 'Buono Pasto', child: Text('Buono Pasto')),
                  ],
                  onChanged: (v) => setState(() => _paymentMethod = v!),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _selectedDateTime,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2035),
                  );
                  if (d != null && mounted) {
                    final t = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay.fromDateTime(_selectedDateTime),
                    );
                    setState(() {
                      _selectedDateTime = DateTime(
                        d.year,
                        d.month,
                        d.day,
                        t?.hour ?? _selectedDateTime.hour,
                        t?.minute ?? _selectedDateTime.minute,
                      );
                    });
                  }
                },
                icon: const Icon(Icons.calendar_today, size: 16),
                label: Text('Data/Ora: ${DateFormat('dd/MM/yyyy HH:mm').format(_selectedDateTime)}'),
              ),
              Text(
                'TOTALE: € ${_total.toStringAsFixed(2)}',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: _items.isEmpty
                ? null
                : () async {
                    try {
                      await EscPosService.printReceipt(
                        printer: widget.printer,
                        config: widget.config,
                        items: _items,
                        discountAmount: _discount,
                        paymentMethod: _paymentMethod,
                        dateTime: _selectedDateTime,
                        docNumber: widget.config.docNumber,
                      );
                      // Incrementa numero documento
                      widget.config.docNumber++;
                      widget.onConfigChanged(widget.config);
                      setState(() {
                        _items.clear();
                        _discountCtrl.text = '0';
                        _selectedDateTime = DateTime.now();
                      });
                      widget.onNotify('Scontrino stampato su ${widget.printer.name}');
                    } catch (e) {
                      widget.onNotify('Errore stampa: $e', error: true);
                    }
                  },
            icon: const Icon(Icons.print),
            label: const Text('STAMPA SCONTRINO', style: TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 3. TAB ETICHETTE VINTED / CORRIERI (CARICA O TRASCINA PDF / FOTO)
// ============================================================================
class LabelsTab extends StatefulWidget {
  final PrinterDevice printer;
  final Function(String, {bool error}) onNotify;

  const LabelsTab({super.key, required this.printer, required this.onNotify});

  @override
  State<LabelsTab> createState() => _LabelsTabState();
}

class _LabelsTabState extends State<LabelsTab> {
  Uint8List? _previewImageBytes;
  String _fileName = '';
  bool _isDragging = false;
  double _contrastThreshold = 150;
  final _customTextCtrl = TextEditingController();

  Future<void> _processFile(String path, Uint8List? rawBytes) async {
    try {
      final bytes = rawBytes ?? await File(path).readAsBytes();
      final lower = path.toLowerCase();

      if (lower.endsWith('.pdf')) {
        // Rasterizza la prima pagina del PDF ad alta risoluzione (300 DPI)
        await for (final page in Printing.raster(bytes, pages: [0], dpi: 250)) {
          final png = await page.toPng();
          setState(() {
            _previewImageBytes = png;
            _fileName = path.split('/').last;
          });
          break;
        }
      } else {
        setState(() {
          _previewImageBytes = bytes;
          _fileName = path.split('/').last;
        });
      }
    } catch (e) {
      widget.onNotify('Errore caricamento file: $e', error: true);
    }
  }

  Future<void> _pickFile() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg', 'webp'],
      withData: true,
    );
    if (res != null) {
      final f = res.files.single;
      await _processFile(f.name, f.bytes);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropTarget(
          onDragEntered: (details) => setState(() => _isDragging = true),
          onDragExited: (details) => setState(() => _isDragging = false),
          onDragDone: (details) async {
            setState(() => _isDragging = false);
            if (details.files.isNotEmpty) {
              final file = details.files.first;
              final bytes = await file.readAsBytes();
              await _processFile(file.path, bytes);
            }
          },
          child: InkWell(
              onTap: _pickFile,
              child: Container(
                height: 160,
                decoration: BoxDecoration(
                  color: _isDragging ? Colors.blue.shade50 : Colors.grey.shade100,
                  border: Border.all(
                    color: _isDragging ? Colors.blue : Colors.grey.shade400,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.upload_file, size: 42, color: Colors.blue),
                    const SizedBox(height: 8),
                    Text(
                      _fileName.isEmpty
                          ? 'Carica o trascina qui Etichetta Vinted / PDF / Foto'
                          : 'File caricato: $_fileName',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const Text('Supporta PDF, PNG, JPG • Ottimizzazione automatica 80mm (576px)',
                        style: TextStyle(fontSize: 12, color: Colors.grey)),
                  ],
                ),
              ),
            ),
          ),
          if (_previewImageBytes != null) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                const Text('Nitidezza Barcode/Testo: '),
                Expanded(
                  child: Slider(
                    min: 80,
                    max: 220,
                    value: _contrastThreshold,
                    onChanged: (v) => setState(() => _contrastThreshold = v),
                  ),
                ),
              ],
            ),
            Container(
              constraints: const BoxConstraints(maxHeight: 280),
              decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300)),
              child: Image.memory(_previewImageBytes!, fit: BoxFit.contain),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: () async {
                try {
                  final raster = EscPosService.imageToEscPosRaster(
                    _previewImageBytes!,
                    maxWidth: 576,
                    threshold: _contrastThreshold.round(),
                  );
                  final bytes = <int>[
                    ...EscPosService.init,
                    ...EscPosService.alignCenter,
                    ...raster,
                    ...EscPosService.cutPaper,
                  ];
                  await EscPosService.sendBytes(widget.printer.ip, widget.printer.port, bytes);
                  widget.onNotify('Etichetta stampata su ${widget.printer.name}');
                } catch (e) {
                  widget.onNotify('Errore stampa etichetta: $e', error: true);
                }
              },
              icon: const Icon(Icons.print),
              label: const Text('STAMPA ETICHETTA PDF / FOTO'),
            ),
          ],
          const Divider(height: 36),
          const Text('Oppure stampa Etichetta Testo Veloce', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _customTextCtrl,
            maxLines: 4,
            decoration: const InputDecoration(
              hintText: 'Scrivi qui testo libero per etichetta pacco, nome destinatario o promemoria...',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              if (_customTextCtrl.text.trim().isEmpty) return;
              try {
                final bytes = <int>[
                  ...EscPosService.init,
                  ...EscPosService.alignCenter,
                  ...EscPosService.boldOn,
                  ...EscPosService.sizeTall,
                  ...utf8.encode('${_customTextCtrl.text.trim()}\n'),
                  ...EscPosService.sizeNormal,
                  ...EscPosService.cutPaper,
                ];
                await EscPosService.sendBytes(widget.printer.ip, widget.printer.port, bytes);
                widget.onNotify('Etichetta testo stampata!');
              } catch (e) {
                widget.onNotify('Errore stampa: $e', error: true);
              }
            },
            icon: const Icon(Icons.text_fields),
            label: const Text('Stampa Etichetta Testo'),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 4. TAB STAMPANTI, CAMBIO IP HARDWARE & SINCRONIZZAZIONE WI-FI
// ============================================================================
class SettingsTab extends StatefulWidget {
  final List<PrinterDevice> printers;
  final SyncService sync;
  final Function(List<PrinterDevice>) onPrintersChanged;
  final Function(String, {bool error}) onNotify;

  const SettingsTab({
    super.key,
    required this.printers,
    required this.sync,
    required this.onPrintersChanged,
    required this.onNotify,
  });

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  final _oldIpCtrl = TextEditingController(text: '192.168.123.100');
  final _newIpCtrl = TextEditingController(text: '192.168.1.200');
  final _masterIpCtrl = TextEditingController();
  bool _scanning = false;
  List<String> _foundIps = [];

  @override
  void initState() {
    super.initState();
    _masterIpCtrl.text = widget.sync.masterIp;
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Sezione Sincronizzazione Multi-Dispositivo
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Sincronizzazione Comande tra Dispositivi (Wi-Fi)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text('IP di questo dispositivo: ${widget.sync.localIp}'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Usa questo dispositivo come CENTRALE (Master)'),
                    subtitle: const Text('Attivalo sul dispositivo principale; sugli altri inserisci il suo IP.'),
                    value: widget.sync.isMaster,
                    onChanged: (v) async {
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.setBool('is_master', v);
                      if (v) {
                        await widget.sync.startMaster();
                      } else {
                        await widget.sync.stop();
                      }
                      setState(() {});
                    },
                  ),
                  if (!widget.sync.isMaster)
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _masterIpCtrl,
                            decoration: const InputDecoration(
                              labelText: 'IP del dispositivo Centrale',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () async {
                            final prefs = await SharedPreferences.getInstance();
                            await prefs.setString('master_ip', _masterIpCtrl.text.trim());
                            await widget.sync.connectToMaster(_masterIpCtrl.text.trim());
                            setState(() {});
                          },
                          child: const Text('Connetti'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Sezione Assegnazione Stampanti per Reparto
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Stampanti Assegnate (Cassa / Bar / Pizzeria / Cucina)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              TextButton.icon(
                onPressed: _scanning
                    ? null
                    : () async {
                        setState(() => _scanning = true);
                        final ips = await EscPosService.scanNetwork();
                        setState(() {
                          _foundIps = ips;
                          _scanning = false;
                        });
                        widget.onNotify('Trovate ${ips.length} stampanti sulla rete');
                      },
                icon: const Icon(Icons.search),
                label: Text(_scanning ? 'Scansione...' : 'Cerca IP in rete'),
              ),
            ],
          ),
          if (_foundIps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                children: _foundIps.map((ip) => Chip(label: Text('Trovata: $ip'))).toList(),
              ),
            ),
          ...widget.printers.map((p) {
            final ipCtrl = TextEditingController(text: p.ip);
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                          Text('Ruolo: ${p.role.toUpperCase()}', style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: ipCtrl,
                        decoration: const InputDecoration(labelText: 'Indirizzo IP', isDense: true),
                        onSubmitted: (val) {
                          p.ip = val.trim();
                          widget.onPrintersChanged(widget.printers);
                        },
                      ),
                    ),
                    IconButton(
                      tooltip: 'Salva IP',
                      icon: const Icon(Icons.save, color: Colors.blue),
                      onPressed: () {
                        p.ip = ipCtrl.text.trim();
                        widget.onPrintersChanged(widget.printers);
                        widget.onNotify('IP salvato per ${p.name}');
                      },
                    ),
                    IconButton(
                      tooltip: 'Stampa Test',
                      icon: const Icon(Icons.print, color: Colors.green),
                      onPressed: () async {
                        try {
                          await EscPosService.printTest(p.ip, p.port, p.name);
                          widget.onNotify('Test inviato a ${p.name}');
                        } catch (e) {
                          widget.onNotify('Errore connessione a ${p.ip}: $e', error: true);
                        }
                      },
                    ),
                  ],
                ),
              ),
            );
          }),

          const SizedBox(height: 16),
          // Utility Cambio IP Hardware Xprinter
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Cambia IP Permanente nella Stampante (Xprinter)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  const Text(
                    'Invia il comando diretto ESC/POS per riprogrammare l\'IP interno di una nuova stampante (es. da 192.168.123.100 a 192.168.1.201).',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _oldIpCtrl,
                          decoration: const InputDecoration(labelText: 'IP Attuale', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _newIpCtrl,
                          decoration: const InputDecoration(labelText: 'Nuovo IP da assegnare', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () async {
                          try {
                            await EscPosService.changeXprinterIp(
                              _oldIpCtrl.text.trim(),
                              9100,
                              _newIpCtrl.text.trim(),
                            );
                            widget.onNotify('Comando inviato! Se senti 2 beep il nuovo IP è attivo.');
                          } catch (e) {
                            widget.onNotify('Errore cambio IP: $e', error: true);
                          }
                        },
                        child: const Text('Programma IP'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
