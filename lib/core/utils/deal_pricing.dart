double _roundedCents(BigInt numerator, BigInt denominator) {
  final cents = (numerator * BigInt.two + denominator) ~/
      (denominator * BigInt.two);
  return cents.toDouble() / 100;
}

/// Calculates percentage savings in cents, rounding half up like PostgreSQL.
double percentageSavings(
  double amount,
  double percentage, {
  int quantity = 1,
  int quantityDivisor = 1,
}) {
  if (!amount.isFinite ||
      !percentage.isFinite ||
      amount < 0 ||
      percentage < 0 ||
      quantity < 0 ||
      quantityDivisor <= 0) {
    throw ArgumentError('Invalid percentage pricing inputs.');
  }
  final match = RegExp(r'^(\d+)(?:\.(\d+))?(?:e([+-]?\d+))?$')
      .firstMatch(percentage.toString());
  if (match == null) {
    throw FormatException('Invalid percentage: $percentage');
  }
  final decimals = match.group(2) ?? '';
  var numerator = BigInt.parse('${match.group(1)}$decimals');
  final scale = decimals.length - int.parse(match.group(3) ?? '0');
  var denominator = BigInt.one;
  if (scale > 0) {
    denominator = BigInt.from(10).pow(scale);
  } else if (scale < 0) {
    numerator *= BigInt.from(10).pow(-scale);
  }
  numerator *= BigInt.from((amount * 100).round()) * BigInt.from(quantity);
  denominator *= BigInt.from(100 * quantityDivisor);
  return _roundedCents(numerator, denominator);
}

double quantityPrice(double amount, {required int quantity, int divisor = 1}) {
  if (!amount.isFinite || amount < 0 || quantity < 0 || divisor <= 0) {
    throw ArgumentError('Invalid quantity pricing inputs.');
  }
  return _roundedCents(
    BigInt.from((amount * 100).round()) * BigInt.from(quantity),
    BigInt.from(divisor),
  );
}
