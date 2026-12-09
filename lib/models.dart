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
  String pickupTime;
  bool isPreorder;
  String generalNote;
  String waiterName;
  DateTime createdAt;
  String status;
  List<OrderItem> items;

  KitchenOrder({
    required this.id,
    required this.tableOrCustomer,
    this.pickupTime = '',
    this.isPreorder = false,
    this.generalNote = '',
    this.waiterName = '',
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
        'waiterName': waiterName,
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
        waiterName: j['waiterName'] ?? '',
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
  int vatRate;

  ReceiptItem({
    required this.name,
    this.qty = 1,
    this.unitPrice = 0.0,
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
  String legalSubtitle;
  String address;
  String vatNumber;
  String phone;
  String logoBase64;
  int docNumber;
  String rtCode;
  String storeCode;
  String registerNumber;
  String sellerName;
  String cashierName;
  String customerName;
  String returnPolicy;
  String footerNotes;

  ReceiptConfig({
    this.businessName = 'LA MIA ATTIVITA SRL',
    this.legalSubtitle = '',
    this.address = 'Via Roma 1, 29017 Fiorenzuola d\'Arda (PC)',
    this.vatNumber = 'P.IVA 01234567890',
    this.phone = 'Tel. : 0523.000000',
    this.logoBase64 = '',
    this.docNumber = 1,
    this.rtCode = 'RT 99IEC019618',
    this.storeCode = '9455',
    this.registerNumber = '2',
    this.sellerName = '',
    this.cashierName = '',
    this.customerName = '',
    this.returnPolicy = '',
    this.footerNotes = 'Grazie per la preferenza!',
  });

  Map<String, dynamic> toJson() => {
        'businessName': businessName,
        'legalSubtitle': legalSubtitle,
        'address': address,
        'vatNumber': vatNumber,
        'phone': phone,
        'logoBase64': logoBase64,
        'docNumber': docNumber,
        'rtCode': rtCode,
        'storeCode': storeCode,
        'registerNumber': registerNumber,
        'sellerName': sellerName,
        'cashierName': cashierName,
        'customerName': customerName,
        'returnPolicy': returnPolicy,
        'footerNotes': footerNotes,
      };

  factory ReceiptConfig.fromJson(Map<String, dynamic> j) => ReceiptConfig(
        businessName: j['businessName'] ?? 'LA MIA ATTIVITA SRL',
        legalSubtitle: j['legalSubtitle'] ?? '',
        address: j['address'] ?? '',
        vatNumber: j['vatNumber'] ?? '',
        phone: j['phone'] ?? '',
        logoBase64: j['logoBase64'] ?? '',
        docNumber: j['docNumber'] ?? 1,
        rtCode: j['rtCode'] ?? 'RT 99IEC019618',
        storeCode: j['storeCode'] ?? '9455',
        registerNumber: j['registerNumber'] ?? '2',
        sellerName: j['sellerName'] ?? '',
        cashierName: j['cashierName'] ?? '',
        customerName: j['customerName'] ?? '',
        returnPolicy: j['returnPolicy'] ?? '',
        footerNotes: j['footerNotes'] ?? 'Grazie per la preferenza!',
      );

  String encode() => jsonEncode(toJson());
  factory ReceiptConfig.decode(String s) => ReceiptConfig.fromJson(jsonDecode(s));
}
