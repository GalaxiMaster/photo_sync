import 'package:flutter/services.dart';

/// Describes one setting: where it lives, how it's encoded, and how the
/// settings page presents it. Declare instances in `AppSettings`.
sealed class Setting<T> {
  const Setting({
    required this.key,
    required this.category,
    this.subcategory,
    required this.title,
    required this.description,
    required this.defaultValue,
    required this.decode,
    required this.encode,
    this.secret = false,
  });

  /// Unique storage key.
  final String key;

  final String category;
  final String? subcategory;
  final String title;
  final String description;

  /// Used when nothing is stored, or the stored value can't be decoded.
  final T defaultValue;

  final T Function(String raw) decode;
  final String Function(T value) encode;

  /// Stored in secure storage instead of the database.
  final bool secret;

  String get defaultText => encode(defaultValue);

  /// Turns a stored string (or null) into a value, never throwing.
  T read(String? raw) {
    if (raw == null) return defaultValue;
    try {
      return decode(raw);
    } on FormatException {
      return defaultValue;
    }
  }
}

String _same(String v) => v;
String _intToString(int v) => v.toString();

/// A single-line text field.
final class StringSetting extends Setting<String> {
  const StringSetting({
    required super.key,
    required super.category,
    super.subcategory,
    required super.title,
    required super.description,
    super.defaultValue = '',
    super.secret = false,
    this.keyboardType,
  }) : super(decode: _same, encode: _same);

  final TextInputType? keyboardType;
}

/// A whole-number slider from [min] to [max], shown as a percentage.
final class PercentSetting extends Setting<int> {
  const PercentSetting({
    required super.key,
    required super.category,
    super.subcategory,
    required super.title,
    required super.description,
    super.defaultValue = 100,
    this.min = 50,
    this.max = 100,
  }) : super(decode: int.parse, encode: _intToString, secret: false);

  final int min;
  final int max;

  @override
  int read(String? raw) => super.read(raw).clamp(min, max).toInt();
}