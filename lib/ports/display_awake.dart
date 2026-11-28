/// Prevents automatic screen timeout while a foreground operation is active.
abstract interface class DisplayAwake {
  Future<void> setEnabled(bool enabled);
}
