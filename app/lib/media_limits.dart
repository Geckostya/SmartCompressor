/// Signed 64-bit filesystem/protocol representation, not a product size cap.
/// Admission uses available disk and native decoding uses available memory.
const maxMediaBytes = 0x7fffffffffffffff;
// One byte keeps the additive reservation field compatible with older peers.
const mediaOutputReserve = 1;

int mediaOutputBudget(int inputBytes) => inputBytes;

int addMediaBytes(int left, int right) =>
    left > maxMediaBytes - right ? maxMediaBytes : left + right;
