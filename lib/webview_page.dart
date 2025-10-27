// lib/webview_page.dart (robust offline fallback + connectivity poll + auto-refresh)

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neo_hive_web/loader_page.dart';
import 'package:neo_hive_web/offline_slideshow_page.dart';
import 'offline_cache.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart' as wva;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:io' show InternetAddress;

// --- Webview args include company/date for offline fallback ---
class WebviewArgs {
  // final String url;
  final String companyId;
  final String date;
  final String modeLabel;

  const WebviewArgs(
      // this.url,
      this.companyId,
      this.date, {
        this.modeLabel = 'ONLINE',
      });
}

class WebviewPage extends StatefulWidget {
  static const route = '/web';
  const WebviewPage({super.key});

  @override
  State<WebviewPage> createState() => _WebviewPageState();
}

class _WebviewPageState extends State<WebviewPage> {
  late final WebViewController _controller;
  bool _isLoading = true;
  bool _hadError = false;
  String? _errText;

  late WebviewArgs _args;
  bool _isFallingBack = false;

  bool _showAppBar = false;
  Timer? _hideAppBarTimer;

  // ----------- TIMEOUTS / INTERVALS (adjust to taste) -----------
  static const Duration _kOfflineFallbackAfter = Duration(seconds: 15); // watchdog
  static const Duration _kConnectivityPoll = Duration(seconds: 5);       // poll
  // static const Duration _kAutoRefreshInterval = Duration(seconds: 10);     // refresh

  // Timers
  Timer? _offlineFallbackTimer;
  Timer? _autoRefreshTimer;
  Timer? _connectivityTimer;

  // A flag to indicate a successful/clean page finish (so we can safely cancel watchdog)
  bool _pageCompleted = false;

  @override
  void initState() {
    super.initState();
    _enterFullscreen();
  }

  @override
  void dispose() {
    _cancelWatchdog();
    // _stopAutoRefresh();
    _stopConnectivityPoll();
    _hideAppBarTimer?.cancel();
    _exitFullscreen();
    super.dispose();
  }

