import 'dart:convert';

class PrinterDevice {
  String id;
  String name;
  String ip;
  int port;
  String role; // 'default', 'bar', 'pizzeria', 'cucina', 'etichette'

  PrinterDevice({
    required this.id,
    required this.name,
    required this.ip,
    this.port = 9100,
    this.role = 'default',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'ip': ip,
        'port': port,
        'role': role,
      };

  factory PrinterDevice.fromJson(Map<String, dynamic> j) => PrinterDevice(
        id: j['id'] ?? '',
        name: j['name'] ?? 'Stampante',
        ip: j['ip'] ?? '192.168.1.200',
        port: j['port'] ?? 9100,
        role: j['role'] ?? 'default',
      );
}

class OrderItem {
  String id;
  String name;
  int qty;
  String department; // 'bar', 'pizzeria', 'cucina'
  String note;

  OrderItem({
    required this.id,
    required this.name,
    this.qty = 1,
    this.department = 'cucina',
    this.note = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'qty': qty,
        'department': department,
        'note': note,
      };

  factory OrderItem.fromJson(Map<String, dynamic> j) => OrderItem(
        id: j['id'] ?? '',
        name: j['name'] ?? '',
        qty: j['qty'] ?? 1,
        department: j['department'] ?? 'cucina',
        note: j['note'] ?? '',
      );
}

class KitchenOrder {
  String id;
  String tableOrCustomer;
  String pickupTime; // es. "20:30" o vuoto se immediato
  bool isPreorder;
  String generalNote;
  DateTime createdAt;
  String status; // 'active', 'cancelled'
  List<OrderItem> items;

  KitchenOrder({
    required this.id,
    required this.tableOrCustomer,
    this.pickupTime = '',
    this.isPreorder = false,
    this.generalNote = '',
    required this.createdAt,
    this.status = 'active',
    required this.items,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'tableOrCustomer': tableOrCustomer,
        'pickupTime': pickupTime,
        'isPreorder': isPreorder,
        'generalNote': generalNote,
        'createdAt': createdAt.toIso8601String(),
        'status': status,
        'items': items.map((e) => e.toJson()).toList(),
      };

  factory KitchenOrder.fromJson(Map<String, dynamic> j) => KitchenOrder(
        id: j['id'] ?? '',
        tableOrCustomer: j['tableOrCustomer'] ?? '',
        pickupTime: j['pickupTime'] ?? '',
        isPreorder: j['isPreorder'] ?? false,
        generalNote: j['generalNote'] ?? '',
        createdAt: DateTime.tryParse(j['createdAt'] ?? '') ?? DateTime.now(),
        status: j['status'] ?? 'active',
        items: (j['items'] as List? ?? [])
            .map((e) => OrderItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class ReceiptItem {
  String name;
  int qty;
  double unitPrice;
  int vatRate; // 4, 5, 10, 22

  ReceiptItem({
    required this.name,
    this.qty = 1,
    required this.unitPrice = 0.0,
    this.vatRate = 22,
  });

  double get total => qty * unitPrice;

  Map<String, dynamic> toJson() => {
        'name': name,
        'qty': qty,
        'unitPrice': unitPrice,
        'vatRate': vatRate,
      };

  factory ReceiptItem.fromJson(Map<String, dynamic> j) => ReceiptItem(
        name: j['name'] ?? '',
        qty: j['qty'] ?? 1,
        unitPrice: (j['unitPrice'] as num?)?.toDouble() ?? 0.0,
        vatRate: j['vatRate'] ?? 22,
      );
}

class ReceiptConfig {
  String businessName;
  String address;
  String vatNumber;
  String phone;
  String logoBase64;
  int docNumber;
  String returnPolicy;
  String footerNotes;

  ReceiptConfig({
    this.businessName = 'LA MIA ATTIVITA SRL',
    this.address = 'Via Roma 1, 29017 Fiorenzuola d\'Arda (PC)',
    this.vatNumber = 'P.IVA 01234567890',
    this.phone = 'Tel: 0523 000000',
    this.logoBase64 = '',
    this.docNumber = 1,
    this.returnPolicy = 'Reso consentito entro 14 giorni con documento integro.',
    this.footerNotes = 'Documento gestionale non valido ai fini fiscali RT.\nGrazie per la preferenza!',
  });

  Map<String, dynamic> toJson() => {
        'businessName': businessName,
        'address': address,
        'vatNumber': vatNumber,
        'phone': phone,
        'logoBase64': logoBase64,
        'docNumber': docNumber,
        'returnPolicy': returnPolicy,
        'footerNotes': footerNotes,
      };

  factory ReceiptConfig.fromJson(Map<String, dynamic> j) => ReceiptConfig(
        businessName: j['businessName'] ?? 'LA MIA ATTIVITA SRL',
        address: j['address'] ?? '',
        vatNumber: j['vatNumber'] ?? '',
        phone: j['phone'] ?? '',
        logoBase64: j['logoBase64'] ?? '',
        docNumber: j['docNumber'] ?? 1,
        returnPolicy: j['returnPolicy'] ?? '',
        footerNotes: j['footerNotes'] ?? '',
      );

  String encode() => jsonEncode(toJson());
  factory ReceiptConfig.decode(String s) => ReceiptConfig.fromJson(jsonDecode(s));
}
