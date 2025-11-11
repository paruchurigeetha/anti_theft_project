import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibration/vibration.dart';
import 'package:torch_light/torch_light.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Anti-Theft Alarm',
      theme: ThemeData(primarySwatch: Colors.blue),
      home: const HomePage(),
      debugShowCheckedModeBanner: false,
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool armed = false;
  bool alarming = false;
  bool vibrationEnabled = true;
  bool flashlightEnabled = true;
  double sensitivity = 2.0; // user slider (lower = more sensitive)
  double baseline = 9.8;
  bool baselineReady = false;
  StreamSubscription<AccelerometerEvent>? accelSub;
  AudioPlayer audioPlayer = AudioPlayer();
  Timer? torchTimer;
  String storedPin = '';
  bool settingPinMode = false;

  @override
  void initState() {
    super.initState();
    _loadPin();
  }

  @override
  void dispose() {
    accelSub?.cancel();
    torchTimer?.cancel();
    audioPlayer.dispose();
    super.dispose();
  }

  Future<void> _loadPin() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      storedPin = prefs.getString('alarm_pin') ?? '';
    });
  }

  Future<void> _savePin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('alarm_pin', pin);
    setState(() {
      storedPin = pin;
    });
  }

  Future<void> _requestCameraPermissionIfNeeded() async {
    if (!flashlightEnabled) return;
    final status = await Permission.camera.status;
    if (!status.isGranted) {
      await Permission.camera.request();
    }
  }

  Future<void> _armSystem() async {
    if (flashlightEnabled) await _requestCameraPermissionIfNeeded();
    setState(() {
      armed = true;
      baselineReady = false;
    });
    await _captureBaseline(samples: 30);
    if (!mounted) return;
    _startDetection();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Armed — monitoring started')),
    );
  }

  Future<void> _disarmSystem() async {
    setState(() {
      armed = false;
      baselineReady = false;
    });
    accelSub?.cancel();
    accelSub = null;
    if (alarming) {
      await _stopAlarm();
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Disarmed')),
    );
  }

  Future<void> _captureBaseline({int samples = 30}) async {
    List<double> mags = [];
    final completer = Completer<void>();
    final sub = accelerometerEvents.listen((event) {
      final mag = sqrt(event.x * event.x + event.y * event.y + event.z * event.z);
      mags.add(mag);
      if (mags.length >= samples) {
        completer.complete();
      }
    });
    await completer.future;
    await sub.cancel();
    final avg = mags.reduce((a, b) => a + b) / mags.length;
    setState(() {
      baseline = avg;
      baselineReady = true;
    });
    await Future.delayed(const Duration(milliseconds: 200));
  }

  void _startDetection() {
    accelSub?.cancel();
    accelSub = accelerometerEvents.listen((event) {
      if (!baselineReady || alarming || !armed) return;
      final mag = sqrt(event.x * event.x + event.y * event.y + event.z * event.z);
      final delta = (mag - baseline).abs();
      final threshold = sensitivity;
      if (delta > threshold) {
        _triggerAlarm();
      }
    });
  }

  // ✅ Updated function with working alarm sound
  Future<void> _triggerAlarm() async {
    if (alarming) return;
    setState(() => alarming = true);

    // --- Audio Alarm ---
    try {
      await audioPlayer.setReleaseMode(ReleaseMode.loop);
      await audioPlayer.setVolume(1.0); // ensure max volume
      await audioPlayer.play(AssetSource('alarm.mp3')); // play directly from assets
    } catch (e) {
      debugPrint('Audio error: $e');
    }

    // --- Vibration ---
    if (vibrationEnabled) {
      try {
        if (await Vibration.hasVibrator() ?? false) {
          Vibration.vibrate(pattern: [0, 1000, 500, 1000]);
        }
      } catch (_) {}
    }

    // --- Flashlight ---
    if (flashlightEnabled) {
      try {
        torchTimer?.cancel();
        bool torchOn = false;
        torchTimer = Timer.periodic(const Duration(milliseconds: 600), (_) async {
          try {
            if (torchOn) {
              await TorchLight.disableTorch();
              torchOn = false;
            } else {
              await TorchLight.enableTorch();
              torchOn = true;
            }
          } catch (_) {}
        });
      } catch (_) {}
    }

    _showAlarmDialog();
  }

  Future<void> _stopAlarm() async {
    setState(() => alarming = false);
    try {
      await audioPlayer.stop();
    } catch (_) {}
    try {
      Vibration.cancel();
    } catch (_) {}
    try {
      torchTimer?.cancel();
      await TorchLight.disableTorch();
    } catch (_) {}
  }

  Future<void> _showAlarmDialog() async {
    showDialog(
      barrierDismissible: false,
      context: context,
      builder: (_) {
        final controller = TextEditingController();
        return AlertDialog(
          title: const Text('ALARM! Enter PIN to stop'),
          content: TextField(
            controller: controller,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(hintText: 'Enter PIN'),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final input = controller.text.trim();
                if (storedPin.isEmpty) {
                  await _stopAlarm();
                  if (mounted) Navigator.of(context).pop();
                } else if (input == storedPin) {
                  await _stopAlarm();
                  if (mounted) Navigator.of(context).pop();
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Wrong PIN')),
                  );
                }
              },
              child: const Text('Stop Alarm'),
            ),
          ],
        );
      },
    );
  }

  void _openSetPinDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (_) {
        return AlertDialog(
          title: const Text('Set/Change PIN'),
          content: TextField(
            controller: controller,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(hintText: 'Enter new PIN (4-6 digits)'),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final pin = controller.text.trim();
                if (pin.length >= 4) {
                  await _savePin(pin);
                  if (mounted) {
                    Navigator.of(context).pop();
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PIN saved')));
                  }
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PIN too short')));
                }
              },
              child: const Text('Save'),
            )
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = alarming ? 'ALARMING!' : (armed ? 'Armed' : 'Disarmed');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Anti-Theft Alarm'),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Text('Status: $status', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: armed ? _disarmSystem : _armSystem,
              style: ElevatedButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                backgroundColor: armed ? Colors.red : Colors.green,
              ),
              child: Text(armed ? 'DISARM' : 'ARM'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('Sensitivity'),
                Expanded(
                  child: Slider(
                    min: 0.8,
                    max: 6.0,
                    divisions: 44,
                    value: sensitivity,
                    onChanged: (v) => setState(() => sensitivity = v),
                  ),
                ),
                Text(sensitivity.toStringAsFixed(1)),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              title: const Text('Enable Vibration'),
              value: vibrationEnabled,
              onChanged: (v) => setState(() => vibrationEnabled = v),
            ),
            SwitchListTile(
              title: const Text('Enable Flashlight'),
              value: flashlightEnabled,
              onChanged: (v) => setState(() => flashlightEnabled = v),
            ),
            const SizedBox(height: 8),
            ElevatedButton(
              onPressed: _openSetPinDialog,
              child: Text(storedPin.isEmpty ? 'Set PIN' : 'Change PIN'),
            ),
            const SizedBox(height: 12),
            const Text(
              'Instructions:\n1) Press ARM and keep phone on table.\n2) App records baseline for a second then monitors.\n3) Any big move triggers alarm. Use PIN to stop.',
            ),
          ],
        ),
      ),
    );
  }
}
