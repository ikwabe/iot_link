/// Whether the user has granted the permissions a feature needs.
enum IotPermissionStatus {
  /// Every permission the feature needs is granted.
  granted,

  /// At least one permission is missing, and asking again can show the
  /// system prompt.
  denied,

  /// At least one permission is missing and the system won't prompt again.
  /// Send the user to the app's settings to change it.
  permanentlyDenied;

  /// Whether the feature can be used.
  bool get isGranted => this == granted;

  /// Parses the value sent by the platform. Unknown values count as [denied].
  static IotPermissionStatus parse(String? value) =>
      values.asNameMap()[value] ?? denied;
}
