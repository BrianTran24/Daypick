import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// A new random identifier, in the same UUID format the Mac app writes.
String newId() => _uuid.v4();
