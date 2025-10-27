// lib/loader_page.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'offline_cache.dart';
import 'offline_slideshow_page.dart';

class LoaderPage extends StatefulWidget {
  final String companyId;
  final String date; // YYYY-MM-DD

  const LoaderPage({super.key, required this.companyId, required this.date});

  @override
  State<LoaderPage> createState() => _LoaderPageState();
}

class _LoaderPageState extends State<LoaderPage> {
  String _status = 'Preparing…';

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      setState(() => _status = 'Checking for today\'s schedule…');
      // Try to fetch & cache today's manifest + logo
      final manifest = await fetchAndCacheToday(widget.companyId, widget.date);

      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => OfflineSlideshowPage(
            manifest: manifest,
            modeLabel: 'OFFLINE (Live Sync)', // we’re always local, but syncing
          ),
        ),
      );
      return;
    } catch (e) {
      // ignore and try cache
    }

    setState(() => _status = 'Loading last available cache…');
    final cached = await loadMostRecentCached(widget.companyId);

    if (!mounted) return;
    if (cached != null) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => OfflineSlideshowPage(
            manifest: cached,
            modeLabel: 'OFFLINE (Cached)',
          ),
        ),
      );
    } else {
      setState(() => _status = 'No data available (online & cache failed)');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              _status,
              style: const TextStyle(color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }
}
