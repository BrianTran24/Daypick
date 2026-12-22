/// An error whose message is written for the user and is safe to display as-is.
class AppError implements Exception {
  AppError(this.message);
  final String message;
  @override
  String toString() => message;
}

const incompatibleData = 'The story data is incomplete or in an incompatible format. The operation was stopped.';

/// Throws an [AppError] with [message] unless [ok].
void check(bool ok, [String message = incompatibleData]) {
  if (!ok) throw AppError(message);
}
