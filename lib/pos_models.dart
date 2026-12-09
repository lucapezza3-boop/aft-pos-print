import 'dart:convert';

class WaiterUser {
  String id;
  String name;
  String pin;

  WaiterUser({
    required this.id,
    required this.name,
    required this.pin,
  });

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'pin': pin};

  factory WaiterUser.fromJson(Map<String, dynamic> j) => WaiterUser(
        id: j['id'] ?? '',
        name: j['name'] ?? 'Cameriere',
        pin: j['pin'] ?? '1111',
      );
}

class DiningRoom {
  String id;
  String name;

  DiningRoom({required this.id, required this.name});

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  factory DiningRoom.fromJson(Map<String, dynamic> j) =>
      DiningRoom(id: j['id'] ?? '', name: j['name'] ?? 'Sala');
}

class RestaurantTable {
  String id;
  String roomId;
  String name;

  RestaurantTable({
    required this.id,
    required this.roomId,
    required this.name,
  });

  Map<String, dynamic> toJson() => {'id': id, 'roomId': roomId, 'name': name};

  factory RestaurantTable.fromJson(Map<String, dynamic> j) => RestaurantTable(
        id: j['id'] ?? '',
        roomId: j['roomId'] ?? '',
        name: j['name'] ?? 'Tavolo',
      );
}

class PosProduct {
  String id;
  String name;
  String category; // 'Antipasti', 'Primi', 'Secondi', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'
  String department; // 'cucina', 'pizzeria', 'bar'
  double price;
  int vatRate;
  bool isFavorite;
  String imageBase64;

  PosProduct({
    required this.id,
    required this.name,
    this.category = 'Primi',
    this.department = 'cucina',
    this.price = 0.0,
    this.vatRate = 10,
    this.isFavorite = false,
    this.imageBase64 = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'department': department,
        'price': price,
        'vatRate': vatRate,
        'isFavorite': isFavorite,
        'imageBase64': imageBase64,
      };

  factory PosProduct.fromJson(Map<String, dynamic> j) => PosProduct(
        id: j['id'] ?? '',
        name: j['name'] ?? '',
        category: j['category'] ?? 'Primi',
        department: j['department'] ?? 'cucina',
        price: (j['price'] as num?)?.toDouble() ?? 0.0,
        vatRate: j['vatRate'] ?? 10,
        isFavorite: j['isFavorite'] ?? false,
        imageBase64: j['imageBase64'] ?? '',
      );
}

class TableOrderLine {
  String id;
  String productId;
  String name;
  double price;
  int vatRate;
  String department;
  int qty;
  int sentQty;
  String note;

  TableOrderLine({
    required this.id,
    required this.productId,
    required this.name,
    required this.price,
    this.vatRate = 10,
    this.department = 'cucina',
    this.qty = 1,
    this.sentQty = 0,
    this.note = '',
  });

  double get total => price * qty;
  int get unsentQty => (qty - sentQty).clamp(0, 999);

  Map<String, dynamic> toJson() => {
        'id': id,
        'productId': productId,
        'name': name,
        'price': price,
        'vatRate': vatRate,
        'department': department,
        'qty': qty,
        'sentQty': sentQty,
        'note': note,
      };

  factory TableOrderLine.fromJson(Map<String, dynamic> j) => TableOrderLine(
        id: j['id'] ?? '',
        productId: j['productId'] ?? '',
        name: j['name'] ?? '',
        price: (j['price'] as num?)?.toDouble() ?? 0.0,
        vatRate: j['vatRate'] ?? 10,
        department: j['department'] ?? 'cucina',
        qty: j['qty'] ?? 1,
        sentQty: j['sentQty'] ?? 0,
        note: j['note'] ?? '',
      );
}

class OpenTableTab {
  String tableId;
  String tableName;
  String roomName;
  int covers;
  String waiterName;
  DateTime openedAt;
  List<TableOrderLine> lines;

  OpenTableTab({
    required this.tableId,
    required this.tableName,
    required this.roomName,
    this.covers = 2,
    this.waiterName = '',
    required this.openedAt,
    required this.lines,
  });

  double get itemsTotal => lines.fold(0.0, (s, e) => s + e.total);

  Map<String, dynamic> toJson() => {
        'tableId': tableId,
        'tableName': tableName,
        'roomName': roomName,
        'covers': covers,
        'waiterName': waiterName,
        'openedAt': openedAt.toIso8601String(),
        'lines': lines.map((e) => e.toJson()).toList(),
      };

