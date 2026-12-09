import 'dart:convert';
import 'dart:io';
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

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 4, vsync: this);
    _restNameCtrl = TextEditingController(text: widget.config.restaurantName);
    _pinCtrl = TextEditingController(text: widget.config.adminPin);
    _coverCtrl = TextEditingController(text: widget.config.coverChargePrice.toStringAsFixed(2));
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

  Future<String> _pickPhotoBase64() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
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
        title: const Text('Configurazione Ristorante, Menu & Staff'),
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
          tabs: const [
            Tab(icon: Icon(Icons.store), text: 'Locale & PIN'),
            Tab(icon: Icon(Icons.table_bar), text: 'Sale & Tavoli'),
            Tab(icon: Icon(Icons.fastfood), text: 'Piatti, Bibite & IVA'),
            Tab(icon: Icon(Icons.badge), text: 'Menu Pranzo & Camerieri'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildGeneralTab(),
          _buildRoomsTablesTab(),
          _buildProductsTab(),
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
                    labelText: 'Codice PIN Admin (blocca Scontrini, Etichette, Rete e Gestione)',
                    helperText: 'Minimo 4 cifre. Default: 0000',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => _commit(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRoomsTablesTab() {
    final newRoomCtrl = TextEditingController();
    final newTableCtrl = TextEditingController();
    String selectedRoomId = widget.config.rooms.isNotEmpty ? widget.config.rooms.first.id : '';

    return StatefulBuilder(
      builder: (ctx, setLocal) => ListView(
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
                          controller: newRoomCtrl,
                          decoration: const InputDecoration(labelText: 'Nome nuova sala', isDense: true, border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () {
                          if (newRoomCtrl.text.trim().isEmpty) return;
                          final r = DiningRoom(
                            id: 'r_${DateTime.now().millisecondsSinceEpoch}',
                            name: newRoomCtrl.text.trim(),
                          );
                          widget.config.rooms.add(r);
                          selectedRoomId = r.id;
                          newRoomCtrl.clear();
                          _commit();
                          setLocal(() {});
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
                                if (widget.config.rooms.isNotEmpty) {
                                  selectedRoomId = widget.config.rooms.first.id;
                                }
                                _commit();
                                setLocal(() {});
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
                  const Text('Tavoli', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      DropdownButton<String>(
                        value: widget.config.rooms.any((r) => r.id == selectedRoomId) ? selectedRoomId : null,
                        items: widget.config.rooms
                            .map((r) => DropdownMenuItem(value: r.id, child: Text(r.name)))
                            .toList(),
                        onChanged: (v) => setLocal(() => selectedRoomId = v ?? ''),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: newTableCtrl,
                          decoration: const InputDecoration(labelText: 'Nome/Numero Tavolo (es. Tavolo 5)', isDense: true, border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () {
                          if (newTableCtrl.text.trim().isEmpty || selectedRoomId.isEmpty) return;
                          widget.config.tables.add(RestaurantTable(
                            id: 't_${DateTime.now().millisecondsSinceEpoch}',
                            roomId: selectedRoomId,
                            name: newTableCtrl.text.trim(),
                          ));
                          newTableCtrl.clear();
                          _commit();
                          setLocal(() {});
                        },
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
                          children: rTables.map((t) => InputChip(
                                avatar: const Icon(Icons.table_restaurant, size: 16),
                                label: Text(t.name),
                                onDeleted: () {
                                  widget.config.tables.removeWhere((x) => x.id == t.id);
                                  _commit();
                                  setLocal(() {});
                                },
                              )).toList(),
                        ),
                      ],
                    );
                  }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _openProductDialog([PosProduct? existing]) {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final priceCtrl = TextEditingController(text: existing != null ? existing.price.toStringAsFixed(2) : '');
    String cat = existing?.category ?? 'Primi';
    String dept = existing?.department ?? 'cucina';
    int vat = existing?.vatRate ?? 10;
    bool fav = existing?.isFavorite ?? false;
    String imgB64 = existing?.imageBase64 ?? '';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(existing == null ? 'Nuovo Piatto / Bibita' : 'Modifica Prodotto'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: () async {
                      final b64 = await _pickPhotoBase64();
                      if (b64.isNotEmpty) setDlg(() => imgB64 = b64);
                    },
                    child: Container(
                      height: 110,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.grey.shade400),
                      ),
                      child: imgB64.isNotEmpty
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.memory(base64Decode(imgB64), fit: BoxFit.cover),
                            )
                          : const Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.add_a_photo, size: 32, color: Colors.blueGrey),
                                SizedBox(height: 4),
                                Text('Tocca per aggiungere foto piatto/bibita'),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'Nome Prodotto', border: OutlineInputBorder()),
                  ),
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
                            DropdownMenuItem(value: 'Pizze', child: Text('Pizze')),
                            DropdownMenuItem(value: 'Dolci', child: Text('Dolci')),
                            DropdownMenuItem(value: 'Bibite', child: Text('Bibite')),
                            DropdownMenuItem(value: 'Caffetteria', child: Text('Caffetteria')),
                          ],
                          onChanged: (v) => setDlg(() => cat = v ?? 'Primi'),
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
                if (existing == null) {
                  widget.config.products.add(PosProduct(
                    id: 'prod_${DateTime.now().millisecondsSinceEpoch}',
                    name: nameCtrl.text.trim(),
                    category: cat,
                    department: dept,
                    price: price,
                    vatRate: vat,
                    isFavorite: fav,
                    imageBase64: imgB64,
                  ));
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
        ),
      ),
    );
  }

  Widget _buildProductsTab() {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openProductDialog(),
        icon: const Icon(Icons.add),
        label: const Text('Nuovo Piatto / Bibita'),
      ),
      body: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 80),
        itemCount: widget.config.products.length,
        itemBuilder: (_, i) {
          final p = widget.config.products[i];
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
                  if (p.isFavorite) ...[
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
                  IconButton(icon: const Icon(Icons.edit), onPressed: () => _openProductDialog(p)),
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: () {
                      widget.config.products.removeAt(i);
                      _commit();
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLunchAndWaitersTab() {
    final wNameCtrl = TextEditingController();
    final wPinCtrl = TextEditingController();
    final lNameCtrl = TextEditingController();
    final lPriceCtrl = TextEditingController(text: '8.00');
    String lSection = 'Primi';

    return StatefulBuilder(
      builder: (ctx, setLocal) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Gestione Camerieri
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
                          setLocal(() {});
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
                            setLocal(() {});
                          },
                        ),
                      )),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Gestione Voci Menù Pranzo
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Voci Menù Pranzo Personalizzabili (Primi, Secondi, Bibite & Caffè)',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      DropdownButton<String>(
                        value: lSection,
                        items: const [
                          DropdownMenuItem(value: 'Primi', child: Text('Primi')),
                          DropdownMenuItem(value: 'Secondi', child: Text('Secondi')),
                          DropdownMenuItem(value: 'Bibite & Caffè', child: Text('Bibite & Caffè')),
                        ],
                        onChanged: (v) => setLocal(() => lSection = v ?? 'Primi'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: lNameCtrl,
                          decoration: const InputDecoration(labelText: 'Nome portata / bibita', isDense: true, border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 90,
                        child: TextField(
                          controller: lPriceCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Prezzo', isDense: true, border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () {
                          if (lNameCtrl.text.trim().isEmpty) return;
                          final dept = lSection == 'Bibite & Caffè' ? 'bar' : 'cucina';
                          widget.config.lunchEntries.add(LunchMenuEntry(
                            id: 'l_${DateTime.now().millisecondsSinceEpoch}',
                            section: lSection,
                            name: lNameCtrl.text.trim(),
                            price: double.tryParse(lPriceCtrl.text.replaceAll(',', '.')) ?? 0.0,
                            department: dept,
                          ));
                          lNameCtrl.clear();
                          _commit();
                          setLocal(() {});
                        },
                        icon: const Icon(Icons.add),
                        label: const Text('Aggiungi'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ...widget.config.lunchEntries.map((entry) => ListTile(
                        dense: true,
                        title: Text(entry.name),
                        subtitle: Text('${entry.section} | EUR ${entry.price.toStringAsFixed(2)}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () {
                            widget.config.lunchEntries.removeWhere((x) => x.id == entry.id);
                            _commit();
                            setLocal(() {});
                          },
                        ),
                      )),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
