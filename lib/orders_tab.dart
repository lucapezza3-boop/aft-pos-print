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

  // Stato Ristorante
  Map<String, OpenTableTab> _openTables = {};
  String _selectedTableId = _quickBarId;
  String _selectedCategory = 'Tutti';
  final _orderGeneralNoteCtrl = TextEditingController();
  final _quickStandaloneNoteCtrl = TextEditingController();
  String _quickNoteDept = 'cucina';

  // Stato Menù Pranzo
  String? _lunchSelectedTableId;
  int _lunchCovers = 2;
  final Map<String, int> _lunchFormulaCounts = {};
  final Map<String, int> _lunchDishCounts = {};
  final Map<String, String> _lunchDishNotes = {};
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

  @override
  void initState() {
    super.initState();
    _initDailyState();
    if (widget.posConfig.tables.isNotEmpty) {
      _selectedTableId = widget.posConfig.tables.first.id;
      _lunchSelectedTableId = widget.posConfig.tables.first.id;
    }
    if (widget.posConfig.waiters.isNotEmpty) {
      _activeWaiter = widget.posConfig.waiters.first;
    }
    _dayRolloverTimer = Timer.periodic(const Duration(minutes: 1), (_) => _checkDailyReset());
  }

  @override
  void dispose() {
    _dayRolloverTimer?.cancel();
    super.dispose();
  }

  Future<void> _initDailyState() async {
    final prefs = await SharedPreferences.getInstance();
    final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final savedDay = prefs.getString('active_business_day') ?? todayKey;

    if (savedDay != todayKey) {
      await prefs.setString('active_business_day', todayKey);
      await prefs.remove('open_tables_map');
      await prefs.remove('open_takeaways_map');
      _openTables = {};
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
  }

  Future<void> _saveOpenTakeaways() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('active_business_day', DateFormat('yyyy-MM-dd').format(DateTime.now()));
    await prefs.setString(
      'open_takeaways_map',
      jsonEncode(_openTakeaways.map((k, v) => MapEntry(k, v.toJson()))),
    );
    setState(() {});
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
      return _openTables.putIfAbsent(
        _quickBarId,
        () => OpenTableTab(
          tableId: _quickBarId,
          tableName: 'Conto Veloce / Bar',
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

  Future<void> _sendUnsentTableItems() async {
    if (!_openTables.containsKey(_selectedTableId)) return;
    final tab = _openTables[_selectedTableId]!;
    final unsent = tab.lines.where((l) => l.unsentQty > 0).toList();
    final genNote = _orderGeneralNoteCtrl.text.trim();

    if (unsent.isEmpty && genNote.isEmpty) {
      widget.onNotify('Nessuna nuova portata o nota da inviare ai reparti.');
      return;
    }

    final orderItems = unsent
        .map((l) => OrderItem(
              id: l.id,
              name: l.name,
              qty: l.unsentQty,
              department: l.department,
              note: l.note,
            ))
        .toList();

    // Cameriere separato in alto; generalNote popolata SOLO se l'utente ha scritto una nota
    final kOrder = KitchenOrder(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      tableOrCustomer: _selectedTableId == _quickBarId
          ? 'CONTO VELOCE / BAR'
          : '${tab.tableName} (${tab.roomName}) - Coperti: ${tab.covers}',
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
          );
        }
      }
      for (final l in unsent) {
        l.sentQty = l.qty;
      }
      _orderGeneralNoteCtrl.clear();
      await _saveOpenTables();
      widget.onOrdersUpdated([kOrder, ...widget.orders]);
      widget.onNotify('Comanda inviata ai reparti!');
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
      );
      widget.onNotify('Preconto / Riepilogo stampato per ${tab.tableName}!');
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
        content: Text('Sei sicuro di voler chiudere il tavolo "$name" e azzerare il conto?'),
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
      _openTables.remove(_selectedTableId);
      await _saveOpenTables();
      widget.onNotify('Conto chiuso e "$name" liberato.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Barra superiore: Nome Ristorante + Switch 3 Modalità + Cameriere + Modifica Schermata + Gestione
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
                            onSave: widget.onPosConfigChanged,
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

        // Barra rapida personalizzazione layout (visibile quando "Modifica Schermata" è attivo)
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
  // MODALITÀ 1: RISTORANTE + DRAG & DROP PREFERITI + LAYOUT PERSONALIZZABILE
  // ==========================================================================
  Widget _buildRestaurantWorkspace() {
    final favorites = widget.posConfig.products.where((p) => p.isFavorite).toList();
    final categories = ['Tutti', 'Antipasti', 'Primi', 'Secondi', 'Contorni', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'];
    final filteredProducts = _selectedCategory == 'Tutti'
        ? widget.posConfig.products
        : widget.posConfig.products.where((p) => p.category == _selectedCategory).toList();

    final activeTab = _openTables[_selectedTableId];
    final isQuickBar = _selectedTableId == _quickBarId;
    final currentCovers = isQuickBar ? 0 : (activeTab?.covers ?? 2);
    final coverCost = isQuickBar ? 0.0 : (currentCovers * widget.posConfig.coverChargePrice);
    final tableGrandTotal = (activeTab?.itemsTotal ?? 0.0) + (activeTab != null ? coverCost : 0.0);

    final favPanel = SizedBox(width: 215, child: _buildFavoritesSidebar(favorites));
    final openPanel = SizedBox(width: 245, child: _buildOpenTablesSidebar());
    final centerPanel = Expanded(
      flex: 3,
      child: _buildCenterMenuAndOrder(categories, filteredProducts, activeTab, currentCovers, tableGrandTotal, isQuickBar),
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
              FilledButton.tonalIcon(
                onPressed: () => setState(() => _selectedTableId = _quickBarId),
                icon: const Icon(Icons.local_cafe, size: 18),
                label: const Text('Conto Veloce Bar', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 10),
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
    final tableItems = <DropdownMenuItem<String>>[
      const DropdownMenuItem(
        value: _quickBarId,
        child: Row(
          children: [
            Icon(Icons.flash_on, size: 16, color: Colors.orange),
            SizedBox(width: 4),
            Text('Conto Veloce / Banco Bar', style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
      ),
      ...widget.posConfig.tables.map((t) {
        final r = widget.posConfig.rooms.firstWhere(
          (rm) => rm.id == t.roomId,
          orElse: () => DiningRoom(id: '', name: ''),
        );
        return DropdownMenuItem(value: t.id, child: Text('${t.name} (${r.name})'));
      }),
    ];

    final validValue = (_selectedTableId == _quickBarId || widget.posConfig.tables.any((t) => t.id == _selectedTableId))
        ? _selectedTableId
        : _quickBarId;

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
              SizedBox(
                width: 235,
                child: DropdownButtonFormField<String>(
                  value: validValue,
                  decoration: const InputDecoration(labelText: 'Tavolo o Conto Veloce', isDense: true, border: OutlineInputBorder()),
                  items: tableItems,
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedTableId = v);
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
                          final tab = _getOrCreateActiveTab();
                          if (tab.covers > 0) tab.covers--;
                          _saveOpenTables();
                        },
                      ),
                      Text('$currentCovers', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: () {
                          final tab = _getOrCreateActiveTab();
                          tab.covers++;
                          _saveOpenTables();
                        },
                      ),
                    ],
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _printTablePreconto,
                icon: const Icon(Icons.receipt),
                label: Text(isQuickBar ? 'Stampa Conto Bar' : 'Stampa Preconto'),
              ),
              if (activeTab != null)
                OutlinedButton.icon(
                  onPressed: _confirmAndCloseTable,
                  icon: const Icon(Icons.check_circle_outline, color: Colors.red),
                  label: Text(isQuickBar ? 'Azzera Conto Bar' : 'Chiudi Tavolo'),
                ),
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
                selected: _selectedCategory == c,
                onSelected: (_) => setState(() => _selectedCategory = c),
              );
            },
          ),
        ),

        // Griglia Piatti e Bibite trascinabili nei Preferiti + tasto Stella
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
                            ? 'Banco Bar'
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
                          return Row(
                            children: [
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                icon: const Icon(Icons.remove_circle, size: 18),
                                onPressed: () {
                                  if (line.qty > 1) {
                                    line.qty--;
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
                                  '${line.name}${line.note.isNotEmpty ? " [${line.note}]" : ""}${line.unsentQty > 0 ? " (NUOVO: ${line.unsentQty})" : " [Inviato]"}',
                                  overflow: TextOverflow.ellipsis,
                                ),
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
                        ? 'Totale Conto Bar: EUR ${tableGrandTotal.toStringAsFixed(2)}'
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
                          onTap: () => setState(() => _selectedTableId = tab.tableId),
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
  // MODALITÀ 2: MENÙ PRANZO (SOLO "MENÙ DEL GIORNO", SENZA NOME GIORNO)
  // ==========================================================================
  Widget _buildLunchMenuWorkspace() {
    final activeDay = _effectiveLunchDay;
    final sections = ['Primi', 'Secondi', 'Contorni', 'Bibite & Caffè'];
    double lunchTotal = 0;
    for (final f in widget.posConfig.lunchFormulas) {
      lunchTotal += (_lunchFormulaCounts[f.id] ?? 0) * f.price;
    }

    final validLunchTable = widget.posConfig.tables.any((t) => t.id == _lunchSelectedTableId)
        ? _lunchSelectedTableId
        : (widget.posConfig.tables.isNotEmpty ? widget.posConfig.tables.first.id : null);

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Wrap(
            spacing: 12,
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
                  onChanged: (v) => setState(() => _lunchSelectedTableId = v),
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
                    onPressed: () => setState(() {
                      if (_lunchCovers > 1) _lunchCovers--;
                    }),
                  ),
                  Text('$_lunchCovers', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: () => setState(() => _lunchCovers++),
                  ),
                ],
              ),
              Text('Totale Menù Fisso: EUR ${lunchTotal.toStringAsFixed(2)}',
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
                    final cnt = _lunchFormulaCounts[f.id] ?? 0;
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
                            onPressed: () => setState(() {
                              if (cnt > 0) _lunchFormulaCounts[f.id] = cnt - 1;
                            }),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text('$cnt', style: const TextStyle(fontWeight: FontWeight.bold)),
                          ),
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            icon: const Icon(Icons.add_circle, size: 18, color: Color(0xFF0F62FE)),
                            onPressed: () => setState(() => _lunchFormulaCounts[f.id] = cnt + 1),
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
                          Text(sec.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                          const Divider(),
                          Expanded(
                            child: ListView.builder(
                              itemCount: items.length,
                              itemBuilder: (_, idx) {
                                final item = items[idx];
                                final q = _lunchDishCounts[item.id] ?? 0;
                                final dNote = _lunchDishNotes[item.id] ?? '';
                                return Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${item.name}${dNote.isNotEmpty ? " [$dNote]" : ""}',
                                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                                        ),
                                      ),
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: Icon(Icons.edit_note, size: 18, color: dNote.isNotEmpty ? Colors.deepOrange : Colors.grey),
                                        onPressed: () async {
                                          final res = await _editNoteDialog(item.name, dNote);
                                          if (res != null) setState(() => _lunchDishNotes[item.id] = res);
                                        },
                                      ),
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: const Icon(Icons.remove_circle_outline, size: 18),
                                        onPressed: () => setState(() {
                                          if (q > 0) _lunchDishCounts[item.id] = q - 1;
                                        }),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 4),
                                        child: Text('$q', style: const TextStyle(fontWeight: FontWeight.bold)),
                                      ),
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: const Icon(Icons.add_circle, size: 18, color: Color(0xFF0F62FE)),
                                        onPressed: () => setState(() => _lunchDishCounts[item.id] = q + 1),
                                      ),
                                    ],
                                  ),
                                );
                              },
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
                onPressed: () async {
                  final tableObj = widget.posConfig.tables.firstWhere(
                    (t) => t.id == validLunchTable,
                    orElse: () => RestaurantTable(id: '', roomId: '', name: 'Tavolo Pranzo'),
                  );

                  final selectedItems = <OrderItem>[];
                  for (final entry in widget.posConfig.lunchEntries.where((e) => e.dayOfWeek == activeDay)) {
                    final q = _lunchDishCounts[entry.id] ?? 0;
                    if (q > 0) {
                      selectedItems.add(OrderItem(
                        id: entry.id,
                        name: entry.name,
                        qty: q,
                        department: entry.department,
                        note: _lunchDishNotes[entry.id] ?? '',
                      ));
                    }
                  }

                  final chosenFormulas = <String>[];
                  for (final f in widget.posConfig.lunchFormulas) {
                    final cnt = _lunchFormulaCounts[f.id] ?? 0;
                    if (cnt > 0) chosenFormulas.add('${cnt}x ${f.name}');
                  }

                  final note = _lunchGeneralNoteCtrl.text.trim();
                  if (selectedItems.isEmpty && note.isEmpty) {
                    widget.onNotify('Seleziona almeno una portata o scrivi una nota da mandare.', error: true);
                    return;
                  }

                  try {
                    if (selectedItems.isEmpty && note.isNotEmpty) {
                      await EscPosService.printStandaloneNote(
                        printer: widget.getPrinterByRole('cucina'),
                        deptTitle: 'CUCINA - MENU PRANZO',
                        tableOrCustomer: '${tableObj.name} ($_lunchCovers pers.)',
                        noteText: note,
                        waiterName: _activeWaiter?.name ?? '',
                      );
                    } else {
                      final kOrder = KitchenOrder(
                        id: DateTime.now().millisecondsSinceEpoch.toString(),
                        tableOrCustomer: '${tableObj.name} ($_lunchCovers pers.)',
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
                          );
                        }
                      }
                      widget.onOrdersUpdated([kOrder, ...widget.orders]);
                    }
                    setState(() {
                      _lunchDishCounts.clear();
                      _lunchDishNotes.clear();
                      _lunchFormulaCounts.clear();
                      _lunchGeneralNoteCtrl.clear();
                    });
                    widget.onNotify('Comanda Menù Pranzo inviata!');
                  } catch (e) {
                    widget.onNotify('Errore stampa pranzo: $e', error: true);
                  }
                },
                icon: const Icon(Icons.print),
                label: const Text('INVIA PRANZO / NOTA'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // MODALITÀ 3: ASPORTO PERSISTENTE CON PRECONTO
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
        qty: 1,
      ));
    }
    _saveOpenTakeaways();
  }

  Future<void> _sendUnsentTakeawayItems() async {
    if (_selectedTakeawayId == null || !_openTakeaways.containsKey(_selectedTakeawayId)) return;
    final tab = _openTakeaways[_selectedTakeawayId!]!;
    final unsent = tab.lines.where((l) => l.unsentQty > 0).toList();
    final note = _taGeneralNoteCtrl.text.trim();

    if (unsent.isEmpty && note.isEmpty) {
      widget.onNotify('Nessun nuovo prodotto o nota da inviare per questo cliente.');
      return;
    }

    final items = unsent
        .map((l) => OrderItem(
              id: l.id,
              name: l.name,
              qty: l.unsentQty,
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
      for (final l in unsent) {
        l.sentQty = l.qty;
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
                                        '${line.name}${line.note.isNotEmpty ? " [${line.note}]" : ""}${line.unsentQty > 0 ? " (NUOVO: ${line.unsentQty})" : " [Inviato]"}',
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
