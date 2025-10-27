// lib/offline_slideshow_page.dart
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'offline_cache.dart';
import 'package:video_player/video_player.dart';
import 'package:shared_preferences/shared_preferences.dart'; // ← ADDED

/// -------- Smooth marquee (delta-time based, no acceleration) --------
class _Marquee extends StatefulWidget {
  final String text;
  final double gap;     // px between repeats
  final double speed;   // px/s
  final TextStyle style;
  final EdgeInsets padding;

  const _Marquee({
    required this.text,
    this.gap = 50,
    this.speed = 30, // kiosk-friendly default
    required this.style,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  @override
  State<_Marquee> createState() => _MarqueeState();
}

class _MarqueeState extends State<_Marquee> with SingleTickerProviderStateMixin {
  late final ScrollController _ctrl;
  late final Ticker _ticker;
  double _offset = 0;
  double _textWidth = 0;
  Duration _lastElapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ctrl = ScrollController();
    _ticker = createTicker((elapsed) {
      final dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
      _lastElapsed = elapsed;

      _offset += widget.speed * dt;

      if (_textWidth > 0) {
        final total = _textWidth + widget.gap;
        while (_offset >= total) _offset -= total;
      }
      if (_ctrl.hasClients) {
        final max = _ctrl.position.maxScrollExtent;
        _ctrl.jumpTo(_offset.clamp(0.0, max));
      }
    })..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout();
    _textWidth = painter.width;

    final text = Text(widget.text, style: widget.style);
    return SingleChildScrollView(
      controller: _ctrl,
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      child: Padding(
        padding: widget.padding,
        child: Row(
          children: [
            text,
            SizedBox(width: widget.gap),
            text,
          ],
        ),
      ),
    );
  }
}

/// -------------------- Slideshow Page --------------------
class OfflineSlideshowPage extends StatefulWidget {
  final SlideshowManifest manifest;
  final String modeLabel; // e.g., "OFFLINE • 2025-10-14"

  const OfflineSlideshowPage({
    super.key,
    required this.manifest,
    this.modeLabel = 'OFFLINE',
  });

  @override
  State<OfflineSlideshowPage> createState() => _OfflineSlideshowPageState();
}

class _OfflineSlideshowPageState extends State<OfflineSlideshowPage> {
  int _index = 0;
  int _tick = 0;
  Timer? _timer;
  VideoPlayerController? _v;

  // background sync
  static const Duration _kSyncInterval = Duration(minutes: 1);
  Timer? _syncTimer;
  bool _isSyncing = false;

  // logo (cached-only)
  String? _logoPath;

  // ---- Auto-hide AppBar state ----
  bool _showAppBar = false;
  Timer? _hideAppBarTimer;
  static const Duration _kAppBarAutoHide = Duration(seconds: 5);

  @override
  void initState() {
    super.initState();
    _syncTimer = Timer.periodic(_kSyncInterval, (_) => _attemptBackgroundSync());
    _attemptBackgroundSync();

    _loadLogoCachedOnly();

    if (widget.manifest.items.isEmpty) {
      debugPrint('MODE: OFFLINE but manifest has 0 items for ${widget.manifest.date}');
    } else {
      debugPrint('MODE: ${widget.modeLabel} (cached date: ${widget.manifest.date})');
      _show(0);
    }
  }

  Future<void> _loadLogoCachedOnly() async {
    try {
      final p = await loadCachedLogoPath(widget.manifest.companyId);
      if (mounted) setState(() => _logoPath = p);
    } catch (_) {}
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _timer?.cancel();
    _v?.dispose();
    _hideAppBarTimer?.cancel();
    super.dispose();
  }

  String _todayYmd() {
    final now = DateTime.now();
    return "${now.year.toString().padLeft(4,'0')}-${now.month.toString().padLeft(2,'0')}-${now.day.toString().padLeft(2,'0')}";
  }

