import 'dart:convert';

class WaiterUser {
  String id;
  String name;
  String pin;

  WaiterUser({required this.id, required this.name, required this.pin});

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

  RestaurantTable({required this.id, required this.roomId, required this.name});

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
  String category; // 'Antipasti', 'Primi', 'Secondi', 'Contorni', 'Pizze', 'Dolci', 'Bibite', 'Caffetteria'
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

  PosProduct copyWith({
    String? id,
    String? name,
    String? category,
    String? department,
    double? price,
    int? vatRate,
    bool? isFavorite,
    String? imageBase64,
  }) =>
      PosProduct(
        id: id ?? this.id,
        name: name ?? this.name,
        category: category ?? this.category,
        department: department ?? this.department,
        price: price ?? this.price,
        vatRate: vatRate ?? this.vatRate,
        isFavorite: isFavorite ?? this.isFavorite,
        imageBase64: imageBase64 ?? this.imageBase64,
      );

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
  int course;
  int qty;
  int sentQty;   // Pezzi effettivamente stampati nei reparti
  int silentQty; // Pezzi registrati con "Invia senza stampare" (mai stampati)
  String note;

  TableOrderLine({
    required this.id,
    required this.productId,
    required this.name,
    required this.price,
    this.vatRate = 10,
    this.department = 'cucina',
    this.course = 1,
    this.qty = 1,
    this.sentQty = 0,
    this.silentQty = 0,
    this.note = '',
  });

  double get total => price * qty;

  /// Pezzi mai stampati su carta (include sia le aggiunte nuove sia i pezzi "senza stampa")
  int get unprintedQty => (qty - sentQty).clamp(0, 999);

  /// Pezzi appena aggiunti (né stampati né registrati silenziosamente)
  int get brandNewQty => (qty - sentQty - silentQty).clamp(0, 999);

  /// Compatibilità: pezzi non ancora stampati
  int get unsentQty => unprintedQty;

  Map<String, dynamic> toJson() => {
        'id': id,
        'productId': productId,
        'name': name,
        'price': price,
        'vatRate': vatRate,
        'department': department,
        'course': course,
        'qty': qty,
        'sentQty': sentQty,
        'silentQty': silentQty,
        'note': note,
      };

