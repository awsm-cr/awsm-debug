template <typename T> struct Stack {
  T items[16];
  int size = 0;
  __attribute__((always_inline)) void push(T item) { items[size++] = item; }
  __attribute__((always_inline)) T pop() { return items[--size]; }
};

namespace math {
__attribute__((noinline)) int divide(int a, int b) { return a / b; }

static inline __attribute__((always_inline)) int clamp(int x) {
  if (x > 100) __builtin_trap();
  return x;
}
} // namespace math

extern "C" __attribute__((export_name("run"))) int run(int n) {
  Stack<int> stack;
  for (int i = 0; i < n; i++) stack.push(math::clamp(i * i));
  int sum = 0;
  while (stack.size) sum += math::divide(stack.pop(), n - 3);
  return sum;
}

// Removed by the linker.
__attribute__((noinline)) int unused(int x) { return x * 7; }
