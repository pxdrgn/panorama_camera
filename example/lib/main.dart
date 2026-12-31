import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:panorama_camera/panorama_camera.dart';

import 'capture_page.dart';
import 'designs.dart';

void main() => runApp(const MaterialApp(home: ExamplePage()));

class ExamplePage extends StatefulWidget {
  const ExamplePage({super.key});

  @override
  State<ExamplePage> createState() => _ExamplePageState();
}

class _ExamplePageState extends State<ExamplePage> {
  PanoramaPhoto? _photo;
  String _message = 'Pick a design to take a photo';

  Future<void> _capture(Future<PanoramaPhoto?> Function() open) async {
    try {
      final photo = await open();
      if (!mounted) return;
      setState(() {
        _photo = photo ?? _photo;
        _message = photo == null ? 'Cancelled' : '${photo.width} x ${photo.height}';
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() => _message = '${e.code}: ${e.message}');
    }
  }

  Widget _tile(IconData icon, String title, String subtitle, Future<PanoramaPhoto?> Function() open) =>
      ListTile(leading: Icon(icon), title: Text(title), subtitle: Text(subtitle), onTap: () => _capture(open));

  Future<PanoramaPhoto?> _open(CaptureDesign design, {int maxLength = 8000}) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => CapturePage(design: design, maxLength: maxLength),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final photo = _photo;
    return Scaffold(
      appBar: AppBar(title: const Text('panorama_camera')),
      body: ListView(
        children: [
          if (photo != null)
            SizedBox(
              height: 220,
              child: InteractiveViewer(maxScale: 8, child: Image.file(File(photo.path), cacheHeight: 960)),
            ),
          Padding(padding: const EdgeInsets.all(16), child: Text(_message)),
          _tile(
            Icons.photo_camera,
            'Ready-made screen',
            'One call, no design work',
            () => PanoramaCamera.capture(context),
          ),
          _tile(Icons.widgets, 'Material', 'Follows the app theme', () => _open(materialDesign)),
          _tile(Icons.storefront, 'Shelf check', 'Camera as part of a form', () => _open(shelfDesign)),
          _tile(Icons.chair, 'Home listing', 'Full screen, strip on top, ring shutter', () => _open(homeDesign)),
          _tile(Icons.engineering, 'Site inspection', 'Live numbers and a drift ruler', () => _open(inspectionDesign)),
          _tile(
            Icons.luggage,
            'Travel diary',
            'Hold the button while sweeping, short photo',
            () => _open(holdDesign, maxLength: 4000),
          ),
        ],
      ),
    );
  }
}
