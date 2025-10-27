// lib/setup_page.dart

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'loader_page.dart';

class SetupPage extends StatefulWidget {
  static const route = '/setup';
  const SetupPage({super.key});

  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  final _formKey = GlobalKey<FormState>();
  final _idCtrl = TextEditingController();
  bool _loading = false;
  bool _autoNavigated = false;

  @override
  void initState() {
    super.initState();
    _maybeAutoGo();
  }

  Future<void> _maybeAutoGo() async {
    final prefs = await SharedPreferences.getInstance();
    final lastId = prefs.getString('company_id');

    if (lastId != null && lastId.isNotEmpty) {
      // Prefill for completeness (won’t be visible long)
      _idCtrl.text = lastId;

      // Jump to LoaderPage on next frame to avoid setState-in-build issues
      _autoNavigated = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => LoaderPage(
              companyId: lastId,
              date: _todayYmd(),
            ),
          ),
        );
      });
    } else {
      // No saved ID — stay on page for manual entry
      _idCtrl.text = '';
    }
  }

  String _todayYmd() {
    final now = DateTime.now();
    final mm = now.month.toString().padLeft(2, '0');
    final dd = now.day.toString().padLeft(2, '0');
    return '${now.year}-$mm-$dd';
  }

  Future<void> _proceed() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _loading = true);

    final companyId = _idCtrl.text.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('company_id', companyId);

    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => LoaderPage(
          companyId: companyId,
          date: _todayYmd(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Quick splash while we decide whether to auto-navigate
    if (_autoNavigated) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Neo Hive Setup')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              const SizedBox(height: 12),
              TextFormField(
                controller: _idCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Company ID',
                  hintText: 'e.g., 1001',
                  border: OutlineInputBorder(),
                ),
                validator: (v) {
                  final s = (v ?? '').trim();
                  if (s.isEmpty) return 'Please enter a company_id';
                  if (!RegExp(r'^\d+$').hasMatch(s)) {
                    return 'Digits only (e.g., 1001)';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _loading ? null : _proceed,
                  child: _loading
                      ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                      : const Text('Continue'),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Tip: open once while online to cache the day’s slideshow for offline playback.',
                style: TextStyle(color: Colors.black54),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
