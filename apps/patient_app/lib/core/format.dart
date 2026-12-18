import 'package:intl/intl.dart';

/// Money is always integer minor units (paise) end to end; formatted only at the edge.
String formatMoney(int minor, String currency) {
  final symbol = currency == 'INR' ? '₹' : '$currency ';
  final major = minor / 100;
  final hasFraction = minor % 100 != 0;
  return NumberFormat.currency(locale: 'en_IN', symbol: symbol, decimalDigits: hasFraction ? 2 : 0).format(major);
}

String formatTime(DateTime t) => DateFormat('h:mm a').format(t.toLocal());
String formatDayLong(DateTime t) => DateFormat('EEE, d MMM').format(t.toLocal());
String formatDateTime(DateTime t) => DateFormat('EEE, d MMM · h:mm a').format(t.toLocal());

/// YYYY-MM-DD for the device's calendar day (what the slots endpoint expects as `from`).
String ymd(DateTime t) => DateFormat('yyyy-MM-dd').format(t);

DateTime dayOnly(DateTime t) {
  final l = t.toLocal();
  return DateTime(l.year, l.month, l.day);
}