  factory OpenTableTab.fromJson(Map<String, dynamic> j) => OpenTableTab(
        tableId: j['tableId'] ?? '',
        tableName: j['tableName'] ?? '',
        roomName: j['roomName'] ?? '',
        covers: j['covers'] ?? 1,
        waiterName: j['waiterName'] ?? '',
        openedAt: DateTime.tryParse(j['openedAt'] ?? '') ?? DateTime.now(),
        lines: (j['lines'] as List? ?? [])
            .map((e) => TableOrderLine.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class LunchMenuEntry {
  String id;
  String section; // 'Primi', 'Secondi', 'Bibite & Caffè'
  String name;
  double price;
  String department;

  LunchMenuEntry({
    required this.id,
    required this.section,
    required this.name,
    this.price = 0.0,
    this.department = 'cucina',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'section': section,
        'name': name,
        'price': price,
        'department': department,
      };

  factory LunchMenuEntry.fromJson(Map<String, dynamic> j) => LunchMenuEntry(
        id: j['id'] ?? '',
        section: j['section'] ?? 'Primi',
        name: j['name'] ?? '',
        price: (j['price'] as num?)?.toDouble() ?? 0.0,
        department: j['department'] ?? 'cucina',
      );
}

class PosConfig {
  String restaurantName;
  String adminPin;
  double coverChargePrice;
  List<WaiterUser> waiters;
  List<DiningRoom> rooms;
  List<RestaurantTable> tables;
  List<PosProduct> products;
  List<LunchMenuEntry> lunchEntries;

  PosConfig({
    this.restaurantName = 'RISTORANTE AFT VISUAL',
    this.adminPin = '0000',
    this.coverChargePrice = 2.0,
    required this.waiters,
    required this.rooms,
    required this.tables,
    required this.products,
    required this.lunchEntries,
  });

  factory PosConfig.defaults() => PosConfig(
        restaurantName: 'RISTORANTE AFT VISUAL',
        adminPin: '0000',
        coverChargePrice: 2.0,
        waiters: [
          WaiterUser(id: 'w1', name: 'Emilio', pin: '1234'),
        ],
        rooms: [
          DiningRoom(id: 'r1', name: 'Sala Principale'),
          DiningRoom(id: 'r2', name: 'Dehors / Esterno'),
        ],
        tables: [
          RestaurantTable(id: 't1', roomId: 'r1', name: 'Tavolo 1'),
          RestaurantTable(id: 't2', roomId: 'r1', name: 'Tavolo 2'),
          RestaurantTable(id: 't3', roomId: 'r1', name: 'Tavolo 3'),
          RestaurantTable(id: 't4', roomId: 'r1', name: 'Tavolo 4'),
          RestaurantTable(id: 't5', roomId: 'r2', name: 'Esterno 1'),
          RestaurantTable(id: 't6', roomId: 'r2', name: 'Esterno 2'),
        ],
        products: [
          PosProduct(id: 'p_acq_nat', name: 'Acqua Naturale 0.75L', category: 'Bibite', department: 'bar', price: 2.50, vatRate: 10, isFavorite: true),
          PosProduct(id: 'p_acq_fri', name: 'Acqua Frizzante 0.75L', category: 'Bibite', department: 'bar', price: 2.50, vatRate: 10, isFavorite: true),
          PosProduct(id: 'p_caffe', name: 'Caffè Espresso', category: 'Caffetteria', department: 'bar', price: 1.30, vatRate: 10, isFavorite: true),
          PosProduct(id: 'p_coca', name: 'Coca-Cola 33cl', category: 'Bibite', department: 'bar', price: 3.50, vatRate: 10, isFavorite: true),
          PosProduct(id: 'p_birra', name: 'Birra Media Spina', category: 'Bibite', department: 'bar', price: 5.00, vatRate: 10, isFavorite: true),
          PosProduct(id: 'p_vino', name: 'Calice Vino Rosso', category: 'Bibite', department: 'bar', price: 4.50, vatRate: 10, isFavorite: true),
          PosProduct(id: 'p_carb', name: 'Spaghetti alla Carbonara', category: 'Primi', department: 'cucina', price: 12.00, vatRate: 10),
          PosProduct(id: 'p_pis', name: 'Pisarei e Fasò', category: 'Primi', department: 'cucina', price: 11.00, vatRate: 10),
          PosProduct(id: 'p_tagl', name: 'Tagliata di Manzo Rucola', category: 'Secondi', department: 'cucina', price: 18.00, vatRate: 10),
          PosProduct(id: 'p_marg', name: 'Pizza Margherita', category: 'Pizze', department: 'pizzeria', price: 7.50, vatRate: 10),
          PosProduct(id: 'p_diav', name: 'Pizza Diavola', category: 'Pizze', department: 'pizzeria', price: 9.00, vatRate: 10),
          PosProduct(id: 'p_tira', name: 'Tiramisù della Casa', category: 'Dolci', department: 'cucina', price: 5.50, vatRate: 10),
        ],
        lunchEntries: [
          LunchMenuEntry(id: 'l_p1', section: 'Primi', name: 'Primo 1 - Pasta al Pomodoro', price: 8.0, department: 'cucina'),
          LunchMenuEntry(id: 'l_p2', section: 'Primi', name: 'Primo 2 - Risotto del Giorno', price: 8.5, department: 'cucina'),
          LunchMenuEntry(id: 'l_p3', section: 'Primi', name: 'Primo 3 - Lasagne al Forno', price: 9.0, department: 'cucina'),
          LunchMenuEntry(id: 'l_s1', section: 'Secondi', name: 'Secondo 1 - Scaloppine al Limone', price: 10.0, department: 'cucina'),
          LunchMenuEntry(id: 'l_s2', section: 'Secondi', name: 'Secondo 2 - Petto di Pollo Griglia', price: 9.5, department: 'cucina'),
          LunchMenuEntry(id: 'l_s3', section: 'Secondi', name: 'Secondo 3 - Cotoletta e Patatine', price: 10.0, department: 'cucina'),
          LunchMenuEntry(id: 'l_b1', section: 'Bibite & Caffè', name: 'Acqua Naturale 0.5L', price: 1.5, department: 'bar'),
          LunchMenuEntry(id: 'l_b2', section: 'Bibite & Caffè', name: 'Acqua Frizzante 0.5L', price: 1.5, department: 'bar'),
          LunchMenuEntry(id: 'l_b3', section: 'Bibite & Caffè', name: 'Coca-Cola Lattina', price: 2.5, department: 'bar'),
          LunchMenuEntry(id: 'l_b4', section: 'Bibite & Caffè', name: 'Fanta / Sprite Lattina', price: 2.5, department: 'bar'),
          LunchMenuEntry(id: 'l_b5', section: 'Bibite & Caffè', name: 'Calice Vino / Birra Piccola', price: 3.0, department: 'bar'),
          LunchMenuEntry(id: 'l_b6', section: 'Bibite & Caffè', name: 'Caffè Espresso', price: 1.2, department: 'bar'),
        ],
      );

  Map<String, dynamic> toJson() => {
        'restaurantName': restaurantName,
        'adminPin': adminPin,
        'coverChargePrice': coverChargePrice,
        'waiters': waiters.map((e) => e.toJson()).toList(),
        'rooms': rooms.map((e) => e.toJson()).toList(),
        'tables': tables.map((e) => e.toJson()).toList(),
        'products': products.map((e) => e.toJson()).toList(),
        'lunchEntries': lunchEntries.map((e) => e.toJson()).toList(),
      };

  factory PosConfig.fromJson(Map<String, dynamic> j) {
    final def = PosConfig.defaults();
    return PosConfig(
      restaurantName: j['restaurantName'] ?? def.restaurantName,
      adminPin: j['adminPin'] ?? '0000',
      coverChargePrice: (j['coverChargePrice'] as num?)?.toDouble() ?? 2.0,
      waiters: (j['waiters'] as List?)
              ?.map((e) => WaiterUser.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.waiters,
      rooms: (j['rooms'] as List?)
              ?.map((e) => DiningRoom.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.rooms,
      tables: (j['tables'] as List?)
              ?.map((e) => RestaurantTable.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.tables,
      products: (j['products'] as List?)
              ?.map((e) => PosProduct.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.products,
      lunchEntries: (j['lunchEntries'] as List?)
              ?.map((e) => LunchMenuEntry.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.lunchEntries,
    );
  }

  String encode() => jsonEncode(toJson());
  factory PosConfig.decode(String s) => PosConfig.fromJson(jsonDecode(s));
}
