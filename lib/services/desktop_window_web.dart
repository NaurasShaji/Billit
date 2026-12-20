import '../data/database.dart';

/// Browser window sizing belongs to the user agent.
class DesktopWindowService {
  static final instance = DesktopWindowService();

  Future<void> init(KeyValueStore settings, {required String title}) async {}
}
