import 'media_limits.dart';

const mebibyte = 1024 * 1024;

class CompanionLimits {
  const CompanionLimits({
    this.quotaBytes = 0,
    this.reserveBytes = 32 * mebibyte,
  });
  final int quotaBytes;
  final int reserveBytes;

  void validate() {
    if (quotaBytes < 0 ||
        quotaBytes > maxMediaBytes ||
        reserveBytes < 0 ||
        reserveBytes > maxMediaBytes ||
        quotaBytes % mebibyte != 0 ||
        reserveBytes % mebibyte != 0) {
      throw const FormatException('Недопустимая квота или резерв хранилища');
    }
  }
}