  Future<bool> _hasInternet() async {
    try {
      final res = await InternetAddress.lookup('example.com').timeout(const Duration(seconds: 3));
      return res.isNotEmpty && res.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> _attemptBackgroundSync() async {
    if (_isSyncing) return;
    _isSyncing = true;
    try {
      final online = await _hasInternet();
      debugPrint('[SYNC] tick • online=$online');
      if (!online) return;

      final today = _todayYmd();
      final newManifest = await fetchAndCacheToday(widget.manifest.companyId, today);

      final oldUrls = widget.manifest.items.map((e) => e.url).toList();
      final newUrls = newManifest.items.map((e) => e.url).toList();

      bool changed = false;
      if (oldUrls.length != newUrls.length) {
        changed = true;
      } else {
        for (var i = 0; i < oldUrls.length; i++) {
          if (oldUrls[i] != newUrls[i]) {
            changed = true;
            break;
          }
        }
      }

      if (changed && mounted) {
        debugPrint("[SYNC] new data's fetched (${newUrls.length} items) • refreshing offline playlist");
        _index = 0;
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => OfflineSlideshowPage(
              manifest: newManifest,
              modeLabel: widget.modeLabel,
            ),
          ),
        );
      }

      await _loadLogoCachedOnly(); // refresh cached logo path
    } catch (e) {
      debugPrint('[SYNC] error: $e');
    } finally {
      _isSyncing = false;
    }
  }

