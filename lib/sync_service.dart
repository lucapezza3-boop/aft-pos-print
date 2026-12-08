import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'models.dart';

class SyncService extends ChangeNotifier {
  bool isMaster = true;
  String masterIp = '';
  int syncPort = 8765;
  String localIp = '';
  bool isConnected = false;

  HttpServer? _server;
  final List<WebSocketChannel> _clients = [];
  WebSocketChannel? _clientChannel;
  Timer? _reconnectTimer;

  List<KitchenOrder> orders = [];
  Function(List<KitchenOrder>)? onOrdersChanged;

  Future<void> initLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            localIp = addr.address;
            notifyListeners();
            return;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> startMaster() async {
    await stop();
    isMaster = true;
    await initLocalIp();

    final handler = webSocketHandler((WebSocketChannel webSocket, String? protocol) {
      _clients.add(webSocket);
      // Invia subito lo stato attuale al nuovo client connesso
      webSocket.sink.add(jsonEncode({
        'type': 'sync_orders',
        'orders': orders.map((e) => e.toJson()).toList(),
      }));

      webSocket.stream.listen((message) {
        _handleIncomingMessage(message, sender: webSocket);
      }, onDone: () {
        _clients.remove(webSocket);
      }, onError: (_) {
        _clients.remove(webSocket);
      });
    });

    try {
      _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, syncPort);
      isConnected = true;
    } catch (_) {
      isConnected = false;
    }
    notifyListeners();
  }

  Future<void> connectToMaster(String ip) async {
    await stop();
    isMaster = false;
    masterIp = ip.trim();
    _connectClientSocket();
  }

  void _connectClientSocket() {
    if (masterIp.isEmpty) return;
    try {
      _clientChannel = WebSocketChannel.connect(Uri.parse('ws://$masterIp:$syncPort'));
      isConnected = true;
      notifyListeners();

      _clientChannel!.stream.listen((message) {
        _handleIncomingMessage(message);
      }, onDone: () {
        isConnected = false;
        notifyListeners();
        _scheduleReconnect();
      }, onError: (_) {
        isConnected = false;
        notifyListeners();
        _scheduleReconnect();
      });
    } catch (_) {
      isConnected = false;
      notifyListeners();
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!isMaster && masterIp.isNotEmpty) _connectClientSocket();
    });
  }

  void _handleIncomingMessage(dynamic raw, {WebSocketChannel? sender}) {
    try {
      final data = jsonDecode(raw.toString());
      if (data['type'] == 'sync_orders') {
        orders = (data['orders'] as List)
            .map((e) => KitchenOrder.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        onOrdersChanged?.call(orders);
        notifyListeners();

        // Se sono Master, propago agli altri client connessi
        if (isMaster) {
          for (final c in _clients) {
            if (c != sender) c.sink.add(raw);
          }
        }
      }
    } catch (_) {}
  }

  void broadcastOrders(List<KitchenOrder> updated) {
    orders = updated;
    notifyListeners();
    final payload = jsonEncode({
      'type': 'sync_orders',
      'orders': orders.map((e) => e.toJson()).toList(),
    });

    if (isMaster) {
      for (final c in _clients) {
        try {
          c.sink.add(payload);
        } catch (_) {}
      }
    } else if (_clientChannel != null && isConnected) {
      try {
        _clientChannel!.sink.add(payload);
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    _reconnectTimer?.cancel();
    for (final c in _clients) {
      await c.sink.close();
    }
    _clients.clear();
    await _clientChannel?.sink.close();
    _clientChannel = null;
    await _server?.close(force: true);
    _server = null;
    isConnected = false;
  }
}
