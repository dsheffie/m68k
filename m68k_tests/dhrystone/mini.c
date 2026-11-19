/* The little libc the freestanding Dhrystone image needs (no OS on the core).
 *
 * printf writes into __console[] in memory.  The end-of-run memory compare
 * against the 68040 reference checks it.  scanf answers Dhrystone's "number
 * of runs" prompt with RUNS.  time() is always 0, so Dhrystone prints
 * "Measured time too small" and skips its floating-point report: time the run
 * with the simulator's total_cycle instead.  malloc is a bump allocator over
 * the memory after .bss.
 */
#include <stdarg.h>
#include <stddef.h>

#ifndef RUNS
#define RUNS 100
#endif

volatile int __exit_code;
char __console[8192];
int __console_len;

extern char __heap_start[];
static char *heap = __heap_start;

void *malloc(size_t n) {
  char *p = heap;
  heap += (n + 3) & ~(size_t)3;
  return p;
}
void free(void *p) { (void)p; }

void *memcpy(void *d, const void *s, size_t n) {
  char *dp = d;
  const char *sp = s;
  while(n--) *dp++ = *sp++;
  return d;
}
void *memmove(void *d, const void *s, size_t n) {
  char *dp = d;
  const char *sp = s;
  if(dp < sp) {
    while(n--) *dp++ = *sp++;
  } else {
    dp += n;
    sp += n;
    while(n--) *--dp = *--sp;
  }
  return d;
}
void *memset(void *d, int c, size_t n) {
  char *dp = d;
  while(n--) *dp++ = (char)c;
  return d;
}
char *strcpy(char *d, const char *s) {
  char *r = d;
  while((*d++ = *s++)) {
  }
  return r;
}
int strcmp(const char *a, const char *b) {
  while(*a && *a == *b) {
    a++;
    b++;
  }
  return (unsigned char)*a - (unsigned char)*b;
}
size_t strlen(const char *s) {
  size_t n = 0;
  while(s[n]) n++;
  return n;
}

long time(long *t) {
  if(t) *t = 0;
  return 0;
}

int putchar(int c) {
  if(__console_len < (int)sizeof __console) __console[__console_len++] = (char)c;
  return c;
}
static void puts_n(const char *s) {
  while(*s) putchar(*s++);
}
static void put_num(unsigned long v, int neg, int base, int width, char pad) {
  char b[24];
  int n = 0;
  do {
    int d = (int)(v % (unsigned)base);
    b[n++] = (char)(d < 10 ? '0' + d : 'a' + d - 10);
    v /= (unsigned)base;
  } while(v);
  if(neg) b[n++] = '-';
  while(n < width--) putchar(pad);
  while(n) putchar(b[--n]);
}
int puts(const char *s) {
  puts_n(s);
  putchar('\n');
  return 0;
}

/* %d %i %u %x %c %s %%, with an optional 0 flag, width and l modifier.
 * Anything else (Dhrystone's %f, which it never reaches) is printed as is. */
int printf(const char *f, ...) {
  va_list ap;
  va_start(ap, f);
  for(; *f; f++) {
    if(*f != '%') {
      putchar(*f);
      continue;
    }
    const char *start = f++;
    char pad = ' ';
    int width = 0;
    if(*f == '0') {
      pad = '0';
      f++;
    }
    while(*f >= '0' && *f <= '9') width = width * 10 + (*f++ - '0');
    if(*f == 'l') f++;
    switch(*f) {
    case 'd':
    case 'i': {
      long v = va_arg(ap, long);
      put_num(v < 0 ? -(unsigned long)v : (unsigned long)v, v < 0, 10, width, pad);
      break;
    }
    case 'u': put_num(va_arg(ap, unsigned long), 0, 10, width, pad); break;
    case 'x': put_num(va_arg(ap, unsigned long), 0, 16, width, pad); break;
    case 'c': putchar(va_arg(ap, int)); break;
    case 's': puts_n(va_arg(ap, const char *)); break;
    case '%': putchar('%'); break;
    default:
      while(start <= f && *start) putchar(*start++);
      if(!*f) f--;
      break;
    }
  }
  va_end(ap);
  return 0;
}

/* Dhrystone's only input: scanf("%d", &n) for the number of runs */
int scanf(const char *f, ...) {
  va_list ap;
  va_start(ap, f);
  int *p = va_arg(ap, int *);
  *p = RUNS;
  va_end(ap);
  return 1;
}
/* glibc's <stdio.h> (the cross gcc's headers) renames scanf to this */
int __isoc99_scanf(const char *f, ...) __attribute__((alias("scanf")));
