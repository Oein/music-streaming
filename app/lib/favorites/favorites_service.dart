import 'package:flutter/foundation.dart';
import '../api/api_client.dart';

class FavoritesService extends ChangeNotifier {
  final ApiClient api;
  final Set<int> _ids = {};
  String? _account;

  FavoritesService(this.api) : _account = api.accountKey {
    api.addListener(_onAuthChanged);
  }

  void _onAuthChanged() {
    final account = api.accountKey;
    if (account == _account) return;
    _account = account;
    _ids.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    api.removeListener(_onAuthChanged);
    super.dispose();
  }

  bool isLiked(int trackId) => _ids.contains(trackId);

  Future<void> load() async {
    if (!api.isLoggedIn) return;
    final account = api.accountKey;
    try {
      final ids = await api.favoriteIds();
      if (account != api.accountKey) return;
      _ids
        ..clear()
        ..addAll(ids);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> toggle(int trackId) async {
    final account = api.accountKey;
    if (_ids.contains(trackId)) {
      _ids.remove(trackId);
      notifyListeners();
      try {
        await api.removeFavorite(trackId);
      } catch (_) {
        if (account != api.accountKey) return;
        _ids.add(trackId);
        notifyListeners();
      }
    } else {
      _ids.add(trackId);
      notifyListeners();
      try {
        await api.addFavorite(trackId);
      } catch (_) {
        if (account != api.accountKey) return;
        _ids.remove(trackId);
        notifyListeners();
      }
    }
  }
}
