/// Phone number helpers. Numbers are stored in E.164 form, e.g. +923001234567.
///
/// Default country is Pakistan (+92): "0300 1234567", "300-1234567",
/// "92 300 1234567" and "0092 300 1234567" all become +923001234567.
class PhoneNumbers {
  PhoneNumbers._();

  static const defaultCountryCode = '92';

  static final _e164 = RegExp(r'^\+[1-9][0-9]{7,14}$');

  static bool isValid(String e164) => _e164.hasMatch(e164);

  /// Returns E.164 or null if it cannot be a real number.
  static String? normalize(String raw, {String countryCode = defaultCountryCode}) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    final plus = s.startsWith('+');
    var digits = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;
    String out;
    if (plus) {
      out = '+$digits';
    } else if (digits.startsWith('00')) {
      out = '+${digits.substring(2)}';
    } else if (digits.startsWith(countryCode) && digits.length >= countryCode.length + 9) {
      out = '+$digits';
    } else if (digits.startsWith('0')) {
      out = '+$countryCode${digits.substring(1)}';
    } else if (digits.length == 10 && countryCode == '92' && digits.startsWith('3')) {
      out = '+92$digits';
    } else {
      out = '+$countryCode$digits';
    }
    return isValid(out) ? out : null;
  }

  /// Firebase Auth needs an email; we derive a private one from the number.
  /// It is never shown to users and nothing is ever sent to it.
  static String authEmail(String e164) => 'p${e164.substring(1)}@phone.raabta.app';

  /// "+923001234567" -> "+92 300 1234567" (simple, PK-friendly grouping).
  static String pretty(String e164) {
    if (e164.startsWith('+92') && e164.length == 13) {
      return '+92 ${e164.substring(3, 6)} ${e164.substring(6)}';
    }
    return e164;
  }
}
