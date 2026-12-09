import 'dart:convert';
import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'pos_models.dart';

class PosAdminScreen extends StatefulWidget {
  final PosConfig config;
  final Function(PosConfig) onSave;

  const PosAdminScreen({
    super.key,
    required this.config,
    required this.onSave,
  });

  @override
  State<PosAdminScreen> createState() => _PosAdminScreenState();
}

class _PosAdminScreenState extends State<PosAdminScreen> with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  late TextEditingController _restNameCtrl;
  late TextEditingController _pinCtrl;
  late TextEditingController _coverCtrl;

  // Stato persistente per evitare reset durante l'inserimento
  late String _selectedRoomId;
  late String _selectedLunchDay;
  String _selectedLunchSection = 'Primi';
  final _newRoomCtrl = TextEditingController();
  final _newTableCtrl = TextEditingController();

  static const List<String> _quickSuggestions = [
    'Acqua Naturale 0.5L',
    'Acqua Naturale 0.75L',
    'Acqua Frizzante 0.5L',
    'Acqua Frizzante 0.75L',
    'Coca-Cola 33cl',
    'Coca-Cola Zero 33cl',
    'Coca-Cola Vetro',
    'Caffè Espresso',
    'Caffè Decaffeinato',
    'Caffè Macchiato',
    'Cappuccino',
    'Pasta al Pomodoro',
    'Pasta al Ragù',
    'Pasta alla Carbonara',
    'Pasta all\'Amatriciana',
    'Penne all\'Arrabbiata',
    'Pisarei e Fasò',
    'Pizza Margherita',
    'Pizza Marinara',
    'Pizza Diavola',
    'Pizza Quattro Stagioni',
    'Pizza Capricciosa',
    'Pizza Bufala',
    'Prosciutto Crudo e Melone',
    'Patatine Fritte',
    'Petto di Pollo alla Griglia',
    'Polpette al Sugo',
    'Tagliata di Manzo',
    'Tiramisù della Casa',
    'Panna Cotta',
    'Birra Media Spina',
    'Birra Piccola',
    'Calice Vino Rosso',
    'Calice Vino Bianco',
    'Fanta 33cl',
    'Sprite 33cl',
    'Tè Limone / Pesca',
  ];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 5, vsync: this);
    _restNameCtrl = TextEditingController(text: widget.config.restaurantName);
    _pinCtrl = TextEditingController(text: widget.config.adminPin);
    _coverCtrl = TextEditingController(text: widget.config.coverChargePrice.toStringAsFixed(2));
    _selectedRoomId = widget.config.rooms.isNotEmpty ? widget.config.rooms.first.id : '';
    _selectedLunchDay = (!widget.config.autoLunchDay && PosConfig.weekDays.contains(widget.config.manualLunchDay))
        ? widget.config.manualLunchDay
        : PosConfig.weekDays[(DateTime.now().weekday - 1).clamp(0, 6)];
  }

  void _commit() {
    widget.config.restaurantName = _restNameCtrl.text.trim().isEmpty
        ? 'RISTORANTE'
        : _restNameCtrl.text.trim();
    if (_pinCtrl.text.trim().length >= 4) {
      widget.config.adminPin = _pinCtrl.text.trim();
    }
    widget.config.coverChargePrice =
        double.tryParse(_coverCtrl.text.replaceAll(',', '.')) ?? 0.0;
    widget.onSave(widget.config);
    setState(() {});
  }

  String _autoDepartmentForCategory(String category) {
    switch (category) {
      case 'Caffetteria':
      case 'Bibite':
        return 'bar';
      case 'Pizze':
        return 'pizzeria';
      default:
        return 'cucina';
    }
  }

  Future<String> _pickPhotoBase64() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'heic', 'bmp'],
      withData: true,
    );
    if (res == null || res.files.isEmpty) return '';
    final bytes = res.files.first.bytes ??
        (res.files.first.path != null ? await File(res.files.first.path!).readAsBytes() : null);
    if (bytes == null) return '';
    return base64Encode(bytes);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestione Ristorante, Menu, Asporto & Staff'),
        actions: [
          FilledButton.icon(
            onPressed: () {
              _commit();
              Navigator.pop(context);
            },
            icon: const Icon(Icons.check),
            label: const Text('Salva e Chiudi'),
          ),
          const SizedBox(width: 12),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          isScrollable: true,
          tabs: const [
            Tab(icon: Icon(Icons.store), text: 'Locale & PIN'),
            Tab(icon: Icon(Icons.table_bar), text: 'Sale & Tavoli'),
            Tab(icon: Icon(Icons.restaurant_menu), text: 'Menu Ristorante'),
            Tab(icon: Icon(Icons.takeout_dining), text: 'Listino Asporto'),
            Tab(icon: Icon(Icons.calendar_month), text: 'Menu Pranzo & Camerieri'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildGeneralTab(),
          _buildRoomsTablesTab(),
          _buildProductsTab(isTakeaway: false),
          _buildProductsTab(isTakeaway: true),
          _buildLunchAndWaitersTab(),
        ],
      ),
    );
  }

  Widget _buildGeneralTab() {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Impostazioni Generali Ristorante & Sicurezza',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 14),
                TextField(
                  controller: _restNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nome Ristorante (mostrato in alto e nei preconti)',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => _commit(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _coverCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Prezzo Coperto a persona (EUR)',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => _commit(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pinCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Codice PIN Admin',
                    helperText: 'Minimo 4 cifre. Default: 0000',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => _commit(),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Sezioni Visibili nell\'App & Protezione Password',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                const Text('Di default è attiva solo la sezione Comande. Puoi abilitare le altre sezioni qui:',
                    style: TextStyle(fontSize: 12, color: Colors.blueGrey)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostra sezione Scontrini'),
                  value: widget.config.showReceiptsTab,
                  onChanged: (v) {
                    widget.config.showReceiptsTab = v;
                    _commit();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostra sezione Etichette'),
                  value: widget.config.showLabelsTab,
                  onChanged: (v) {
                    widget.config.showLabelsTab = v;
                    _commit();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostra sezione Stampanti & Rete'),
                  value: widget.config.showSettingsTab,
                  onChanged: (v) {
                    widget.config.showSettingsTab = v;
                    _commit();
                  },
                ),
                const Divider(),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Proteggi le sezioni extra con PIN Admin'),
                  subtitle: const Text('Se disattivato, Scontrini/Etichette/Rete si aprono senza password'),
                  value: widget.config.requirePinForExtraTabs,
                  onChanged: (v) {
                    widget.config.requirePinForExtraTabs = v;
                    _commit();
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Personalizzazione Schermata Principale Comande',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostra colonna Preferiti / Rapidi'),
                  value: widget.config.showFavoritesPanel,
                  onChanged: (v) {
                    widget.config.showFavoritesPanel = v;
                    _commit();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostra colonna Conti / Tavoli Aperti'),
                  value: widget.config.showOpenTablesPanel,
                  onChanged: (v) {
                    widget.config.showOpenTablesPanel = v;
                    _commit();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostra barra Nota Rapida diretta in reparto'),
                  value: widget.config.showQuickNoteBar,
                  onChanged: (v) {
                    widget.config.showQuickNoteBar = v;
                    _commit();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Inverti posizione colonne laterali (Conti Aperti a sinistra / Preferiti a destra)'),
                  value: widget.config.swapSidePanels,
                  onChanged: (v) {
                    widget.config.swapSidePanels = v;
                    _commit();
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRoomsTablesTab() {
    if (!widget.config.rooms.any((r) => r.id == _selectedRoomId) && widget.config.rooms.isNotEmpty) {
      _selectedRoomId = widget.config.rooms.first.id;
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Sale', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _newRoomCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nome nuova sala (es. Terrazza, Privè)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () {
                        if (_newRoomCtrl.text.trim().isEmpty) return;
                        final r = DiningRoom(
                          id: 'r_${DateTime.now().millisecondsSinceEpoch}',
                          name: _newRoomCtrl.text.trim(),
                        );
                        widget.config.rooms.add(r);
                        _selectedRoomId = r.id;
                        _newRoomCtrl.clear();
                        _commit();
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Aggiungi Sala'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: widget.config.rooms.map((r) {
                    return Chip(
                      label: Text(r.name),
                      onDeleted: widget.config.rooms.length > 1
                          ? () {
                              widget.config.rooms.removeWhere((x) => x.id == r.id);
                              widget.config.tables.removeWhere((t) => t.roomId == r.id);
                              if (_selectedRoomId == r.id && widget.config.rooms.isNotEmpty) {
                                _selectedRoomId = widget.config.rooms.first.id;
                              }
                              _commit();
                            }
                          : null,
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Tavoli (la sala selezionata resta memorizzata per aggiunte rapide)',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    DropdownButton<String>(
                      value: widget.config.rooms.any((r) => r.id == _selectedRoomId) ? _selectedRoomId : null,
                      items: widget.config.rooms
                          .map((r) => DropdownMenuItem(value: r.id, child: Text(r.name)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _selectedRoomId = v);
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _newTableCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nome/Numero Tavolo (es. Esterno 3)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onSubmitted: (_) => _addTableKeepingRoom(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _addTableKeepingRoom,
                      icon: const Icon(Icons.add),
                      label: const Text('Aggiungi Tavolo'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ...widget.config.rooms.map((room) {
                  final rTables = widget.config.tables.where((t) => t.roomId == room.id).toList();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(room.name, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey)),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: rTables
                            .map((t) => InputChip(
                                  avatar: const Icon(Icons.table_restaurant, size: 16),
                                  label: Text(t.name),
                                  onDeleted: () {
                                    widget.config.tables.removeWhere((x) => x.id == t.id);
                                    _commit();
                                  },
                                ))
                            .toList(),
                      ),
                    ],
                  );
                }),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _addTableKeepingRoom() {
    if (_newTableCtrl.text.trim().isEmpty || _selectedRoomId.isEmpty) return;
    widget.config.tables.add(RestaurantTable(
      id: 't_${DateTime.now().millisecondsSinceEpoch}',
      roomId: _selectedRoomId,
      name: _newTableCtrl.text.trim(),
    ));
    _newTableCtrl.clear();
    _commit();
  }

  void _openProductDialog({PosProduct? existing, required bool isTakeaway}) {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final priceCtrl = TextEditingController(text: existing != null ? existing.price.toStringAsFixed(2) : '');
    String cat = existing?.category ?? 'Primi';
    String dept = existing?.department ?? _autoDepartmentForCategory(cat);
    int vat = existing?.vatRate ?? 10;
    bool fav = existing?.isFavorite ?? false;
    String imgB64 = existing?.imageBase64 ?? '';
    bool dragging = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final query = nameCtrl.text.trim().toLowerCase();
          final matches = query.isEmpty
              ? <String>[]
              : _quickSuggestions
                  .where((s) => s.toLowerCase().startsWith(query) || s.toLowerCase().contains(query))
                  .take(5)
                  .toList();

          return AlertDialog(
            title: Text(existing == null
                ? (isTakeaway ? 'Nuovo Prodotto Asporto' : 'Nuovo Piatto / Bibita (copiato anche su Asporto)')
                : 'Modifica Prodotto'),
            content: SizedBox(
              width: 450,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Area Foto con Clic + Drag & Drop
                    DropTarget(
                      onDragEntered: (_) => setDlg(() => dragging = true),
                      onDragExited: (_) => setDlg(() => dragging = false),
                      onDragDone: (details) async {
                        setDlg(() => dragging = false);
                        if (details.files.isNotEmpty) {
                          final bytes = await details.files.first.readAsBytes();
                          setDlg(() => imgB64 = base64Encode(bytes));
                        }
                      },
                      child: InkWell(
                        onTap: () async {
                          final b64 = await _pickPhotoBase64();
                          if (b64.isNotEmpty) setDlg(() => imgB64 = b64);
                        },
                        child: Container(
                          height: 120,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: dragging ? Colors.blue.shade50 : Colors.grey.shade200,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: dragging ? const Color(0xFF0F62FE) : Colors.grey.shade400,
                              width: dragging ? 2 : 1,
                            ),
                          ),
                          child: imgB64.isNotEmpty
                              ? Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: Image.memory(base64Decode(imgB64), fit: BoxFit.cover),
                                    ),
                                    Positioned(
                                      top: 6,
                                      right: 6,
                                      child: CircleAvatar(
                                        backgroundColor: Colors.black54,
                                        radius: 16,
                                        child: IconButton(
                                          padding: EdgeInsets.zero,
                                          icon: const Icon(Icons.close, color: Colors.white, size: 16),
                                          onPressed: () => setDlg(() => imgB64 = ''),
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : const Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.add_a_photo, size: 32, color: Colors.blueGrey),
                                    SizedBox(height: 4),
                                    Text('Clicca qui o trascina una foto piatto/bibita',
                                        style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nome Prodotto (scrivi es. "p" o "coc" per suggerimenti)',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setDlg(() {}),
                    ),
                    if (matches.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: matches
                            .map((s) => ActionChip(
                                  avatar: const Icon(Icons.bolt, size: 14),
                                  label: Text(s, style: const TextStyle(fontSize: 12)),
                                  onPressed: () {
                                    nameCtrl.text = s;
                                    if (s.toLowerCase().startsWith('pizza')) {
                                      cat = 'Pizze';
                                      dept = 'pizzeria';
                                    } else if (s.toLowerCase().contains('caffè') || s.toLowerCase().contains('cappuccino')) {
                                      cat = 'Caffetteria';
                                      dept = 'bar';
                                    } else if (s.toLowerCase().contains('acqua') ||
                                        s.toLowerCase().contains('coca') ||
                                        s.toLowerCase().contains('birra') ||
                                        s.toLowerCase().contains('vino') ||
                                        s.toLowerCase().contains('fanta') ||
                                        s.toLowerCase().contains('sprite') ||
                                        s.toLowerCase().contains('tè')) {
                                      cat = 'Bibite';
                                      dept = 'bar';
                                    } else if (s.toLowerCase().contains('pasta') ||
                                        s.toLowerCase().contains('penne') ||
                                        s.toLowerCase().contains('pisarei')) {
                                      cat = 'Primi';
                                      dept = 'cucina';
                                    }
                                    setDlg(() {});
                                  },
                                ))
                            .toList(),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: priceCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Prezzo (EUR)', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        DropdownButton<int>(
                          value: vat,
                          items: const [
                            DropdownMenuItem(value: 4, child: Text('IVA 4%')),
                            DropdownMenuItem(value: 5, child: Text('IVA 5%')),
                            DropdownMenuItem(value: 10, child: Text('IVA 10%')),
                            DropdownMenuItem(value: 22, child: Text('IVA 22%')),
                          ],
                          onChanged: (v) => setDlg(() => vat = v ?? 10),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: cat,
                            decoration: const InputDecoration(labelText: 'Categoria', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'Antipasti', child: Text('Antipasti')),
                              DropdownMenuItem(value: 'Primi', child: Text('Primi')),
                              DropdownMenuItem(value: 'Secondi', child: Text('Secondi')),
                              DropdownMenuItem(value: 'Contorni', child: Text('Contorni')),
                              DropdownMenuItem(value: 'Pizze', child: Text('Pizze')),
                              DropdownMenuItem(value: 'Dolci', child: Text('Dolci')),
                              DropdownMenuItem(value: 'Bibite', child: Text('Bibite')),
                              DropdownMenuItem(value: 'Caffetteria', child: Text('Caffetteria')),
                            ],
                            onChanged: (v) {
                              final newCat = v ?? 'Primi';
                              setDlg(() {
                                cat = newCat;
                                // Cambio automatico reparto in base alla categoria (modificabile sotto)
                                dept = _autoDepartmentForCategory(newCat);
                              });
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: dept,
                            decoration: const InputDecoration(labelText: 'Stampante Reparto', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'cucina', child: Text('Cucina')),
                              DropdownMenuItem(value: 'pizzeria', child: Text('Pizzeria')),
                              DropdownMenuItem(value: 'bar', child: Text('Bar / Bibite')),
                            ],
                            onChanged: (v) => setDlg(() => dept = v ?? 'cucina'),
                          ),
                        ),
                      ],
                    ),
                    if (!isTakeaway)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Mostra nella colonna Preferiti a sinistra'),
                        value: fav,
                        onChanged: (v) => setDlg(() => fav = v),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
              FilledButton(
                onPressed: () {
                  if (nameCtrl.text.trim().isEmpty) return;
                  final price = double.tryParse(priceCtrl.text.replaceAll(',', '.')) ?? 0.0;
                  final targetList = isTakeaway ? widget.config.takeawayProducts : widget.config.products;

                  if (existing == null) {
                    final created = PosProduct(
                      id: 'prod_${DateTime.now().millisecondsSinceEpoch}',
                      name: nameCtrl.text.trim(),
                      category: cat,
                      department: dept,
                      price: price,
                      vatRate: vat,
                      isFavorite: fav,
                      imageBase64: imgB64,
                    );
                    targetList.add(created);
                    // Se aggiunto nel Menu Ristorante, crea automaticamente una copia modificabile su Asporto
                    if (!isTakeaway) {
                      widget.config.takeawayProducts.add(
                        created.copyWith(id: 'ta_${created.id}', isFavorite: false),
                      );
                    }
                  } else {
                    existing.name = nameCtrl.text.trim();
                    existing.category = cat;
                    existing.department = dept;
                    existing.price = price;
                    existing.vatRate = vat;
                    existing.isFavorite = fav;
                    existing.imageBase64 = imgB64;
                  }
                  _commit();
                  Navigator.pop(ctx);
                },
                child: const Text('Salva'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildProductsTab({required bool isTakeaway}) {
    final list = isTakeaway ? widget.config.takeawayProducts : widget.config.products;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openProductDialog(isTakeaway: isTakeaway),
        icon: const Icon(Icons.add),
        label: Text(isTakeaway ? 'Aggiungi Prodotto Asporto' : 'Nuovo Piatto / Bibita'),
      ),
      body: Column(
        children: [
          if (isTakeaway)
            Container(
              width: double.infinity,
              color: Colors.amber.withValues(alpha: 0.15),
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, size: 18),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Listino Asporto indipendente: i prodotti aggiunti al Menu Ristorante vengono copiati qui in automatico, ma puoi modificare prezzi, nomi o eliminare voci solo per l\'asporto.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      widget.config.takeawayProducts = widget.config.products
                          .map((p) => p.copyWith(id: 'ta_${p.id}_${DateTime.now().microsecondsSinceEpoch}'))
                          .toList();
                      _commit();
                    },
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Ricopia da Menu Ristorante'),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
              itemCount: list.length,
              itemBuilder: (_, i) {
                final p = list[i];
                return Card(
                  child: ListTile(
                    leading: p.imageBase64.isNotEmpty
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.memory(base64Decode(p.imageBase64), width: 48, height: 48, fit: BoxFit.cover),
                          )
                        : CircleAvatar(child: Text(p.name.isNotEmpty ? p.name[0] : '?')),
                    title: Row(
                      children: [
                        Text(p.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                        if (!isTakeaway && p.isFavorite) ...[
                          const SizedBox(width: 6),
                          const Icon(Icons.star, size: 16, color: Colors.amber),
                        ],
                      ],
                    ),
                    subtitle: Text('${p.category} | Reparto: ${p.department.toUpperCase()} | IVA ${p.vatRate}%'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('EUR ${p.price.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                        IconButton(
                          icon: const Icon(Icons.edit),
                          onPressed: () => _openProductDialog(existing: p, isTakeaway: isTakeaway),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () {
                            list.removeAt(i);
                            _commit();
                          },
                        ),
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

  Widget _buildLunchAndWaitersTab() {
    final wNameCtrl = TextEditingController();
    final wPinCtrl = TextEditingController();
    final fNameCtrl = TextEditingController();
    final fPriceCtrl = TextEditingController(text: '15.00');
    final lNameCtrl = TextEditingController();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 1. Formule Menù Pranzo a Prezzo Fisso
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Formule Menù Pranzo a Prezzo Fisso (es. Completo 15€, Solo Primo 10€)',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: fNameCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nome Formula (es. Primo + Acqua + Caffè)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: fPriceCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Prezzo Fisso €', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () {
                        if (fNameCtrl.text.trim().isEmpty) return;
                        widget.config.lunchFormulas.add(LunchFormula(
                          id: 'lf_${DateTime.now().millisecondsSinceEpoch}',
                          name: fNameCtrl.text.trim(),
                          price: double.tryParse(fPriceCtrl.text.replaceAll(',', '.')) ?? 12.0,
                        ));
                        fNameCtrl.clear();
                        _commit();
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Aggiungi'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...widget.config.lunchFormulas.map((f) => ListTile(
                      dense: true,
                      leading: const Icon(Icons.local_offer, color: Color(0xFF0F62FE)),
                      title: Text(f.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('EUR ${f.price.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                          IconButton(
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () {
                              final editName = TextEditingController(text: f.name);
                              final editPrice = TextEditingController(text: f.price.toStringAsFixed(2));
                              showDialog(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Modifica Formula Menù Pranzo'),
                                  content: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TextField(controller: editName, decoration: const InputDecoration(labelText: 'Nome Formula')),
                                      const SizedBox(height: 8),
                                      TextField(controller: editPrice, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Prezzo Fisso EUR')),
                                    ],
                                  ),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
                                    FilledButton(
                                      onPressed: () {
                                        f.name = editName.text.trim();
                                        f.price = double.tryParse(editPrice.text.replaceAll(',', '.')) ?? f.price;
                                        _commit();
                                        Navigator.pop(ctx);
                                      },
                                      child: const Text('Salva'),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete, color: Colors.red, size: 18),
                            onPressed: () {
                              widget.config.lunchFormulas.removeWhere((x) => x.id == f.id);
                              _commit();
                            },
                          ),
                        ],
                      ),
                    )),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // 2. Pianificazione Settimanale Menù Pranzo (Lunedì - Domenica)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Menù Pranzo Settimanale (impostato dal proprietario)',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Cambio automatico giorno dalla data di sistema'),
                  subtitle: Text(widget.config.autoLunchDay
                      ? 'Attivo: il Menù Pranzo cambia da solo in base al giorno della settimana'
                      : 'Disattivato: in sala rimane attivo fisso il giorno selezionato qui sotto'),
                  value: widget.config.autoLunchDay,
                  onChanged: (v) {
                    widget.config.autoLunchDay = v;
                    _commit();
                  },
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: PosConfig.weekDays
                      .map((d) => ChoiceChip(
                            label: Text(d),
                            selected: _selectedLunchDay == d,
                            onSelected: (_) {
                              setState(() => _selectedLunchDay = d);
                              widget.config.manualLunchDay = d;
                              _commit();
                            },
                          ))
                      .toList(),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    DropdownButton<String>(
                      value: _selectedLunchSection,
                      items: const [
                        DropdownMenuItem(value: 'Primi', child: Text('Primi')),
                        DropdownMenuItem(value: 'Secondi', child: Text('Secondi')),
                        DropdownMenuItem(value: 'Contorni', child: Text('Contorni')),
                        DropdownMenuItem(value: 'Bibite & Caffè', child: Text('Bibite & Caffè')),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _selectedLunchSection = v);
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: lNameCtrl,
                        decoration: InputDecoration(
                          labelText: 'Aggiungi portata per $_selectedLunchDay',
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () {
                        if (lNameCtrl.text.trim().isEmpty) return;
                        final dept = _selectedLunchSection == 'Bibite & Caffè' ? 'bar' : 'cucina';
                        widget.config.lunchEntries.add(LunchMenuEntry(
                          id: 'l_${DateTime.now().millisecondsSinceEpoch}',
                          dayOfWeek: _selectedLunchDay,
                          section: _selectedLunchSection,
                          name: lNameCtrl.text.trim(),
                          department: dept,
                        ));
                        lNameCtrl.clear();
                        _commit();
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Aggiungi'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ...widget.config.lunchEntries
                    .where((e) => e.dayOfWeek == _selectedLunchDay)
                    .map((entry) => ListTile(
                          dense: true,
                          title: Text(entry.name),
                          subtitle: Text(entry.section),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete, color: Colors.red, size: 18),
                            onPressed: () {
                              widget.config.lunchEntries.removeWhere((x) => x.id == entry.id);
                              _commit();
                            },
                          ),
                        )),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // 3. Gestione Camerieri
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Camerieri (Nome e Password/PIN individuale)',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: wNameCtrl,
                        decoration: const InputDecoration(labelText: 'Nome Cameriere', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: wPinCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Password/PIN', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () {
                        if (wNameCtrl.text.trim().isEmpty || wPinCtrl.text.trim().isEmpty) return;
                        widget.config.waiters.add(WaiterUser(
                          id: 'w_${DateTime.now().millisecondsSinceEpoch}',
                          name: wNameCtrl.text.trim(),
                          pin: wPinCtrl.text.trim(),
                        ));
                        wNameCtrl.clear();
                        wPinCtrl.clear();
                        _commit();
                      },
                      icon: const Icon(Icons.person_add),
                      label: const Text('Aggiungi'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ...widget.config.waiters.map((w) => ListTile(
                      dense: true,
                      leading: const Icon(Icons.badge),
                      title: Text(w.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: Text('Password/PIN: ${w.pin}'),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete, color: Colors.red),
                        onPressed: () {
                          widget.config.waiters.removeWhere((x) => x.id == w.id);
                          _commit();
                        },
                      ),
                    )),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
