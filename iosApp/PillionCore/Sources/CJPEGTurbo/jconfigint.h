/* Vendored internal configuration for Pillion's embedded libjpeg-turbo 2.1.5.1 compressor. */
#define BUILD "pillion-2.1.5.1"

#undef inline
#define INLINE inline __attribute__((always_inline))
#define THREAD_LOCAL __thread

#define PACKAGE_NAME "libjpeg-turbo"
#define VERSION "2.1.5.1"

#if defined(__LP64__) || defined(_WIN64) || defined(__aarch64__) || defined(__x86_64__)
#define SIZEOF_SIZE_T 8
#else
#define SIZEOF_SIZE_T 4
#endif

#if defined(__clang__) || defined(__GNUC__)
#define HAVE_BUILTIN_CTZL 1
#endif

#if defined(__has_attribute)
#if __has_attribute(fallthrough)
#define FALLTHROUGH __attribute__((fallthrough));
#else
#define FALLTHROUGH
#endif
#else
#define FALLTHROUGH
#endif
