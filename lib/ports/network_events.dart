import '../sync/sync_planner.dart';

/// A stream of conservative network classifications.
abstract interface class NetworkEvents {
  Stream<NetworkKind> watch();
}