  factory TableOrderLine.fromJson(Map<String, dynamic> j) => TableOrderLine(
        id: j['id'] ?? '',
        productId: j['productId'] ?? '',
        name: j['name'] ?? '',
        price: (j['price'] as num?)?.toDouble() ?? 0.0,
        vatRate: j['vatRate'] ?? 10,
        department: j['department'] ?? 'cucina',
        course: j['course'] ?? 1,
        qty: j['qty'] ?? 1,
        sentQty: j['sentQty'] ?? 0,
        silentQty: j['silentQty'] ?? ((j['silentRegistered'] == true) ? (j['qty'] ?? 1) : 0),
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

class LunchFormula {
  String id;
  String name;
  double price;
  String description;

  LunchFormula({
    required this.id,
    required this.name,
    required this.price,
    this.description = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'price': price,
        'description': description,
      };

  factory LunchFormula.fromJson(Map<String, dynamic> j) => LunchFormula(
        id: j['id'] ?? '',
        name: j['name'] ?? 'Menù Fisso',
        price: (j['price'] as num?)?.toDouble() ?? 12.0,
        description: j['description'] ?? '',
      );
}

class LunchMenuEntry {
  String id;
  String dayOfWeek; // 'Lunedì', 'Martedì', 'Mercoledì', 'Giovedì', 'Venerdì', 'Sabato', 'Domenica'
  String section; // 'Primi', 'Secondi', 'Contorni', 'Bibite & Caffè'
  String name;
  String department;

  LunchMenuEntry({
    required this.id,
    this.dayOfWeek = 'Lunedì',
    required this.section,
    required this.name,
    this.department = 'cucina',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'dayOfWeek': dayOfWeek,
        'section': section,
        'name': name,
        'department': department,
      };

  factory LunchMenuEntry.fromJson(Map<String, dynamic> j) => LunchMenuEntry(
        id: j['id'] ?? '',
        dayOfWeek: j['dayOfWeek'] ?? 'Lunedì',
        section: j['section'] ?? 'Primi',
        name: j['name'] ?? '',
        department: j['department'] ?? 'cucina',
      );
}

class TakeawayTab {
  String id;
  String customerName;
  String pickupTime;
  String waiterName;
  DateTime openedAt;
  List<TableOrderLine> lines;

  TakeawayTab({
    required this.id,
    required this.customerName,
    this.pickupTime = "",
    this.waiterName = "",
    required this.openedAt,
    required this.lines,
  });

  double get total => lines.fold(0.0, (s, e) => s + e.total);

  Map<String, dynamic> toJson() => {
        "id": id,
        "customerName": customerName,
        "pickupTime": pickupTime,
        "waiterName": waiterName,
        "openedAt": openedAt.toIso8601String(),
        "lines": lines.map((e) => e.toJson()).toList(),
      };

  factory TakeawayTab.fromJson(Map<String, dynamic> j) => TakeawayTab(
        id: j["id"] ?? "",
        customerName: j["customerName"] ?? "Cliente Asporto",
        pickupTime: j["pickupTime"] ?? "",
        waiterName: j["waiterName"] ?? "",
        openedAt: DateTime.tryParse(j["openedAt"] ?? "") ?? DateTime.now(),
        lines: (j["lines"] as List? ?? [])
            .map((e) => TableOrderLine.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class OpenLunchTableTab {
  String tableId;
  String tableName;
  String roomName;
  int covers;
  Map<String, int> formulaCounts;
  List<TableOrderLine> lines;
  Set<int> sentCourses;

  OpenLunchTableTab({
    required this.tableId,
    required this.tableName,
    required this.roomName,
    this.covers = 2,
    Map<String, int>? formulaCounts,
    List<TableOrderLine>? lines,
    Set<int>? sentCourses,
  })  : formulaCounts = formulaCounts ?? {},
        lines = lines ?? [],
        sentCourses = sentCourses ?? {};

  double totalWithFormulas(List<LunchFormula> formulas) {
    double tot = 0.0;
    for (final f in formulas) {
      tot += (formulaCounts[f.id] ?? 0) * f.price;
    }
    return tot;
  }

  Map<String, dynamic> toJson() => {
        'tableId': tableId,
        'tableName': tableName,
        'roomName': roomName,
        'covers': covers,
        'formulaCounts': formulaCounts,
        'lines': lines.map((e) => e.toJson()).toList(),
        'sentCourses': sentCourses.toList(),
      };

  factory OpenLunchTableTab.fromJson(Map<String, dynamic> j) => OpenLunchTableTab(
        tableId: j['tableId'] ?? '',
        tableName: j['tableName'] ?? '',
        roomName: j['roomName'] ?? '',
        covers: j['covers'] ?? 2,
        formulaCounts: Map<String, int>.from(j['formulaCounts'] ?? {}),
        lines: (j['lines'] as List? ?? [])
            .map((e) => TableOrderLine.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        sentCourses: Set<int>.from(j['sentCourses'] ?? []),
      );
}

class PosConfig {
  static const List<String> weekDays = [
    'Lunedì',
    'Martedì',
    'Mercoledì',
    'Giovedì',
    'Venerdì',
    'Sabato',
    'Domenica',
  ];

  String restaurantName;
  String adminPin;
  double coverChargePrice;
  bool autoLunchDay;
  String manualLunchDay;
  bool showReceiptsTab;
  bool showLabelsTab;
  bool showSettingsTab;
  bool requirePinForExtraTabs;
  bool showFavoritesPanel;
  bool showOpenTablesPanel;
  bool showQuickNoteBar;
  bool swapSidePanels;
  List<WaiterUser> waiters;
  List<DiningRoom> rooms;
  List<RestaurantTable> tables;
  List<PosProduct> products;
  List<PosProduct> takeawayProducts;
  List<LunchFormula> lunchFormulas;
  List<LunchMenuEntry> lunchEntries;

  PosConfig({
    this.restaurantName = 'RISTORANTE AFT VISUAL',
    this.adminPin = '0000',
    this.coverChargePrice = 2.0,
    this.autoLunchDay = true,
    this.manualLunchDay = 'Lunedì',
    this.showReceiptsTab = false,
    this.showLabelsTab = false,
    this.showSettingsTab = false,
    this.requirePinForExtraTabs = true,
    this.showFavoritesPanel = true,
    this.showOpenTablesPanel = true,
    this.showQuickNoteBar = true,
    this.swapSidePanels = false,
    required this.waiters,
    required this.rooms,
    required this.tables,
    required this.products,
    required this.takeawayProducts,
    required this.lunchFormulas,
    required this.lunchEntries,
  });

  static List<LunchMenuEntry> _defaultWeekLunchEntries() {
    final list = <LunchMenuEntry>[];
    for (final day in weekDays) {
      list.addAll([
        LunchMenuEntry(id: '${day}_p1', dayOfWeek: day, section: 'Primi', name: 'Pasta al Pomodoro / Ragù', department: 'cucina'),
        LunchMenuEntry(id: '${day}_p2', dayOfWeek: day, section: 'Primi', name: 'Risotto del Giorno', department: 'cucina'),
        LunchMenuEntry(id: '${day}_p3', dayOfWeek: day, section: 'Primi', name: 'Lasagne / Pasta al Forno', department: 'cucina'),
        LunchMenuEntry(id: '${day}_s1', dayOfWeek: day, section: 'Secondi', name: 'Scaloppine al Limone', department: 'cucina'),
        LunchMenuEntry(id: '${day}_s2', dayOfWeek: day, section: 'Secondi', name: 'Petto di Pollo alla Griglia', department: 'cucina'),
        LunchMenuEntry(id: '${day}_s3', dayOfWeek: day, section: 'Secondi', name: 'Cotoletta alla Milanese', department: 'cucina'),
        LunchMenuEntry(id: '${day}_c1', dayOfWeek: day, section: 'Contorni', name: 'Patatine Fritte', department: 'cucina'),
        LunchMenuEntry(id: '${day}_c2', dayOfWeek: day, section: 'Contorni', name: 'Insalata Mista / Verdure Griglia', department: 'cucina'),
        LunchMenuEntry(id: '${day}_b1', dayOfWeek: day, section: 'Bibite & Caffè', name: 'Acqua Naturale 0.5L', department: 'bar'),
        LunchMenuEntry(id: '${day}_b2', dayOfWeek: day, section: 'Bibite & Caffè', name: 'Acqua Frizzante 0.5L', department: 'bar'),
        LunchMenuEntry(id: '${day}_b3', dayOfWeek: day, section: 'Bibite & Caffè', name: 'Coca-Cola Lattina', department: 'bar'),
        LunchMenuEntry(id: '${day}_b4', dayOfWeek: day, section: 'Bibite & Caffè', name: 'Fanta / Sprite Lattina', department: 'bar'),
        LunchMenuEntry(id: '${day}_b5', dayOfWeek: day, section: 'Bibite & Caffè', name: 'Calice Vino / Birra Piccola', department: 'bar'),
        LunchMenuEntry(id: '${day}_b6', dayOfWeek: day, section: 'Bibite & Caffè', name: 'Caffè Espresso', department: 'bar'),
      ]);
    }
    return list;
  }

  factory PosConfig.defaults() {
    final baseProducts = [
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
    ];

    return PosConfig(
      restaurantName: 'RISTORANTE AFT VISUAL',
      adminPin: '0000',
      coverChargePrice: 2.0,
      waiters: [
        WaiterUser(id: 'w1', name: 'Cameriere 1', pin: '1234'),
      ],
      rooms: [
        DiningRoom(id: 'r1', name: 'Sala Principale'),
        DiningRoom(id: 'r2', name: 'Esterno'),
      ],
      tables: [
        RestaurantTable(id: 't1', roomId: 'r1', name: 'Tavolo 1'),
        RestaurantTable(id: 't2', roomId: 'r1', name: 'Tavolo 2'),
        RestaurantTable(id: 't3', roomId: 'r1', name: 'Tavolo 3'),
        RestaurantTable(id: 't4', roomId: 'r1', name: 'Tavolo 4'),
        RestaurantTable(id: 't5', roomId: 'r2', name: 'Esterno 1'),
        RestaurantTable(id: 't6', roomId: 'r2', name: 'Esterno 2'),
      ],
      products: baseProducts,
      takeawayProducts: baseProducts.map((p) => p.copyWith(id: 'ta_${p.id}')).toList(),
      lunchFormulas: [
        LunchFormula(id: 'lf_full', name: 'Menù Completo (Primo + Secondo + Contorno + Bibita + Caffè)', price: 15.0),
        LunchFormula(id: 'lf_primo', name: 'Menù Primo (Primo + Acqua/Bibita + Caffè)', price: 10.0),
        LunchFormula(id: 'lf_secondo', name: 'Menù Secondo (Secondo + Contorno + Acqua/Bibita + Caffè)', price: 12.0),
      ],
      lunchEntries: _defaultWeekLunchEntries(),
    );
  }

  Map<String, dynamic> toJson() => {
        'restaurantName': restaurantName,
        'adminPin': adminPin,
        'coverChargePrice': coverChargePrice,
        'autoLunchDay': autoLunchDay,
        'manualLunchDay': manualLunchDay,
        'showReceiptsTab': showReceiptsTab,
        'showLabelsTab': showLabelsTab,
        'showSettingsTab': showSettingsTab,
        'requirePinForExtraTabs': requirePinForExtraTabs,
        'showFavoritesPanel': showFavoritesPanel,
        'showOpenTablesPanel': showOpenTablesPanel,
        'showQuickNoteBar': showQuickNoteBar,
        'swapSidePanels': swapSidePanels,
        'waiters': waiters.map((e) => e.toJson()).toList(),
        'rooms': rooms.map((e) => e.toJson()).toList(),
        'tables': tables.map((e) => e.toJson()).toList(),
        'products': products.map((e) => e.toJson()).toList(),
        'takeawayProducts': takeawayProducts.map((e) => e.toJson()).toList(),
        'lunchFormulas': lunchFormulas.map((e) => e.toJson()).toList(),
        'lunchEntries': lunchEntries.map((e) => e.toJson()).toList(),
      };

  factory PosConfig.fromJson(Map<String, dynamic> j) {
    final def = PosConfig.defaults();
    final prods = (j['products'] as List?)
            ?.map((e) => PosProduct.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        def.products;
    final taProds = (j['takeawayProducts'] as List?)
            ?.map((e) => PosProduct.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        prods.map((p) => p.copyWith(id: 'ta_${p.id}')).toList();

    return PosConfig(
      restaurantName: j['restaurantName'] ?? def.restaurantName,
      adminPin: j['adminPin'] ?? '0000',
      coverChargePrice: (j['coverChargePrice'] as num?)?.toDouble() ?? 2.0,
      autoLunchDay: j['autoLunchDay'] ?? true,
      manualLunchDay: j['manualLunchDay'] ?? 'Lunedì',
      showReceiptsTab: j['showReceiptsTab'] ?? false,
      showLabelsTab: j['showLabelsTab'] ?? false,
      showSettingsTab: j['showSettingsTab'] ?? false,
      requirePinForExtraTabs: j['requirePinForExtraTabs'] ?? true,
      showFavoritesPanel: j['showFavoritesPanel'] ?? true,
      showOpenTablesPanel: j['showOpenTablesPanel'] ?? true,
      showQuickNoteBar: j['showQuickNoteBar'] ?? true,
      swapSidePanels: j['swapSidePanels'] ?? false,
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
      products: prods,
      takeawayProducts: taProds,
      lunchFormulas: (j['lunchFormulas'] as List?)
              ?.map((e) => LunchFormula.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.lunchFormulas,
      lunchEntries: (j['lunchEntries'] as List?)
              ?.map((e) => LunchMenuEntry.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          def.lunchEntries,
    );
  }

  String encode() => jsonEncode(toJson());
  factory PosConfig.decode(String s) => PosConfig.fromJson(jsonDecode(s));
}
