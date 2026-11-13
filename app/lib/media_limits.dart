/// File sizes are disk/stream budgets, not allocations. Decoded image/video
/// limits remain in the native validators.
const maxMediaBytes = 4 * 1024 * 1024 * 1024;
const mediaOutputReserve = 256 * 1024 * 1024;

int mediaOutputBudget(int inputBytes) =>
    inputBytes > mediaOutputReserve ? inputBytes : mediaOutputReserve;
