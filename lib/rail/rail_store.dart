import 'dart:io';

import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'network.dart';

class RailStore with WidgetsBindingObserver {
  static final instance = RailStore();
  late final Future<RailNetwork> network = _load();
  File? _file;
  bool _cached = false;
  DateTime? _attempt;

  Future<RailNetwork> _load() async {
    try {
      _file = File('${(await getApplicationSupportDirectory()).path}/mrt-v1.json.gz');
      if (await _file!.exists()) {
        final result = await compute(RailNetwork.decode, await _file!.readAsBytes());
        _cached = true;
        return result;
      }
    } catch (e) {
      debugPrint('Rail cache unavailable: $e');
    }
    final bytes = await rootBundle.load('assets/mrt-v1.json.gz');
    return compute(
      RailNetwork.decode,
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  }

  void start() {
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  // Pin the active session to one snapshot so updates cannot invalidate an open journey.
  Future<void> refresh() async {
    final now = DateTime.now();
    if (_attempt != null && now.difference(_attempt!).inMinutes < 5) return;
    _attempt = now;
    try {
      await network;
      final file = _file;
      if (file == null) return;
      final prefs = await SharedPreferences.getInstance();
      if (_cached &&
          now.millisecondsSinceEpoch - (prefs.getInt('railChecked') ?? 0) <
              Duration.millisecondsPerDay) {
        return;
      }
      final ref = FirebaseStorage.instance.ref('mrt-map/v1.json.gz');
      final hash = (await ref.getMetadata()).md5Hash;
      if (!_cached || hash == null || hash != prefs.getString('railHash')) {
        final bytes = await ref.getData(5 * 1024 * 1024);
        if (bytes == null) return;
        await compute(RailNetwork.decode, bytes);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
        _cached = true;
        if (hash != null) await prefs.setString('railHash', hash);
      }
      await prefs.setInt('railChecked', now.millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('Rail update unavailable: $e');
    }
  }
}
