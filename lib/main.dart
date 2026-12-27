import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'obd_tcp_client.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyTsApp());
}

class MyTsApp extends StatelessWidget {
  const MyTsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'my_ts_app',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: const ObdHomePage(),
    );
  }
}

class ObdHomePage extends StatefulWidget {
  const ObdHomePage({super.key});

  @override
  State<ObdHomePage> createState() => _ObdHomePageState();
}

class _ObdHomePageState extends State<ObdHomePage> {
  static const String _prefIpKey = 'last_obd_ip';
  static const String _prefPortKey = 'last_obd_port';

  final ObdTcpClient _client = ObdTcpClient();
  Timer? _pollTimer;

  bool _demoMode = false;
  bool _connected = false;
  bool _scanning = false;
  bool _pollingBusy = false;

  String _host = '192.168.0.113';
  int _port = 35000;
  int _speedKmh = 0;
  int _coolantC = 0;
  String? _errorText;
  List<String> _dtcs = <String>[];

  @override
  void initState() {
    super.initState();
    _loadSavedEndpoint();
  }

  Future<void> _loadSavedEndpoint() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _host = prefs.getString(_prefIpKey) ?? '192.168.0.113';
      _port = prefs.getInt(_prefPortKey) ?? 35000;
    });
  }

  Future<void> _saveEndpoint(String host, int port) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefIpKey, host);
    await prefs.setInt(_prefPortKey, port);
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _startPolling() {
    _stopPolling();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!_connected || _demoMode || _scanning || _pollingBusy) return;
      _pollingBusy = true;
      try {
        final speedReply = await _client.sendCommand('010D');
        final tempReply = await _client.sendCommand('0105');
        final speed = _parseSpeed(speedReply);
        final temp = _parseTemp(tempReply);
        if (!mounted) return;
        setState(() {
          if (speed != null) _speedKmh = speed;
          if (temp != null) _coolantC = temp;
          _errorText = null;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() => _errorText = e.toString());
      } finally {
        _pollingBusy = false;
      }
    });
  }

  int? _parseSpeed(String raw) {
    final parts = raw.toUpperCase().split(RegExp(r'[^0-9A-F]+'));
    final idx = parts.indexOf('0D');
    if (idx != -1 && idx + 1 < parts.length) {
      return int.tryParse(parts[idx + 1], radix: 16);
    }
    return null;
  }

  int? _parseTemp(String raw) {
    final parts = raw.toUpperCase().split(RegExp(r'[^0-9A-F]+'));
    final idx = parts.indexOf('05');
    if (idx != -1 && idx + 1 < parts.length) {
      final val = int.tryParse(parts[idx + 1], radix: 16);
      return val != null ? val - 40 : null;
    }
    return null;
  }

  Future<void> _connectWiFi(String host, int port) async {
    _stopPolling();
    setState(() {
      _demoMode = false;
      _errorText = null;
    });
    try {
      await _client.connect(host, port);
      await _client.sendCommand('ATZ');
      await _saveEndpoint(host, port);
      if (!mounted) return;
      setState(() {
        _host = host;
        _port = port;
        _connected = true;
      });
      _startPolling();
    } catch (e) {
      await _client.disconnect();
      if (!mounted) return;
      setState(() {
        _connected = false;
        _errorText = 'فشل الاتصال بـ $host:$port — $e';
      });
    }
  }

  Future<void> _toggleDemo(bool value) async {
    _stopPolling();
    if (value) {
      await _client.disconnect();
      setState(() {
        _demoMode = true;
        _connected = true;
        _errorText = null;
        _speedKmh = 30;
        _coolantC = 92;
        _dtcs = <String>[];
      });
    } else {
      setState(() {
        _demoMode = false;
        _connected = false;
      });
    }
  }

  Future<void> _scanDtcs() async {
    if (!_connected || _scanning) return;
    setState(() {
      _scanning = true;
      _errorText = null;
    });
    try {
      if (_demoMode) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (!mounted) return;
        setState(() => _dtcs = <String>['P0118', 'P0300']);
        return;
      }
      final reply = await _client.sendCommand('03');
      final codes = _parseDtcs(reply);
      if (!mounted) return;
      setState(() => _dtcs = codes);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'فشل فحص الأعطال: $e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  List<String> _parseDtcs(String raw) {
    final upper = raw.toUpperCase();
    if (upper.contains('NO DATA') || upper.contains('43 00')) {
      return <String>[];
    }
    final hexTokens = RegExp(r'\b[0-9A-F]{2}\b')
        .allMatches(upper)
        .map((m) => m.group(0)!)
        .toList();
    final codes = <String>[];
    for (var i = 0; i + 1 < hexTokens.length; i += 2) {
      if (hexTokens[i] == '43') continue;
      final b1 = int.parse(hexTokens[i], radix: 16);
      final b2 = int.parse(hexTokens[i + 1], radix: 16);
      if (b1 == 0 && b2 == 0) continue;
      const prefixes = ['P', 'C', 'B', 'U'];
      final prefix = prefixes[(b1 >> 6) & 0x03];
      final code =
          '$prefix${((b1 >> 4) & 0x03)}${(b1 & 0x0F).toRadixString(16).toUpperCase()}${b2.toRadixString(16).padLeft(2, '0').toUpperCase()}';
      codes.add(code);
    }
    return codes;
  }

  Future<void> _clearDtcs() async {
    if (!_connected || _scanning) return;
    setState(() {
      _scanning = true;
      _errorText = null;
    });
    try {
      if (!_demoMode) {
        await _client.sendCommand('04');
      }
      if (!mounted) return;
      setState(() => _dtcs = <String>[]);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'فشل مسح الأعطال: $e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _openWifiDialog() async {
    final ipCtrl = TextEditingController(text: _host);
    final portCtrl = TextEditingController(text: _port.toString());

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إعدادات اتصال Wi-Fi'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ipCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'IP (Termux)'),
            ),
            TextField(
              controller: portCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Port'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final host = ipCtrl.text.trim();
              final port = int.tryParse(portCtrl.text.trim()) ?? 35000;
              Navigator.pop(ctx);
              _connectWiFi(host, port);
            },
            child: const Text('اتصال'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _stopPolling();
    unawaited(_client.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final statusLabel = _demoMode
        ? 'متصل (تجريبي) — DEMO:35000'
        : (_connected ? 'متصل عبر Wi-Fi — $_host:$_port' : 'غير متصل');

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('my_ts_app'),
          actions: [
            IconButton(
              onPressed: _openWifiDialog,
              icon: const Icon(Icons.wifi),
              tooltip: 'إعدادات Wi-Fi',
            ),
            Row(
              children: [
                const Text('تجريبي'),
                Switch(value: _demoMode, onChanged: _toggleDemo),
              ],
            ),
          ],
        ),
        body: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              ListTile(
                leading: Icon(
                  Icons.circle,
                  size: 14,
                  color: _connected ? Colors.green : Colors.red,
                ),
                title: Text(statusLabel),
              ),
              Row(
                children: [
                  Expanded(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            const Text('السرعة'),
                            const SizedBox(height: 6),
                            Text(
                              '$_speedKmh km/h',
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            const Text('حرارة المحرك'),
                            const SizedBox(height: 6),
                            Text(
                              '$_coolantC °C',
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_errorText != null) ...[
                const SizedBox(height: 8),
                Text(
                  _errorText!,
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ],
              const SizedBox(height: 12),
              Expanded(
                child: Card(
                  child: _dtcs.isEmpty
                      ? const Center(child: Text('لا توجد أعطال معروضة'))
                      : ListView.builder(
                          itemCount: _dtcs.length,
                          itemBuilder: (_, i) => ListTile(
                            leading: const Icon(Icons.warning_amber),
                            title: Text(_dtcs[i]),
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: (_connected && !_scanning) ? _scanDtcs : null,
                      icon: const Icon(Icons.search),
                      label: const Text('فحص الأعطال'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: (_connected && !_scanning) ? _clearDtcs : null,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('مسح الأعطال'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
