/* Part of stick-test.sh: a program that has 64 characters in the processor's registers, and
 * nowhere else. It reads them, forgets them in its own memory, and waits. The kernel writes
 * its registers into memory whenever another program gets the processor.
 *
 *   cc -O1 -static -nostdlib -ffreestanding -fno-stack-protector stick-test-holds.c
 */
static long call(long number, long a, long b, long c) {
    long result;
    __asm__ volatile("syscall" : "=a"(result) : "a"(number), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
    return result;
}

static char text[64] __attribute__((aligned(16)));

void _start(void) {
    long have = 0, got;
    while (have < 64 && (got = call(0 /* read */, 0, (long)text + have, 64 - have)) > 0) have += got;
    __asm__ volatile(
        "movaps (%0), %%xmm0; movaps 16(%0), %%xmm1; movaps 32(%0), %%xmm2; movaps 48(%0), %%xmm3;"
        "xorps %%xmm4, %%xmm4;"
        "movaps %%xmm4, (%0); movaps %%xmm4, 16(%0); movaps %%xmm4, 32(%0); movaps %%xmm4, 48(%0)"
        : : "r"(text) : "xmm0", "xmm1", "xmm2", "xmm3", "xmm4", "memory");
    for (;;) call(34 /* pause */, 0, 0, 0);
}