  Future<void> _show(int i) async {
    _timer?.cancel();
    if (_v != null) {
      await _v!.pause();
      await _v!.dispose();
      _v = null;
    }
    if (!mounted) return;

    if (widget.manifest.items.isEmpty) {
      setState(() {
        _index = 0;
        _tick = 0;
      });
      return;
    }

    if (i >= widget.manifest.items.length) i = 0;
    final item = widget.manifest.items[i];

    setState(() {
      _index = i;
      _tick = 0;
    });

    if (item.isVideo) {
      _v = VideoPlayerController.file(File(item.localPath));
      try {
        await _v!.initialize();
        await _v!.setLooping(true);
        await _v!.play();
      } catch (e) {
        debugPrint('Video init error for ${item.localPath}: $e');
      }
      if (mounted) setState(() {}); // paint first frame
    }

    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _tick++);
      if (_tick >= item.duration) {
        _show(i + 1);
      }
    });
  }

  Color _modeColor() {
    final upper = widget.modeLabel.toUpperCase();
    if (upper.contains('OFFLINE')) return Colors.orange.withOpacity(0.92);
    return Colors.green.withOpacity(0.92);
  }

  Widget _logoWidget() {
    if (_logoPath == null || !File(_logoPath!).existsSync()) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: const EdgeInsets.all(6),
      child: Image.file(
        File(_logoPath!),
        width: 100,
        height: 100,
        fit: BoxFit.contain,
      ),
    );
  }

  /// Build media with either BoxFit.cover or BoxFit.contain.
  Widget _buildMedia({required bool contain}) {
    final fit = contain ? BoxFit.contain : BoxFit.cover;
    final current = widget.manifest.items[_index];

    if (current.isVideo && _v != null && _v!.value.isInitialized) {
      return FittedBox(
        fit: fit,
        child: SizedBox(
          width: _v!.value.size.width,
          height: _v!.value.size.height,
          child: VideoPlayer(_v!),
        ),
      );
    } else if (!current.isVideo) {
      return Image.file(
        File(current.localPath),
        fit: fit,
      );
    } else {
      return const Center(child: CircularProgressIndicator());
    }
  }

  // ---- tap-to-show AppBar then auto-hide after 5s ----
  void _onScreenTap() {
    if (!mounted) return;
    setState(() => _showAppBar = true);
    _hideAppBarTimer?.cancel();
    _hideAppBarTimer = Timer(_kAppBarAutoHide, () {
      if (mounted) setState(() => _showAppBar = false);
    });
  }

  // ---- clear company_id and go to setup ----
  Future<void> _clearIdAndGoToSetup() async {
    // stop playback/loops to be tidy
    _timer?.cancel();
    try { await _v?.pause(); } catch (_) {}
    // clear stored company_id
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('company_id');
    if (!mounted) return;
    // wipe stack and go to setup
    Navigator.pushNamedAndRemoveUntil(context, '/setup', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.manifest.items.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.warning_amber_rounded, color: Colors.white70, size: 56),
                const SizedBox(height: 12),
                const Text(
                  'No cached media to display.',
                  style: TextStyle(color: Colors.white, fontSize: 18),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'Company: ${widget.manifest.companyId}\nDate: ${widget.manifest.date}',
                  style: const TextStyle(color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Go Back'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final item = widget.manifest.items[_index];

    // Prefer per-item template; fall back to manifest template
    final itemTpl = item.template;
    final globalTpl = widget.manifest.template;
    final layout = (itemTpl['layout'] ?? globalTpl['layout'] ?? '100-0').toString();

    // Text settings
    final textBottom = (itemTpl['textBottom'] ?? globalTpl['textBottom'] ?? '').toString();
    final hex = (itemTpl['textColor'] ?? globalTpl['textColor'])?.toString();
    Color stripColor = Colors.black.withOpacity(0.8);
    if (hex != null && hex.startsWith('#')) {
      try {
        final v = int.parse(hex.substring(1), radix: 16);
        stripColor = Color(0xFF000000 | v);
      } catch (_) {}
    }

    // Prebuild media variants
    final mediaCover = _buildMedia(contain: false);
    final mediaContain = _buildMedia(contain: true);

    Widget body;
    if (layout == '80-20') {
      body = Column(
        children: [
          Expanded(flex: 8, child: mediaCover),
          Expanded(
            flex: 2,
            child: Container(
              color: stripColor,
              alignment: Alignment.centerLeft,
              child: _Marquee(
                text: textBottom.isEmpty ? ' ' : textBottom,
                style: const TextStyle(color: Colors.white, fontSize: 20),
                speed: 30,
                gap: 50,
              ),
            ),
          ),
        ],
      );
    } else if (layout == '30-40-30') {
      // ONLY this layout uses BoxFit.contain for the middle media
      final textTop = (itemTpl['textTop'] ?? globalTpl['textTop'] ?? '').toString();
      body = Column(
        children: [
          Expanded(
            flex: 3,
            child: Container(
              color: stripColor,
              alignment: Alignment.center,
              child: Text(
                textTop,
                style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          Expanded(flex: 4, child: mediaContain), // contain here
          Expanded(
            flex: 3,
            child: Container(
              color: stripColor,
              alignment: Alignment.centerLeft,
              child: _Marquee(
                text: textBottom.isEmpty ? ' ' : textBottom,
                style: const TextStyle(color: Colors.white, fontSize: 20),
                speed: 30,
                gap: 50,
              ),
            ),
          ),
        ],
      );
    } else if (layout == '20-60-20') {
      // Keep this one on contain (your previous setting)
      final textTop = (itemTpl['textTop'] ?? globalTpl['textTop'] ?? '').toString();
      body = Column(
        children: [
          Expanded(
            flex: 3,
            child: Container(
              color: stripColor,
              alignment: Alignment.center,
              child: Text(
                textTop,
                style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          Expanded(flex: 4, child: mediaContain),
          Expanded(
            flex: 3,
            child: Container(
              color: stripColor,
              alignment: Alignment.centerLeft,
              child: _Marquee(
                text: textBottom.isEmpty ? ' ' : textBottom,
                style: const TextStyle(color: Colors.white, fontSize: 20),
                speed: 30,
                gap: 50,
              ),
            ),
          ),
        ],
      );
    } else {
      // '100-0' or anything else -> full screen cover
      body = mediaCover;
    }

    return Scaffold(
      backgroundColor: Colors.black,
      // Auto-hide AppBar: shown on tap, hidden after 5s
      appBar: _showAppBar
          ? AppBar(
        backgroundColor: Colors.black.withOpacity(0.5),
        elevation: 0,
        automaticallyImplyLeading: false,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: _clearIdAndGoToSetup, // ← CHANGED
        ),
        title: const Text('Neo Hive', style: TextStyle(color: Colors.white)),
      )
          : null,
      extendBodyBehindAppBar: true,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _onScreenTap,
        child: Stack(
          children: [
            Positioned.fill(child: body),

            // Seconds chip & OFFLINE badge are hidden per your request

            // Company logo (cached-only)
            Positioned(
              top: -50,
              right: 10,
              child: SafeArea(
                minimum: const EdgeInsets.only(top: 0, right: 0),
                child: _logoWidget(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
