import 'dart:convert';
import 'package:flutter/material.dart';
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
  int _modeIndex = 0; // 0 = Ristorante, 1 = Menu Pranzo, 2 = Asporto
  WaiterUser? _activeWaiter;

  // Stato Ristorante
  Map<String, OpenTableTab> _openTables = {};
  String? _selectedTableId;
  String _selectedCategory = 'Tutti';
  final _quickNoteCtrl = TextEditingController();
  String _quickNoteDept = 'cucina';

  // Stato Menù Pranzo
  int _lunchCovers = 2;
  String _lunchTable = 'Tavolo Pranzo 1';
  final Map<String, int> _lunchQuantities = {};
  final _lunchNoteCtrl = TextEditingController();

  // Stato Asporto
  final _takeawayCustomerCtrl = TextEditingController();
  final _takeawayTimeCtrl = TextEditingController();
  final _takeawayNoteCtrl = TextEditingController();
  final Map<String, int> _takeawayQuantities = {};

  @override
  void initState() {
    super.initState();
    _loadOpenTables();
    if (widget.posConfig.tables.isNotEmpty) {
      _selectedTableId = widget.posConfig.tables.first.id;
    }
    if (widget.posConfig.waiters.isNotEmpty) {
      _activeWaiter = widget.posConfig.waiters.first;
    }
  }

  Future<void> _loadOpenTables() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('open_tables_map');
    if (raw != null) {
      final decoded = Map<String, dynamic>.from(jsonDecode(raw));
      setState(() {
        _openTables = decoded.map(
          (k, v) => MapEntry(k, OpenTableTab.fromJson(Map<String, dynamic>.from(v))),
        );
      });
    }
  }

  Future<void> _saveOpenTables() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'open_tables_map',
      jsonEncode(_openTables.map((k, v) => MapEntry(k, v.toJson()))),
    );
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

  Future<void> _sendUnsentTableItems() async {
    if (_selectedTableId == null || !_openTables.containsKey(_selectedTableId)) return;
    final tab = _openTables[_selectedTableId]!;
    final unsent = tab.lines.where((l) => l.unsentQty > 0).toList();
    if (unsent.isEmpty) {
      widget.onNotify('Nessuna nuova portata da inviare ai reparti.');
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

    final kOrder = KitchenOrder(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      tableOrCustomer: '${tab.tableName} (${tab.roomName}) - Coperti: ${tab.covers}',
      generalNote: _activeWaiter != null ? 'Cameriere: ${_activeWaiter!.name}' : '',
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
      await _saveOpenTables();
      widget.onOrdersUpdated([kOrder, ...widget.orders]);
      widget.onNotify('Comanda inviata ai reparti!');
    } catch (e) {
      widget.onNotify('Errore stampa comanda: $e', error: true);
    }
  }

  Future<void> _printTablePreconto() async {
    if (_selectedTableId == null || !_openTables.containsKey(_selectedTableId)) {
      widget.onNotify('Seleziona un tavolo aperto per il preconto.', error: true);
      return;
    }
    final tab = _openTables[_selectedTableId]!;
    try {
      await EscPosService.printPreconto(
        printer: widget.getPrinterByRole('default'),
        restaurantName: widget.posConfig.restaurantName,
        tableName: tab.tableName,
        roomName: tab.roomName,
        covers: tab.covers,
        coverPrice: widget.posConfig.coverChargePrice,
        lines: tab.lines
            .map((l) => {'qty': l.qty, 'name': l.name, 'total': l.total})
            .toList(),
        waiterName: _activeWaiter?.name ?? tab.waiterName,
      );
      widget.onNotify('Preconto stampato per ${tab.tableName}!');
    } catch (e) {
      widget.onNotify('Errore stampa preconto: $e', error: true);
    }
  }

  Future<void> _closeAndClearTable() async {
    if (_selectedTableId == null || !_openTables.containsKey(_selectedTableId)) return;
    final name = _openTables[_selectedTableId]!.tableName;
    _openTables.remove(_selectedTableId);
    await _saveOpenTables();
    widget.onNotify('Conto chiuso e tavolo $name liberato.');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Barra superiore: Nome Ristorante + Switch 3 Modalità + Cameriere + Gestione (PIN)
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
                  const SizedBox(width: 8),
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
  // MODALITÀ 1: RISTORANTE (SINISTRA PREFERITI | CENTRO MENU+CONTO | DESTRA TAVOLI APERTI)
  // ==========================================================================
  Widget _buildRestaurantWorkspace() {
    final favorites = widget.posConfig.products.where((p) => p.isFavorite).toList();
    final categories = ['Tutti', 'Antipasti', 'Primi', 'Secondi', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'];
    final filteredProducts = _selectedCategory == 'Tutti'
        ? widget.posConfig.products
        : widget.posConfig.products.where((p) => p.category == _selectedCategory).toList();

    final activeTab = _selectedTableId != null ? _openTables[_selectedTableId] : null;
    final currentCovers = activeTab?.covers ?? 2;
    final coverCost = currentCovers * widget.posConfig.coverChargePrice;
    final tableGrandTotal = (activeTab?.itemsTotal ?? 0.0) + (activeTab != null ? coverCost : 0.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 900;
        if (isCompact) {
          return DefaultTabController(
            length: 3,
            child: Column(
              children: [
                const TabBar(tabs: [
                  Tab(text: 'Preferiti'),
                  Tab(text: 'Menu & Tavolo'),
                  Tab(text: 'Tavoli Aperti'),
                ]),
                Expanded(
                  child: TabBarView(children: [
                    _buildFavoritesSidebar(favorites),
                    _buildCenterMenuAndOrder(categories, filteredProducts, activeTab, currentCovers, tableGrandTotal),
                    _buildOpenTablesSidebar(),
                  ]),
                ),
              ],
            ),
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // COLONNA SINISTRA: PREFERITI A PORTATA DI MANO
            SizedBox(width: 210, child: _buildFavoritesSidebar(favorites)),
            const VerticalDivider(width: 1),
            // COLONNA CENTRALE: SELETTORE TAVOLO, COPERTI, PRECONTO, FOTO PIATTI E CONTO ATTIVO
            Expanded(
              flex: 3,
              child: _buildCenterMenuAndOrder(categories, filteredProducts, activeTab, currentCovers, tableGrandTotal),
            ),
            const VerticalDivider(width: 1),
            // COLONNA DESTRA: TAVOLI CON CONTO APERTO
            SizedBox(width: 250, child: _buildOpenTablesSidebar()),
          ],
        );
      },
    );
  }

  Widget _buildFavoritesSidebar(List<PosProduct> favorites) {
    return Container(
      color: Colors.blueGrey.withValues(alpha: 0.04),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.star, color: Colors.amber, size: 18),
              SizedBox(width: 6),
              Text('RAPIDI / PREFERITI', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.builder(
              itemCount: favorites.length,
              itemBuilder: (_, i) {
                final f = favorites[i];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                    ),
                    onPressed: () => _addProductToTable(f),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(f.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        Text('EUR ${f.price.toStringAsFixed(2)}', style: const TextStyle(fontSize: 11)),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCenterMenuAndOrder(
    List<String> categories,
    List<PosProduct> products,
    OpenTableTab? activeTab,
    int currentCovers,
    double tableGrandTotal,
  ) {
    return Column(
      children: [
        // Barra Tavolo + Coperti + Preconto
        Container(
          padding: const EdgeInsets.all(10),
          color: Colors.white,
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 200,
                child: DropdownButtonFormField<String>(
                  value: widget.posConfig.tables.any((t) => t.id == _selectedTableId) ? _selectedTableId : null,
                  decoration: const InputDecoration(labelText: 'Tavolo Selezionato', isDense: true, border: OutlineInputBorder()),
                  items: widget.posConfig.tables.map((t) {
                    final r = widget.posConfig.rooms.firstWhere(
                      (rm) => rm.id == t.roomId,
                      orElse: () => DiningRoom(id: '', name: ''),
                    );
                    return DropdownMenuItem(value: t.id, child: Text('${t.name} (${r.name})'));
                  }).toList(),
                  onChanged: (v) => setState(() => _selectedTableId = v),
                ),
              ),
              // Controllo Coperti a portata di mano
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
                label: const Text('Stampa Preconto'),
              ),
              if (activeTab != null)
                OutlinedButton.icon(
                  onPressed: _closeAndClearTable,
                  icon: const Icon(Icons.check_circle_outline, color: Colors.green),
                  label: const Text('Libera Tavolo'),
                ),
            ],
          ),
        ),

        // Filtri Categorie
        SizedBox(
          height: 44,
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

        // Griglia Piatti e Bibite con Foto
        Expanded(
          flex: 3,
          child: GridView.builder(
            padding: const EdgeInsets.all(10),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 175,
              childAspectRatio: 0.92,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: products.length,
            itemBuilder: (_, i) {
              final prod = products[i];
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _addProductToTable(prod),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: prod.imageBase64.isNotEmpty
                            ? Image.memory(base64Decode(prod.imageBase64), fit: BoxFit.cover)
                            : Container(
                                color: Colors.blueGrey.shade50,
                                child: Icon(
                                  prod.department == 'bar' ? Icons.local_bar : Icons.restaurant,
                                  size: 34,
                                  color: Colors.blueGrey,
                                ),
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
            },
          ),
        ),

        // Barra Nota Rapida Immediata (stampa nota senza dover selezionare prodotti)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(
            children: [
              DropdownButton<String>(
                value: _quickNoteDept,
                items: const [
                  DropdownMenuItem(value: 'cucina', child: Text('Cucina')),
                  DropdownMenuItem(value: 'pizzeria', child: Text('Pizzeria')),
                  DropdownMenuItem(value: 'bar', child: Text('Bar')),
                ],
                onChanged: (v) => setState(() => _quickNoteDept = v ?? 'cucina'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _quickNoteCtrl,
                  decoration: const InputDecoration(
                    hintText: 'Nota libera per reparto (es. Portare posate / Via i secondi)...',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: () async {
                  if (_quickNoteCtrl.text.trim().isEmpty) return;
                  final tName = activeTab?.tableName ??
                      widget.posConfig.tables
                          .firstWhere((t) => t.id == _selectedTableId, orElse: () => RestaurantTable(id: '', roomId: '', name: 'Tavolo'))
                          .name;
                  try {
                    await EscPosService.printStandaloneNote(
                      printer: widget.getPrinterByRole(_quickNoteDept),
                      deptTitle: _quickNoteDept,
                      tableOrCustomer: tName,
                      noteText: _quickNoteCtrl.text,
                      waiterName: _activeWaiter?.name ?? '',
                    );
                    _quickNoteCtrl.clear();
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

        // Riepilogo Comanda Tavolo Corrente + Invio ai Reparti
        Container(
          height: 165,
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            border: Border(top: BorderSide(color: Colors.grey.shade300)),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Expanded(
                child: activeTab == null || activeTab.lines.isEmpty
                    ? const Center(child: Text('Tocca un piatto o un preferito per aggiungerlo al tavolo'))
                    : ListView.builder(
                        itemCount: activeTab.lines.length,
                        itemBuilder: (_, idx) {
                          final line = activeTab.lines[idx];
                          return Row(
                            children: [
                              IconButton(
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
                              Text('${line.qty}x ', style: const TextStyle(fontWeight: FontWeight.bold)),
                              Expanded(
                                child: Text(
                                  '${line.name}${line.unsentQty > 0 ? " (NUOVO: ${line.unsentQty})" : " [Inviato]"}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text('EUR ${line.total.toStringAsFixed(2)}'),
                            ],
                          );
                        },
                      ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Totale Tavolo (incl. coperti): EUR ${tableGrandTotal.toStringAsFixed(2)}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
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
              Text('TAVOLI APERTI (${openList.length})', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: openList.isEmpty
                ? const Center(
                    child: Text(
                      'Nessun tavolo con conto aperto',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    itemCount: openList.length,
                    itemBuilder: (_, i) {
                      final tab = openList[i];
                      final tot = tab.itemsTotal + (tab.covers * widget.posConfig.coverChargePrice);
                      final isSel = tab.tableId == _selectedTableId;
                      return Card(
                        color: isSel ? Theme.of(context).colorScheme.primaryContainer : null,
                        child: ListTile(
                          dense: true,
                          title: Text(tab.tableName, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text('${tab.roomName} • ${tab.covers} cop.\nEUR ${tot.toStringAsFixed(2)}'),
                          isThreeLine: true,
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
  // MODALITÀ 2: MENÙ PRANZO PERSONALIZZABILE + INVIO NOTE SENZA OBBLIGO PIATTI
  // ==========================================================================
  Widget _buildLunchMenuWorkspace() {
    final sections = ['Primi', 'Secondi', 'Bibite & Caffè'];
    double lunchTotal = 0;
    for (final entry in widget.posConfig.lunchEntries) {
      lunchTotal += (_lunchQuantities[entry.id] ?? 0) * entry.price;
    }

    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(
                width: 220,
                child: TextFormField(
                  initialValue: _lunchTable,
                  decoration: const InputDecoration(labelText: 'Tavolo / Riferimento', isDense: true, border: OutlineInputBorder()),
                  onChanged: (v) => _lunchTable = v,
                ),
              ),
              const SizedBox(width: 12),
              const Icon(Icons.people),
              const SizedBox(width: 4),
              const Text('Persone al tavolo:', style: TextStyle(fontWeight: FontWeight.bold)),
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
              const Spacer(),
              Text('Totale Menù Pranzo: EUR ${lunchTotal.toStringAsFixed(2)}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: sections.map((sec) {
                final items = widget.posConfig.lunchEntries.where((e) => e.section == sec).toList();
                return Expanded(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(sec.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                          const Divider(),
                          Expanded(
                            child: ListView.builder(
                              itemCount: items.length,
                              itemBuilder: (_, idx) {
                                final item = items[idx];
                                final q = _lunchQuantities[item.id] ?? 0;
                                return ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  subtitle: Text('EUR ${item.price.toStringAsFixed(2)}'),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: const Icon(Icons.remove_circle_outline, size: 20),
                                        onPressed: () => setState(() {
                                          if (q > 0) _lunchQuantities[item.id] = q - 1;
                                        }),
                                      ),
                                      Text('$q', style: const TextStyle(fontWeight: FontWeight.bold)),
                                      IconButton(
                                        icon: const Icon(Icons.add_circle, size: 20, color: Color(0xFF0F62FE)),
                                        onPressed: () => setState(() => _lunchQuantities[item.id] = q + 1),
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
                  controller: _lunchNoteCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Note cucina/bar (inviabili anche da sole senza cliccare piatti)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: () async {
                  final selectedItems = <OrderItem>[];
                  for (final entry in widget.posConfig.lunchEntries) {
                    final q = _lunchQuantities[entry.id] ?? 0;
                    if (q > 0) {
                      selectedItems.add(OrderItem(
                        id: entry.id,
                        name: entry.name,
                        qty: q,
                        department: entry.department,
                      ));
                    }
                  }
                  final note = _lunchNoteCtrl.text.trim();
                  if (selectedItems.isEmpty && note.isEmpty) {
                    widget.onNotify('Inserisci almeno una portata o una nota.', error: true);
                    return;
                  }

                  try {
                    if (selectedItems.isEmpty && note.isNotEmpty) {
                      await EscPosService.printStandaloneNote(
                        printer: widget.getPrinterByRole('cucina'),
                        deptTitle: 'CUCINA - MENU PRANZO',
                        tableOrCustomer: '$_lunchTable ($_lunchCovers pers.)',
                        noteText: note,
                        waiterName: _activeWaiter?.name ?? '',
                      );
                    } else {
                      final kOrder = KitchenOrder(
                        id: DateTime.now().millisecondsSinceEpoch.toString(),
                        tableOrCustomer: '$_lunchTable ($_lunchCovers pers.)',
                        generalNote: [
                          if (_activeWaiter != null) 'Cam: ${_activeWaiter!.name}',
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
                      _lunchQuantities.clear();
                      _lunchNoteCtrl.clear();
                    });
                    widget.onNotify('Comanda / Nota Menù Pranzo inviata!');
                  } catch (e) {
                    widget.onNotify('Errore stampa: $e', error: true);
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
  // MODALITÀ 3: ASPORTO RAPIDO
  // ==========================================================================
  Widget _buildTakeawayWorkspace() {
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _takeawayCustomerCtrl,
                  decoration: const InputDecoration(labelText: 'Nome Cliente Asporto', isDense: true, border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _takeawayTimeCtrl,
                  decoration: const InputDecoration(labelText: 'Ora Ritiro (es. 20:15)', isDense: true, border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _takeawayNoteCtrl,
                  decoration: const InputDecoration(labelText: 'Note Asporto', isDense: true, border: OutlineInputBorder()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ListView.builder(
              itemCount: widget.posConfig.products.length,
              itemBuilder: (_, i) {
                final prod = widget.posConfig.products[i];
                final q = _takeawayQuantities[prod.id] ?? 0;
                return Card(
                  child: ListTile(
                    title: Text(prod.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text('${prod.category} • EUR ${prod.price.toStringAsFixed(2)}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () => setState(() {
                            if (q > 0) _takeawayQuantities[prod.id] = q - 1;
                          }),
                        ),
                        Text('$q', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        IconButton(
                          icon: const Icon(Icons.add_circle, color: Color(0xFF0F62FE)),
                          onPressed: () => setState(() => _takeawayQuantities[prod.id] = q + 1),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FilledButton.icon(
                onPressed: () async {
                  final items = <OrderItem>[];
                  for (final p in widget.posConfig.products) {
                    final q = _takeawayQuantities[p.id] ?? 0;
                    if (q > 0) {
                      items.add(OrderItem(id: p.id, name: p.name, qty: q, department: p.department));
                    }
                  }
                  if (items.isEmpty) {
                    widget.onNotify('Seleziona almeno un prodotto per l\'asporto.', error: true);
                    return;
                  }
                  final cust = _takeawayCustomerCtrl.text.trim().isEmpty ? 'Cliente Asporto' : _takeawayCustomerCtrl.text.trim();
                  final kOrder = KitchenOrder(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    tableOrCustomer: 'ASPORTO: $cust',
                    pickupTime: _takeawayTimeCtrl.text.trim(),
                    isPreorder: _takeawayTimeCtrl.text.trim().isNotEmpty,
                    generalNote: _takeawayNoteCtrl.text.trim(),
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
                    widget.onOrdersUpdated([kOrder, ...widget.orders]);
                    setState(() {
                      _takeawayQuantities.clear();
                      _takeawayCustomerCtrl.clear();
                      _takeawayTimeCtrl.clear();
                      _takeawayNoteCtrl.clear();
                    });
                    widget.onNotify('Comanda Asporto inviata ai reparti!');
                  } catch (e) {
                    widget.onNotify('Errore stampa asporto: $e', error: true);
                  }
                },
                icon: const Icon(Icons.print),
                label: const Text('INVIA COMANDA ASPORTO'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
