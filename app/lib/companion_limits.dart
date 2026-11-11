const mebibyte = 1024 * 1024;

class CompanionLimits {
  const CompanionLimits({
    this.quotaBytes = 1024 * mebibyte,
    this.reserveBytes = 32 * mebibyte,
  });
  final int quotaBytes;
  final int reserveBytes;

  void validate() {
    if (quotaBytes < 512 * mebibyte ||
        quotaBytes > 1048576 * mebibyte ||
        reserveBytes < 16 * mebibyte ||
        reserveBytes > 4096 * mebibyte ||
        quotaBytes % mebibyte != 0 ||
        reserveBytes % mebibyte != 0) {
      throw const FormatException('Недопустимая квота или резерв хранилища');
    }
  }
}