  void _enterFullscreen() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _exitFullscreen() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _handleScreenTap() {
    if (!mounted) return;
    setState(() => _showAppBar = true);
    _hideAppBarTimer?.cancel();
    _hideAppBarTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showAppBar = false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _args = ModalRoute.of(context)!.settings.arguments as WebviewArgs;

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            setState(() {
              _isLoading = true;
              _pageCompleted = false;
            });
            _armWatchdog();        // always arm when a load starts
          },
          onPageFinished: (_) async {
            // Mark clean completion & cancel watchdog
            setState(() {
              _isLoading = false;
              _pageCompleted = true;
            });
            _cancelWatchdog();

            // _startAutoRefresh();     // ensure online refresh
            _startConnectivityPoll(); // keep checking connection health
          },
          onWebResourceError: (e) {
            // Any resource failure -> immediate offline fallback
            debugPrint(
              "WebView resource error: ${e.errorType} • ${e.description}",
            );
            _navigateToOfflinePlayer();
          },
        ),
      );
      // ..loadRequest(Uri.parse(_args.url));

    // Android-specific
    final platformController = _controller.platform;
    if (platformController is wva.AndroidWebViewController) {
      (platformController).setMediaPlaybackRequiresUserGesture(false);
      try {
        (platformController as dynamic).setMixedContentMode(2); // Always allow
      } catch (_) {}
    }

    // In case onPageStarted doesn’t fire (e.g., immediate net failure)
    _armWatchdog();
    _startConnectivityPoll();
  }

  // ----------------- Connectivity helpers -----------------
  void _startConnectivityPoll() {
    _connectivityTimer ??= Timer.periodic(_kConnectivityPoll, (_) async {
      if (!mounted || _isFallingBack) return;

      final connected = await _isReallyOnline();
      debugPrint('[NET] heartbeat • online=$connected • loading=$_isLoading');

      // If we are offline AND the page hasn't successfully completed, fallback.
      if (!connected && !_pageCompleted) {
        debugPrint('[NET] offline detected before completion → fallback');
        _navigateToOfflinePlayer();
      }
    });
  }

  void _stopConnectivityPoll() {
    _connectivityTimer?.cancel();
    _connectivityTimer = null;
  }

  Future<bool> _isReallyOnline() async {
    try {
      // 1) quick connectivity hint
      final c = await Connectivity().checkConnectivity();
      if (c == ConnectivityResult.none) return false;

      // 2) DNS proof (works even if captive portals / no HTTP allowed)
      final res = await InternetAddress.lookup('example.com')
          .timeout(const Duration(seconds: 3));
      return res.isNotEmpty && res.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // ---------------- Watchdog helpers ----------------
  void _armWatchdog() {
    _cancelWatchdog();
    _offlineFallbackTimer =
        Timer(_kOfflineFallbackAfter, () {
          if (!_pageCompleted) {
            debugPrint('[WATCHDOG] timeout reached → fallback');
            _navigateToOfflinePlayer();
          }
        });
  }

  void _cancelWatchdog() {
    _offlineFallbackTimer?.cancel();
    _offlineFallbackTimer = null;
  }

  // // ---------------- Auto-refresh helpers ----------------
  // void _startAutoRefresh() {
  //   if (_hadError || _isFallingBack) return;   // only when ONLINE
  //   _autoRefreshTimer ??= Timer.periodic(_kAutoRefreshInterval, (t) async {
  //     if (!mounted) return;
  //     if (_isLoading) return; // don't refresh while another load is in progress
  //     debugPrint('[WEB] Auto-refresh @ ${DateTime.now().toIso8601String()}');
  //     try {
  //       await _controller.reload();
  //       // onPageStarted will set _isLoading=true and arm the watchdog again
  //     } catch (e) {
  //       debugPrint('[WEB] Auto-refresh failed: $e');
  //     }
  //   });
  // }
  //
  // void _stopAutoRefresh() {
  //   _autoRefreshTimer?.cancel();
  //   _autoRefreshTimer = null;
  // }

  // -------------- Offline fallback navigation --------------
  Future<void> _navigateToOfflinePlayer() async {
    if (_isFallingBack || !mounted) return;
    setState(() => _isFallingBack = true);

    _cancelWatchdog();
    // _stopAutoRefresh();
    _stopConnectivityPoll();

    final manifest = await loadMostRecentCached(_args.companyId);
    if (!mounted) return;

    if (manifest != null) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => OfflineSlideshowPage(
            manifest: manifest,
            modeLabel: 'OFFLINE (Fallback)',
          ),
        ),
      );
    } else {
      setState(() {
        _hadError = true;
        _isLoading = false;
        _errText = "Connection lost and no offline data is available.";
      });
    }
  }

  // Reload = go back to LoaderPage to re-decide online/offline
  Future<void> _reload() {
    _cancelWatchdog();
    // _stopAutoRefresh();
    _stopConnectivityPoll();
    return Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) =>
            LoaderPage(companyId: _args.companyId, date: _args.date),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _showAppBar
          ? AppBar(
        backgroundColor: Colors.black.withOpacity(0.4),
        elevation: 0,
        automaticallyImplyLeading: false,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
      )
          : null,
      extendBodyBehindAppBar: true,
      body: GestureDetector(
        onTap: _handleScreenTap,
        child: Stack(
          children: [
            if (!_hadError) WebViewWidget(controller: _controller),
            if (_hadError)
              Container(
                color: Colors.black87,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.wifi_off, size: 56, color: Colors.white70),
                        const SizedBox(height: 12),
                        Text(
                          _errText ?? 'Failed to load content',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _reload,
                          child: const Text('Retry Connection'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Mode banner (ONLINE here; the offline page shows its own banner)
            Positioned(
              left: 12,
              top: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.green.shade600,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _args.modeLabel,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ),

            if (_isLoading) const Center(child: CircularProgressIndicator()),
          ],
        ),
      ),
    );
  }
}
