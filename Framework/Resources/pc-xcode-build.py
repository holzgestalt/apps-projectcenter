"""ProjectCenter's built-in GNUstep compiler for PBX native targets.

All project inputs come from project.pbxproj and its referenced xcconfig/source/
resource files. No source GNUmakefile, sidecar or application build script is read.
The installed appearance provider may supply SDK compatibility hooks.
"""
import argparse
import concurrent.futures
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading


# MSYS2's python on Windows (ProjectCenter runs it so, see PCXcodeProject.m):
# ProjectCenter, a native program, passes and expects Windows paths, while the
# script works with MSYS2's, and products are .exe files.
WINDOWS = sys.platform in ('cygwin', 'msys')


# The GNUstep options of the target that is built (the GNUstep section of its
# Build Settings): a build setting set to YES and the compiler flags it adds,
# for that target and every target it depends on.
GNUSTEP_OPTIONS = {
    'GNUSTEP_SUPPRESS_NON_PORTABLE_CODE_WARNINGS': ['-DGS_SUPPRESS_NON_PORTABLE_CODE_WARNINGS'],
}


# Apple's TargetConditionals.h, which Xcode projects import (often in their
# prefix header) and GNUstep doesn't have: a GNUstep build is no Apple
# platform. It comes after every other include folder (-idirafter), so a
# theme's or the system's own header is used where there is one.
TARGET_CONDITIONALS = """\
/* TargetConditionals.h for GNUstep: written by ProjectCenter's compiler. */
#ifndef PC_TARGET_CONDITIONALS_H
#define PC_TARGET_CONDITIONALS_H
#ifndef TARGET_OS_MAC
#define TARGET_OS_MAC 0
#endif
#ifndef TARGET_OS_OSX
#define TARGET_OS_OSX 0
#endif
#ifndef TARGET_OS_IPHONE
#define TARGET_OS_IPHONE 0
#endif
#ifndef TARGET_OS_IOS
#define TARGET_OS_IOS 0
#endif
#ifndef TARGET_OS_MACCATALYST
#define TARGET_OS_MACCATALYST 0
#endif
#ifndef TARGET_OS_TV
#define TARGET_OS_TV 0
#endif
#ifndef TARGET_OS_WATCH
#define TARGET_OS_WATCH 0
#endif
#ifndef TARGET_OS_VISION
#define TARGET_OS_VISION 0
#endif
#ifndef TARGET_OS_EMBEDDED
#define TARGET_OS_EMBEDDED 0
#endif
#ifndef TARGET_OS_SIMULATOR
#define TARGET_OS_SIMULATOR 0
#endif
#ifndef TARGET_IPHONE_SIMULATOR
#define TARGET_IPHONE_SIMULATOR 0
#endif
#ifndef TARGET_OS_LINUX
#if defined(__linux__)
#define TARGET_OS_LINUX 1
#else
#define TARGET_OS_LINUX 0
#endif
#endif
#ifndef TARGET_OS_WIN32
#if defined(_WIN32)
#define TARGET_OS_WIN32 1
#else
#define TARGET_OS_WIN32 0
#endif
#endif
#ifndef TARGET_OS_WINDOWS
#define TARGET_OS_WINDOWS TARGET_OS_WIN32
#endif
#ifndef TARGET_OS_UNIX
#define TARGET_OS_UNIX (!TARGET_OS_WIN32)
#endif
#ifndef TARGET_CPU_ARM64
#if defined(__aarch64__)
#define TARGET_CPU_ARM64 1
#else
#define TARGET_CPU_ARM64 0
#endif
#endif
#ifndef TARGET_CPU_X86_64
#if defined(__x86_64__)
#define TARGET_CPU_X86_64 1
#else
#define TARGET_CPU_X86_64 0
#endif
#endif
#ifndef TARGET_RT_64_BIT
#if defined(__LP64__) || defined(_WIN64)
#define TARGET_RT_64_BIT 1
#else
#define TARGET_RT_64_BIT 0
#endif
#endif
#ifndef TARGET_RT_LITTLE_ENDIAN
#define TARGET_RT_LITTLE_ENDIAN (__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
#endif
#ifndef TARGET_RT_BIG_ENDIAN
#define TARGET_RT_BIG_ENDIAN (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
#endif
#endif
"""


# Apple's sys/xattr.h calls, getxattr(path, name, value, size, position,
# options) and the like, on Linux, whose calls have no position or options.
SYS_XATTR = """\
/* sys/xattr.h for GNUstep: written by ProjectCenter's compiler.
 * Xcode projects call extended attributes the way macOS has them, with a
 * position and options (getxattr(path, name, value, size, 0, 0)).  On
 * Linux this wraps the C library's calls so that those calls work:
 * XATTR_NOFOLLOW uses the l... call, XATTR_CREATE and XATTR_REPLACE have
 * macOS's values, and a name without a Linux namespace (user., trusted.,
 * security., system.) is kept in user., the one a program may write.
 * listxattr gives those names back without user.  Calls with Linux's
 * arguments still work.
 */
#ifndef PC_SYS_XATTR_H
#define PC_SYS_XATTR_H
#include_next <sys/xattr.h>
#if defined(__linux__)
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

#ifndef ENOATTR
#define ENOATTR ENODATA
#endif
#undef XATTR_CREATE
#undef XATTR_REPLACE
#define XATTR_NOFOLLOW 0x0001
#define XATTR_CREATE 0x0002
#define XATTR_REPLACE 0x0004
#define XATTR_NOSECURITY 0x0008
#define XATTR_NODEFAULT 0x0010
#define XATTR_SHOWCOMPRESSION 0x0020
#define XATTR_MAXNAMELEN 127
#define XATTR_FINDERINFO_NAME "com.apple.FinderInfo"
#define XATTR_RESOURCEFORK_NAME "com.apple.ResourceFork"

/* The Linux name of name in buffer, which holds 262 bytes, or NULL with
 * errno set when name is too long.
 */
static inline const char *
pc_xattr_name(const char *name, char *buffer)
{
  size_t length;

  if (name == NULL
    || strncmp(name, "user.", 5) == 0 || strncmp(name, "trusted.", 8) == 0
    || strncmp(name, "security.", 9) == 0 || strncmp(name, "system.", 7) == 0)
    {
      return name;
    }
  length = strlen(name);
  if (length > 256)
    {
      errno = ERANGE;
      return NULL;
    }
  memcpy(buffer, "user.", 5);
  memcpy(buffer + 5, name, length + 1);
  return buffer;
}

/* macOS's options for setxattr as Linux's flags. */
static inline int
pc_xattr_flags(int options)
{
  return ((options & 0x0002) ? 1 : 0) | ((options & 0x0004) ? 2 : 0);
}

/* Only a resource fork has a position, and Linux files have none. */
static inline int
pc_xattr_position(u_int32_t position)
{
  if (position != 0)
    {
      errno = EINVAL;
      return 0;
    }
  return 1;
}

static inline ssize_t
pc_getxattr6(const char *path, const char *name, void *value, size_t size,
  u_int32_t position, int options)
{
  char buffer[262];

  if (!pc_xattr_position(position)
    || (name = pc_xattr_name(name, buffer)) == NULL)
    return -1;
  return (options & XATTR_NOFOLLOW) ? (lgetxattr)(path, name, value, size)
    : (getxattr)(path, name, value, size);
}

static inline ssize_t
pc_getxattr4(const char *path, const char *name, void *value, size_t size)
{
  return (getxattr)(path, name, value, size);
}

static inline ssize_t
pc_fgetxattr6(int fd, const char *name, void *value, size_t size,
  u_int32_t position, int options)
{
  char buffer[262];

  (void)options;
  if (!pc_xattr_position(position)
    || (name = pc_xattr_name(name, buffer)) == NULL)
    return -1;
  return (fgetxattr)(fd, name, value, size);
}

static inline ssize_t
pc_fgetxattr4(int fd, const char *name, void *value, size_t size)
{
  return (fgetxattr)(fd, name, value, size);
}

static inline int
pc_setxattr6(const char *path, const char *name, const void *value,
  size_t size, u_int32_t position, int options)
{
  char buffer[262];

  if (!pc_xattr_position(position)
    || (name = pc_xattr_name(name, buffer)) == NULL)
    return -1;
  return (options & XATTR_NOFOLLOW)
    ? (lsetxattr)(path, name, value, size, pc_xattr_flags(options))
    : (setxattr)(path, name, value, size, pc_xattr_flags(options));
}

static inline int
pc_setxattr5(const char *path, const char *name, const void *value,
  size_t size, int flags)
{
  return (setxattr)(path, name, value, size, flags);
}

static inline int
pc_fsetxattr6(int fd, const char *name, const void *value, size_t size,
  u_int32_t position, int options)
{
  char buffer[262];

  if (!pc_xattr_position(position)
    || (name = pc_xattr_name(name, buffer)) == NULL)
    return -1;
  return (fsetxattr)(fd, name, value, size, pc_xattr_flags(options));
}

static inline int
pc_fsetxattr5(int fd, const char *name, const void *value, size_t size,
  int flags)
{
  return (fsetxattr)(fd, name, value, size, flags);
}

static inline int
pc_removexattr3(const char *path, const char *name, int options)
{
  char buffer[262];

  if ((name = pc_xattr_name(name, buffer)) == NULL)
    return -1;
  return (options & XATTR_NOFOLLOW) ? (lremovexattr)(path, name)
    : (removexattr)(path, name);
}

static inline int
pc_removexattr2(const char *path, const char *name)
{
  return (removexattr)(path, name);
}

static inline int
pc_fremovexattr3(int fd, const char *name, int options)
{
  char buffer[262];

  (void)options;
  if ((name = pc_xattr_name(name, buffer)) == NULL)
    return -1;
  return (fremovexattr)(fd, name);
}

static inline int
pc_fremovexattr2(int fd, const char *name)
{
  return (fremovexattr)(fd, name);
}

/* Copies the names in raw, which is length bytes, to list, which holds
 * size bytes, without user. in front of them; a NULL list only counts.
 */
static inline ssize_t
pc_xattr_list(char *raw, ssize_t length, char *list, size_t size)
{
  ssize_t used = 0;
  ssize_t i = 0;

  while (i < length)
    {
      const char *name = raw + i;
      size_t n = strlen(name) + 1;

      i += n;
      if (strncmp(name, "user.", 5) == 0)
	{
	  name += 5;
	  n -= 5;
	}
      if (list != NULL)
	{
	  if ((size_t)used + n > size)
	    {
	      errno = ERANGE;
	      return -1;
	    }
	  memcpy(list + used, name, n);
	}
      used += n;
    }
  return used;
}

static inline ssize_t
pc_listxattr4(const char *path, char *list, size_t size, int options)
{
  int nofollow = (options & XATTR_NOFOLLOW) != 0;
  ssize_t length;
  ssize_t used;
  char *raw;

  length = nofollow ? (llistxattr)(path, NULL, 0) : (listxattr)(path, NULL, 0);
  if (length <= 0)
    return length;
  if ((raw = (char *)malloc(length)) == NULL)
    return -1;
  length = nofollow ? (llistxattr)(path, raw, length)
    : (listxattr)(path, raw, length);
  used = (length < 0) ? -1 : pc_xattr_list(raw, length, list, size);
  free(raw);
  return used;
}

static inline ssize_t
pc_listxattr3(const char *path, char *list, size_t size)
{
  return (listxattr)(path, list, size);
}

static inline ssize_t
pc_flistxattr4(int fd, char *list, size_t size, int options)
{
  ssize_t length;
  ssize_t used;
  char *raw;

  (void)options;
  length = (flistxattr)(fd, NULL, 0);
  if (length <= 0)
    return length;
  if ((raw = (char *)malloc(length)) == NULL)
    return -1;
  length = (flistxattr)(fd, raw, length);
  used = (length < 0) ? -1 : pc_xattr_list(raw, length, list, size);
  free(raw);
  return used;
}

static inline ssize_t
pc_flistxattr3(int fd, char *list, size_t size)
{
  return (flistxattr)(fd, list, size);
}

/* Each call takes macOS's arguments or Linux's: the number of arguments
 * picks the function.
 */
#define PC_XATTR_PICK(_1, _2, _3, _4, _5, _6, NAME, ...) NAME
#define getxattr(...) PC_XATTR_PICK(__VA_ARGS__, pc_getxattr6, , pc_getxattr4, , , )(__VA_ARGS__)
#define fgetxattr(...) PC_XATTR_PICK(__VA_ARGS__, pc_fgetxattr6, , pc_fgetxattr4, , , )(__VA_ARGS__)
#define setxattr(...) PC_XATTR_PICK(__VA_ARGS__, pc_setxattr6, pc_setxattr5, , , , )(__VA_ARGS__)
#define fsetxattr(...) PC_XATTR_PICK(__VA_ARGS__, pc_fsetxattr6, pc_fsetxattr5, , , , )(__VA_ARGS__)
#define listxattr(...) PC_XATTR_PICK(__VA_ARGS__, , , pc_listxattr4, pc_listxattr3, , )(__VA_ARGS__)
#define flistxattr(...) PC_XATTR_PICK(__VA_ARGS__, , , pc_flistxattr4, pc_flistxattr3, , )(__VA_ARGS__)
#define removexattr(...) PC_XATTR_PICK(__VA_ARGS__, , , , pc_removexattr3, pc_removexattr2, )(__VA_ARGS__)
#define fremovexattr(...) PC_XATTR_PICK(__VA_ARGS__, , , , pc_fremovexattr3, pc_fremovexattr2, )(__VA_ARGS__)

#endif /* __linux__ */
#endif /* PC_SYS_XATTR_H */
"""


STDIO = """\
/* Make GNUstep's BSD line reader available to C targets. */
#pragma GCC system_header
#include_next <stdio.h>
#if defined(__linux__) && __has_include(<GNUstepBase/GSStdio.h>)
#include <GNUstepBase/GSStdio.h>
#endif
"""


# macOS's limits.h has BSD's SIZE_T_MAX, which glibc calls SIZE_MAX.
LIMITS = """\
/* limits.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <limits.h>
#if defined(__linux__) && !defined(SIZE_T_MAX)
#define SIZE_T_MAX __SIZE_MAX__
#endif
/* Linux's limits are the kernel's: the longest argument or environment
 * string, and macOS's most files a process can open. */
#if defined(__linux__) && !defined(ARG_MAX)
#define ARG_MAX 131072
#endif
#if defined(__linux__) && !defined(OPEN_MAX)
#define OPEN_MAX 10240
#endif
"""


# BSD's digittoint, which macOS's ctype.h has and glibc's doesn't.
CTYPE = """\
/* ctype.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <ctype.h>
#if defined(__linux__) && !defined(PC_CTYPE_H)
#define PC_CTYPE_H
/* The value of a hexadecimal digit, 0 for anything else. */
static inline int
digittoint(int c)
{
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return 0;
}
#endif
"""


# macOS's dirname_r and basename_r, which write into a buffer of MAXPATHLEN
# bytes instead of changing their argument.
LIBGEN = """\
/* libgen.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <libgen.h>
#if defined(__linux__) && !defined(PC_LIBGEN_H)
#define PC_LIBGEN_H
#include <errno.h>
#include <limits.h>
#include <string.h>

static inline char *
pc_libgen_r(const char *path, char *buffer, char *(*function)(char *))
{
  char copy[PATH_MAX];
  size_t length = path ? strlen(path) : 0;
  char *result;

  if (length >= sizeof(copy))
    {
      errno = ENAMETOOLONG;
      return NULL;
    }
  memcpy(copy, path ? path : "", length + 1);
  result = function(copy);
  length = strlen(result);
  if (length >= PATH_MAX)
    {
      errno = ENAMETOOLONG;
      return NULL;
    }
  memmove(buffer, result, length + 1);
  return buffer;
}

static inline char *
pc_dirname(char *path)
{
  return dirname(path);
}

static inline char *
pc_basename(char *path)
{
  /* POSIX's basename, which libgen.h defines as a macro on glibc. */
  return basename(path);
}

static inline char *
dirname_r(const char *path, char *buffer)
{
  return pc_libgen_r(path, buffer, pc_dirname);
}

static inline char *
basename_r(const char *path, char *buffer)
{
  return pc_libgen_r(path, buffer, pc_basename);
}
#endif
"""


# BSD's getprogname, which glibc has as program_invocation_short_name.
STDLIB = """\
/* stdlib.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <stdlib.h>
#if defined(__linux__) && !defined(PC_STDLIB_H)
#define PC_STDLIB_H
#ifdef __cplusplus
extern "C" {
#endif
extern char *program_invocation_short_name;
#ifdef __cplusplus
}
#endif

static inline const char *
getprogname(void)
{
  return program_invocation_short_name;
}
#endif
"""


# The BSD names of struct stat's times, which glibc calls st_atim and so on.
SYS_STAT = """\
/* sys/stat.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <sys/stat.h>
#if defined(__linux__) && !defined(PC_SYS_STAT_H)
#define PC_SYS_STAT_H
#define st_atimespec st_atim
#define st_mtimespec st_mtim
#define st_ctimespec st_ctim
#endif
"""


# macOS's malloc_size and malloc_good_size, from glibc's malloc_usable_size.
MALLOC = """\
/* malloc/malloc.h for GNUstep: written by ProjectCenter's compiler. */
#pragma once
#include <stddef.h>
#if defined(__linux__)
#include <malloc.h>

static inline size_t
malloc_size(const void *ptr)
{
  return malloc_usable_size((void *)ptr);
}

static inline size_t
malloc_good_size(size_t size)
{
  return size;
}
#endif
"""


# CommonCrypto's MD5, SHA-1 and SHA-256 digests, which macOS's libSystem
# has, written out here so that nothing more need be linked.
COMMON_DIGEST = """\
/* CommonCrypto/CommonDigest.h for GNUstep: written by ProjectCenter's compiler. */
#pragma once
#if defined(__linux__)
#include <stdint.h>
#include <string.h>

typedef uint32_t CC_LONG;
typedef uint64_t CC_LONG64;

#define CC_MD5_DIGEST_LENGTH 16
#define CC_MD5_BLOCK_BYTES 64
#define CC_SHA1_DIGEST_LENGTH 20
#define CC_SHA1_BLOCK_BYTES 64
#define CC_SHA224_DIGEST_LENGTH 28
#define CC_SHA256_DIGEST_LENGTH 32
#define CC_SHA256_BLOCK_BYTES 64

/* The state of one digest: its words, the bytes not yet hashed and the
 * length so far. */
typedef struct {
  uint32_t h[8];
  unsigned char block[64];
  uint64_t length;
} PC_CC_CTX;

typedef PC_CC_CTX CC_MD5_CTX;
typedef PC_CC_CTX CC_SHA1_CTX;
typedef PC_CC_CTX CC_SHA256_CTX;

static inline uint32_t
pc_cc_rol(uint32_t x, int n)
{
  return (x << n) | (x >> (32 - n));
}

static inline uint32_t
pc_cc_ror(uint32_t x, int n)
{
  return (x >> n) | (x << (32 - n));
}

static inline uint32_t
pc_cc_be32(const unsigned char *p)
{
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

static inline uint32_t
pc_cc_le32(const unsigned char *p)
{
  return ((uint32_t)p[3] << 24) | ((uint32_t)p[2] << 16) | ((uint32_t)p[1] << 8) | p[0];
}

static inline void
pc_cc_md5_block(uint32_t *h, const unsigned char *p)
{
  static const uint32_t k[64] = {
    0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
    0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
    0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
    0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
    0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
    0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
    0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
    0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
  };
  static const int r[64] = {
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
  };
  uint32_t w[16], a = h[0], b = h[1], c = h[2], d = h[3];
  int i;

  for (i = 0; i < 16; i++)
    w[i] = pc_cc_le32(p + 4 * i);
  for (i = 0; i < 64; i++)
    {
      uint32_t f, t;
      int g;

      if (i < 16) { f = (b & c) | (~b & d); g = i; }
      else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) % 16; }
      else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) % 16; }
      else { f = c ^ (b | ~d); g = (7 * i) % 16; }
      t = d;
      d = c;
      c = b;
      b = b + pc_cc_rol(a + f + k[i] + w[g], r[i]);
      a = t;
    }
  h[0] += a; h[1] += b; h[2] += c; h[3] += d;
}

static inline void
pc_cc_sha1_block(uint32_t *h, const unsigned char *p)
{
  uint32_t w[80], a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
  int i;

  for (i = 0; i < 16; i++)
    w[i] = pc_cc_be32(p + 4 * i);
  for (i = 16; i < 80; i++)
    w[i] = pc_cc_rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
  for (i = 0; i < 80; i++)
    {
      uint32_t f, k, t;

      if (i < 20) { f = (b & c) | (~b & d); k = 0x5a827999; }
      else if (i < 40) { f = b ^ c ^ d; k = 0x6ed9eba1; }
      else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdc; }
      else { f = b ^ c ^ d; k = 0xca62c1d6; }
      t = pc_cc_rol(a, 5) + f + e + k + w[i];
      e = d;
      d = c;
      c = pc_cc_rol(b, 30);
      b = a;
      a = t;
    }
  h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
}

static inline void
pc_cc_sha256_block(uint32_t *h, const unsigned char *p)
{
  static const uint32_t k[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
  };
  uint32_t w[64], s[8];
  int i;

  for (i = 0; i < 16; i++)
    w[i] = pc_cc_be32(p + 4 * i);
  for (i = 16; i < 64; i++)
    {
      uint32_t s0 = pc_cc_ror(w[i - 15], 7) ^ pc_cc_ror(w[i - 15], 18) ^ (w[i - 15] >> 3);
      uint32_t s1 = pc_cc_ror(w[i - 2], 17) ^ pc_cc_ror(w[i - 2], 19) ^ (w[i - 2] >> 10);

      w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
  for (i = 0; i < 8; i++)
    s[i] = h[i];
  for (i = 0; i < 64; i++)
    {
      uint32_t s1 = pc_cc_ror(s[4], 6) ^ pc_cc_ror(s[4], 11) ^ pc_cc_ror(s[4], 25);
      uint32_t ch = (s[4] & s[5]) ^ (~s[4] & s[6]);
      uint32_t t1 = s[7] + s1 + ch + k[i] + w[i];
      uint32_t s0 = pc_cc_ror(s[0], 2) ^ pc_cc_ror(s[0], 13) ^ pc_cc_ror(s[0], 22);
      uint32_t maj = (s[0] & s[1]) ^ (s[0] & s[2]) ^ (s[1] & s[2]);

      s[7] = s[6]; s[6] = s[5]; s[5] = s[4]; s[4] = s[3] + t1;
      s[3] = s[2]; s[2] = s[1]; s[1] = s[0]; s[0] = t1 + s0 + maj;
    }
  for (i = 0; i < 8; i++)
    h[i] += s[i];
}

static inline void
pc_cc_update(PC_CC_CTX *c, const void *data, CC_LONG len, void (*block)(uint32_t *, const unsigned char *))
{
  const unsigned char *p = (const unsigned char *)data;
  size_t used = (size_t)(c->length % 64);

  c->length += len;
  while (len > 0)
    {
      size_t n = 64 - used < len ? 64 - used : len;

      memcpy(c->block + used, p, n);
      used += n;
      p += n;
      len -= (CC_LONG)n;
      if (used == 64)
        {
          block(c->h, c->block);
          used = 0;
        }
    }
}

/* Pads the message with its length in bits, little endian for MD5. */
static inline void
pc_cc_final(PC_CC_CTX *c, int littleEndian, void (*block)(uint32_t *, const unsigned char *))
{
  uint64_t bits = c->length * 8;
  size_t used = (size_t)(c->length % 64);
  int i;

  c->block[used++] = 0x80;
  if (used > 56)
    {
      memset(c->block + used, 0, 64 - used);
      block(c->h, c->block);
      used = 0;
    }
  memset(c->block + used, 0, 56 - used);
  for (i = 0; i < 8; i++)
    c->block[56 + i] = (unsigned char)(littleEndian ? bits >> (8 * i) : bits >> (56 - 8 * i));
  block(c->h, c->block);
}

static inline void
pc_cc_words(unsigned char *md, const uint32_t *h, int count, int littleEndian)
{
  int i;

  for (i = 0; i < 4 * count; i++)
    md[i] = (unsigned char)(littleEndian ? h[i / 4] >> (8 * (i % 4)) : h[i / 4] >> (24 - 8 * (i % 4)));
}

static inline int
CC_MD5_Init(CC_MD5_CTX *c)
{
  static const uint32_t h[4] = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 };

  memset(c, 0, sizeof(*c));
  memcpy(c->h, h, sizeof(h));
  return 1;
}

static inline int
CC_MD5_Update(CC_MD5_CTX *c, const void *data, CC_LONG len)
{
  pc_cc_update(c, data, len, pc_cc_md5_block);
  return 1;
}

static inline int
CC_MD5_Final(unsigned char *md, CC_MD5_CTX *c)
{
  pc_cc_final(c, 1, pc_cc_md5_block);
  pc_cc_words(md, c->h, 4, 1);
  return 1;
}

static inline int
CC_SHA1_Init(CC_SHA1_CTX *c)
{
  static const uint32_t h[5] = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0 };

  memset(c, 0, sizeof(*c));
  memcpy(c->h, h, sizeof(h));
  return 1;
}

static inline int
CC_SHA1_Update(CC_SHA1_CTX *c, const void *data, CC_LONG len)
{
  pc_cc_update(c, data, len, pc_cc_sha1_block);
  return 1;
}

static inline int
CC_SHA1_Final(unsigned char *md, CC_SHA1_CTX *c)
{
  pc_cc_final(c, 0, pc_cc_sha1_block);
  pc_cc_words(md, c->h, 5, 0);
  return 1;
}

static inline int
CC_SHA256_Init(CC_SHA256_CTX *c)
{
  static const uint32_t h[8] = {
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  };

  memset(c, 0, sizeof(*c));
  memcpy(c->h, h, sizeof(h));
  return 1;
}

static inline int
CC_SHA256_Update(CC_SHA256_CTX *c, const void *data, CC_LONG len)
{
  pc_cc_update(c, data, len, pc_cc_sha256_block);
  return 1;
}

static inline int
CC_SHA256_Final(unsigned char *md, CC_SHA256_CTX *c)
{
  pc_cc_final(c, 0, pc_cc_sha256_block);
  pc_cc_words(md, c->h, 8, 0);
  return 1;
}

static inline unsigned char *
CC_MD5(const void *data, CC_LONG len, unsigned char *md)
{
  CC_MD5_CTX c;

  CC_MD5_Init(&c);
  CC_MD5_Update(&c, data, len);
  CC_MD5_Final(md, &c);
  return md;
}

static inline unsigned char *
CC_SHA1(const void *data, CC_LONG len, unsigned char *md)
{
  CC_SHA1_CTX c;

  CC_SHA1_Init(&c);
  CC_SHA1_Update(&c, data, len);
  CC_SHA1_Final(md, &c);
  return md;
}

static inline unsigned char *
CC_SHA256(const void *data, CC_LONG len, unsigned char *md)
{
  CC_SHA256_CTX c;

  CC_SHA256_Init(&c);
  CC_SHA256_Update(&c, data, len);
  CC_SHA256_Final(md, &c);
  return md;
}
#endif /* __linux__ */
"""


# macOS's sysctl for the values that Linux gives elsewhere: the machine,
# its model, processors and memory, and the kernel's names. Nothing can be
# set.
SYS_SYSCTL = """\
/* sys/sysctl.h for GNUstep: written by ProjectCenter's compiler. */
#pragma once
#if defined(__linux__)
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <unistd.h>

/* The values of macOS's sysctl that can be read on Linux. */
#define CTL_KERN 1
#define CTL_HW 6
#define KERN_OSTYPE 1
#define KERN_OSRELEASE 2
#define KERN_VERSION 4
#define KERN_HOSTNAME 10
#define HW_MACHINE 1
#define HW_MODEL 2
#define HW_NCPU 3
#define HW_PHYSMEM 5
#define HW_PAGESIZE 7
#define HW_MEMSIZE 24

static inline int
pc_sysctl_answer(const void *value, size_t size, void *oldp, size_t *oldlenp)
{
  if (oldlenp == NULL)
    return 0;
  if (oldp != NULL)
    {
      if (*oldlenp < size)
        {
          *oldlenp = size;
          errno = ENOMEM;
          return -1;
        }
      memcpy(oldp, value, size);
    }
  *oldlenp = size;
  return 0;
}

static inline int
pc_sysctl_string(const char *value, void *oldp, size_t *oldlenp)
{
  return pc_sysctl_answer(value, strlen(value) + 1, oldp, oldlenp);
}

/* The model of the machine, as its firmware names it. */
static inline void
pc_sysctl_model(char *buffer, size_t size)
{
  static const char *files[] = {
    "/sys/firmware/devicetree/base/model", "/sys/devices/virtual/dmi/id/product_name", NULL
  };
  int i;

  snprintf(buffer, size, "%s", "unknown");
  for (i = 0; files[i] != NULL; i++)
    {
      FILE *file = fopen(files[i], "r");
      size_t length;

      if (file == NULL)
        continue;
      length = fread(buffer, 1, size - 1, file);
      fclose(file);
      buffer[length] = '\\0';
      while (length > 0 && (buffer[length - 1] == '\\n' || buffer[length - 1] == '\\0'))
        buffer[--length] = '\\0';
      if (length > 0)
        return;
    }
  snprintf(buffer, size, "%s", "unknown");
}

static inline int
sysctl(int *name, unsigned int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen)
{
  struct utsname uts;
  char model[256];

  if (newp != NULL || newlen != 0)
    {
      errno = EPERM;
      return -1;
    }
  if (namelen != 2 || uname(&uts) == -1)
    {
      errno = ENOENT;
      return -1;
    }
  if (name[0] == CTL_HW)
    {
      switch (name[1])
        {
          case HW_MACHINE:
            return pc_sysctl_string(uts.machine, oldp, oldlenp);
          case HW_MODEL:
            pc_sysctl_model(model, sizeof(model));
            return pc_sysctl_string(model, oldp, oldlenp);
          case HW_NCPU:
            {
              int count = (int)sysconf(_SC_NPROCESSORS_CONF);
              return pc_sysctl_answer(&count, sizeof(count), oldp, oldlenp);
            }
          case HW_PAGESIZE:
            {
              int size = (int)sysconf(_SC_PAGESIZE);
              return pc_sysctl_answer(&size, sizeof(size), oldp, oldlenp);
            }
          case HW_PHYSMEM:
          case HW_MEMSIZE:
            {
              uint64_t size = (uint64_t)sysconf(_SC_PHYS_PAGES) * (uint64_t)sysconf(_SC_PAGESIZE);
              if (name[1] == HW_PHYSMEM)
                {
                  unsigned int small = size > UINT32_MAX ? UINT32_MAX : (unsigned int)size;
                  return pc_sysctl_answer(&small, sizeof(small), oldp, oldlenp);
                }
              return pc_sysctl_answer(&size, sizeof(size), oldp, oldlenp);
            }
        }
    }
  else if (name[0] == CTL_KERN)
    {
      switch (name[1])
        {
          case KERN_OSTYPE: return pc_sysctl_string(uts.sysname, oldp, oldlenp);
          case KERN_OSRELEASE: return pc_sysctl_string(uts.release, oldp, oldlenp);
          case KERN_VERSION: return pc_sysctl_string(uts.version, oldp, oldlenp);
          case KERN_HOSTNAME: return pc_sysctl_string(uts.nodename, oldp, oldlenp);
        }
    }
  errno = ENOENT;
  return -1;
}

static inline int
sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen)
{
  static const struct { const char *name; int mib[2]; } names[] = {
    { "hw.machine", { CTL_HW, HW_MACHINE } },
    { "hw.model", { CTL_HW, HW_MODEL } },
    { "hw.ncpu", { CTL_HW, HW_NCPU } },
    { "hw.logicalcpu", { CTL_HW, HW_NCPU } },
    { "hw.pagesize", { CTL_HW, HW_PAGESIZE } },
    { "hw.physmem", { CTL_HW, HW_PHYSMEM } },
    { "hw.memsize", { CTL_HW, HW_MEMSIZE } },
    { "kern.ostype", { CTL_KERN, KERN_OSTYPE } },
    { "kern.osrelease", { CTL_KERN, KERN_OSRELEASE } },
    { "kern.version", { CTL_KERN, KERN_VERSION } },
    { "kern.hostname", { CTL_KERN, KERN_HOSTNAME } },
    { NULL, { 0, 0 } }
  };
  int i;

  for (i = 0; names[i].name != NULL; i++)
    {
      if (strcmp(name, names[i].name) == 0)
        {
          int mib[2] = { names[i].mib[0], names[i].mib[1] };
          return sysctl(mib, 2, oldp, oldlenp, newp, newlen);
        }
    }
  errno = ENOENT;
  return -1;
}
#endif /* __linux__ */
"""


# macOS's gethostuuid(), from the machine ID.
UNISTD = """\
/* unistd.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <unistd.h>
#if defined(__linux__) && !defined(PC_UNISTD_H) && !defined(__need_getopt)
#define PC_UNISTD_H
#include <errno.h>
#include <fcntl.h>
#include <time.h>

/* macOS's gethostuuid(): the machine's ID, the one systemd writes. */
static inline int
gethostuuid(unsigned char *uuid, const struct timespec *wait)
{
  static const char *files[] = { "/etc/machine-id", "/var/lib/dbus/machine-id", NULL };
  int i;

  (void)wait;
  for (i = 0; files[i] != NULL; i++)
    {
      char text[33];
      int fd = open(files[i], O_RDONLY | O_CLOEXEC);
      ssize_t length;
      int j;

      if (fd == -1)
        continue;
      length = read(fd, text, 32);
      close(fd);
      if (length != 32)
        continue;
      for (j = 0; j < 16; j++)
        {
          int high = text[2 * j], low = text[2 * j + 1];

          high = high <= '9' ? high - '0' : (high | 0x20) - 'a' + 10;
          low = low <= '9' ? low - '0' : (low | 0x20) - 'a' + 10;
          if (high < 0 || high > 15 || low < 0 || low > 15)
            break;
          uuid[j] = (unsigned char)(high << 4 | low);
        }
      if (j == 16)
        return 0;
    }
  errno = ENOENT;
  return -1;
}
#endif
"""


# The BSD names of statfs's flags.
SYS_MOUNT = """\
/* sys/mount.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <sys/mount.h>
#if defined(__linux__) && !defined(PC_SYS_MOUNT_H)
#define PC_SYS_MOUNT_H
/* macOS declares statfs() here, Linux in sys/statfs.h. */
#include <sys/statfs.h>
/* The flags of statfs's f_flags, by their BSD names. */
#include <sys/statvfs.h>
#define MNT_RDONLY ST_RDONLY
#define MNT_NOSUID ST_NOSUID
#define MNT_NODEV ST_NODEV
#define MNT_NOEXEC ST_NOEXEC
#define MNT_SYNCHRONOUS ST_SYNCHRONOUS
#endif
"""


# macOS's accessors of the process's environment.
CRT_EXTERNS = """\
/* crt_externs.h for GNUstep: written by ProjectCenter's compiler. */
#pragma once
#if defined(__linux__)
#ifdef __cplusplus
extern "C" {
#endif
extern char **environ;
extern char *program_invocation_short_name;
#ifdef __cplusplus
}
#endif

static inline char ***
_NSGetEnviron(void)
{
  return &environ;
}

static inline char **
_NSGetProgname(void)
{
  return &program_invocation_short_name;
}
#endif
"""


# macOS's uuid_string_t, the buffer uuid_unparse writes into.
UUID = """\
/* uuid/uuid.h for GNUstep: written by ProjectCenter's compiler. */
#pragma GCC system_header
#include_next <uuid/uuid.h>
#if defined(__linux__) && !defined(_UUID_STRING_T)
#define _UUID_STRING_T
typedef char uuid_string_t[37];
#endif
"""


# Apple's copyfile(3), with the flags Xcode projects use: data, extended
# attributes and the file's mode, owner and times. Linux has no such call.
# ACLs are left alone: POSIX ACLs are copied with the extended attributes
# where the file system lets them be.
COPYFILE = """\
/* copyfile.h for GNUstep: written by ProjectCenter's compiler. */
#ifndef PC_COPYFILE_H
#define PC_COPYFILE_H
#if defined(__linux__)
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

typedef uint32_t copyfile_flags_t;
typedef struct pc_copyfile_state *copyfile_state_t;

#define COPYFILE_ACL          (1<<0)
#define COPYFILE_STAT         (1<<1)
#define COPYFILE_XATTR        (1<<2)
#define COPYFILE_DATA         (1<<3)
#define COPYFILE_SECURITY     (COPYFILE_STAT | COPYFILE_ACL)
#define COPYFILE_METADATA     (COPYFILE_SECURITY | COPYFILE_XATTR)
#define COPYFILE_ALL          (COPYFILE_METADATA | COPYFILE_DATA)
#define COPYFILE_RECURSIVE    (1<<15)
#define COPYFILE_CHECK        (1<<16)
#define COPYFILE_EXCL         (1<<17)
#define COPYFILE_NOFOLLOW_SRC (1<<18)
#define COPYFILE_NOFOLLOW_DST (1<<19)
#define COPYFILE_MOVE         (1<<20)
#define COPYFILE_UNLINK       (1<<21)
#define COPYFILE_NOFOLLOW     (COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST)

static inline int
pc_copyfile_data(int from, int to)
{
  char buffer[65536];
  ssize_t length;

  if (lseek(from, 0, SEEK_SET) == -1 || ftruncate(to, 0) == -1
    || lseek(to, 0, SEEK_SET) == -1)
    return -1;
  while ((length = read(from, buffer, sizeof(buffer))) != 0)
    {
      char *p = buffer;

      if (length == -1)
        {
          if (errno == EINTR) continue;
          return -1;
        }
      while (length > 0)
        {
          ssize_t written = write(to, p, (size_t)length);

          if (written == -1)
            {
              if (errno == EINTR) continue;
              return -1;
            }
          p += written;
          length -= written;
        }
    }
  return 0;
}

static inline int
pc_copyfile_xattr(int from, int to)
{
  /* Linux's calls, not sys/xattr.h's macOS-style macros. */
  ssize_t size = (flistxattr)(from, NULL, 0);
  char *names;
  ssize_t offset;

  if (size <= 0)
    return (size == -1 && errno != ENOTSUP) ? -1 : 0;
  if ((names = (char *)malloc((size_t)size)) == NULL)
    return -1;
  size = (flistxattr)(from, names, (size_t)size);
  for (offset = 0; size > 0 && offset < size; offset += (ssize_t)strlen(names + offset) + 1)
    {
      const char *name = names + offset;
      ssize_t length = (fgetxattr)(from, name, NULL, 0);
      void *value;

      if (length < 0 || (value = malloc(length ? (size_t)length : 1)) == NULL)
        continue;
      length = (fgetxattr)(from, name, value, (size_t)length);
      /* Attributes the destination can't hold, such as another user's
       * trusted.* ones, are skipped as macOS skips what it can't set. */
      if (length >= 0)
        (fsetxattr)(to, name, value, (size_t)length, 0);
      free(value);
    }
  free(names);
  return 0;
}

static inline int
pc_copyfile_stat(int to, const struct stat *status)
{
  struct timespec times[2] = { status->st_atim, status->st_mtim };

  /* An owner only root can give is left as it is, as macOS does. */
  if (fchown(to, status->st_uid, status->st_gid) == -1 && errno != EPERM)
    return -1;
  if (fchmod(to, status->st_mode & 07777) == -1)
    return -1;
  return futimens(to, times);
}

static inline int
pc_copyfile_fds(int from, int to, const struct stat *status, copyfile_flags_t flags)
{
  if ((flags & COPYFILE_DATA) && S_ISREG(status->st_mode) && pc_copyfile_data(from, to) == -1)
    return -1;
  if ((flags & COPYFILE_XATTR) && pc_copyfile_xattr(from, to) == -1)
    return -1;
  if ((flags & COPYFILE_STAT) && pc_copyfile_stat(to, status) == -1)
    return -1;
  return 0;
}

static inline int
fcopyfile(int from, int to, copyfile_state_t state, copyfile_flags_t flags)
{
  struct stat status;

  (void)state;
  if (fstat(from, &status) == -1)
    return -1;
  return pc_copyfile_fds(from, to, &status, flags);
}

static inline int
copyfile(const char *from, const char *to, copyfile_state_t state, copyfile_flags_t flags)
{
  struct stat status;
  int source, destination, result, saved;

  (void)state;
  if (((flags & COPYFILE_NOFOLLOW_SRC) ? lstat(from, &status) : stat(from, &status)) == -1)
    return -1;
  if ((flags & COPYFILE_UNLINK) && unlink(to) == -1 && errno != ENOENT)
    return -1;

  if (S_ISLNK(status.st_mode))
    {
      /* A link is copied as a link, its target unread. */
      char target[PATH_MAX];
      ssize_t length = readlink(from, target, sizeof(target) - 1);

      if (length == -1)
        return -1;
      target[length] = '\\0';
      if ((flags & COPYFILE_DATA) && symlink(target, to) == -1
        && !(errno == EEXIST && !(flags & COPYFILE_EXCL)))
        return -1;
      return ((flags & COPYFILE_MOVE) && unlink(from) == -1) ? -1 : 0;
    }

  if (S_ISDIR(status.st_mode))
    {
      if (mkdir(to, (status.st_mode & 07777) | S_IRWXU) == -1
        && !(errno == EEXIST && !(flags & COPYFILE_EXCL)))
        return -1;
      source = open(from, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
      destination = open(to, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    }
  else
    {
      source = open(from, O_RDONLY | O_CLOEXEC | ((flags & COPYFILE_NOFOLLOW_SRC) ? O_NOFOLLOW : 0));
      destination = source == -1 ? -1 : open(to, O_WRONLY | O_CREAT | O_CLOEXEC
        | ((flags & COPYFILE_EXCL) ? O_EXCL : 0)
        | ((flags & COPYFILE_NOFOLLOW_DST) ? O_NOFOLLOW : 0), status.st_mode & 07777);
    }
  if (source == -1 || destination == -1)
    {
      saved = errno;
      if (source != -1) close(source);
      errno = saved;
      return -1;
    }
  result = pc_copyfile_fds(source, destination, &status, flags);
  saved = errno;
  close(source);
  if (close(destination) == -1 && result == 0)
    {
      result = -1;
      saved = errno;
    }
  if (result == 0 && (flags & COPYFILE_MOVE))
    {
      result = S_ISDIR(status.st_mode) ? rmdir(from) : unlink(from);
      saved = errno;
    }
  errno = saved;
  return result;
}
#endif /* __linux__ */
#endif /* PC_COPYFILE_H */
"""


# Headers of macOS that GNUstep has no counterpart of. They come after every
# other include folder (-idirafter), so a theme's or the system's own header
# is used where there is one.
COMPATIBILITY_HEADERS = {
    'CommonCrypto/CommonDigest.h': COMMON_DIGEST,
    'TargetConditionals.h': TARGET_CONDITIONALS,
    'copyfile.h': COPYFILE,
    'crt_externs.h': CRT_EXTERNS,
    'malloc/malloc.h': MALLOC,
    'sys/sysctl.h': SYS_SYSCTL,
}


def compatibility_headers(folder):
    """The folder of COMPATIBILITY_HEADERS, written there when they changed."""
    for name, text in COMPATIBILITY_HEADERS.items():
        header = folder / name
        header.parent.mkdir(parents=True, exist_ok=True)
        if not header.is_file() or header.read_text() != text:
            header.write_text(text)
    return folder


# Headers that replace a system header whose calls differ from macOS's. They
# come before the system's (-I) and include it with #include_next.
OVERRIDE_HEADERS = {
    'ctype.h': CTYPE,
    'libgen.h': LIBGEN,
    'limits.h': LIMITS,
    'stdio.h': STDIO,
    'stdlib.h': STDLIB,
    'sys/mount.h': SYS_MOUNT,
    'sys/stat.h': SYS_STAT,
    'sys/xattr.h': SYS_XATTR,
    'unistd.h': UNISTD,
    'uuid/uuid.h': UUID,
}


def override_headers(folder):
    """The folder of OVERRIDE_HEADERS, written there when they changed."""
    for name, text in OVERRIDE_HEADERS.items():
        header = folder / name
        header.parent.mkdir(parents=True, exist_ok=True)
        if not header.is_file() or header.read_text() != text:
            header.write_text(text)
    return folder


def posix_path(path):
    if path is None or not WINDOWS:
        return path
    return Path(output(['cygpath', '-u', str(path)]))


def native_path(path):
    if not WINDOWS:
        return str(path)
    return output(['cygpath', '-m', str(path)])


def words(value):
    return list(value) if isinstance(value, list) else shlex.split(str(value or ''))


def output(command, env=None):
    return subprocess.check_output(list(map(str, command)), text=True, env=env).strip()


def path_in_build_environment(value):
    """Translate a target path from pkg-config to the host's sysroot path."""
    path = Path(value)
    sysroot = os.environ.get('GNUSTEP_SYSROOT')
    if sysroot and path.is_absolute():
        root = Path(sysroot)
        if not path.is_relative_to(root):
            candidate = root.joinpath(*path.parts[1:])
            if candidate.exists():
                return candidate
    return path


def link_corebase(libs, folders):
    """Links gnustep-corebase where GNUstep's libraries have it. As on macOS,
    where Foundation brings CoreFoundation along, GNUstep's Foundation.h
    includes CoreFoundation when it is installed, so code calls CF functions
    without listing CoreFoundation in its Link Binary With Libraries phase."""
    if '-lgnustep-corebase' not in libs and any((folder / name).exists() for folder in folders for name in ('libgnustep-corebase.so', 'libgnustep-corebase.a')):
        libs.append('-lgnustep-corebase')


def read_plist(path):
    data = path.read_bytes()
    try:
        return plistlib.loads(data)
    except plistlib.InvalidFileException:
        with tempfile.NamedTemporaryFile(suffix='.plist') as converted:
            subprocess.run(['plutil', '-convert', 'xml1', '-o', converted.name, str(path)], check=True)
            return plistlib.loads(Path(converted.name).read_bytes())


def xcconfig(path, active=None):
    active = set() if active is None else active
    if path in active:
        raise ValueError(f'Cyclic xcconfig include: {path}')
    if not path.exists():
        if path.name == 'signing.xcconfig':
            return {}  # Code signing is not part of the GNUstep SDK.
        raise FileNotFoundError(path)
    active.add(path)
    result = {}
    for line in path.read_text().replace('\\\n', '').splitlines():
        line = line.split('//', 1)[0].strip()
        include = re.match(r'#include(\?)?\s+["<](.*?)[">]', line)
        if include:
            child = path.parent / include[2]
            if child.exists() or not include[1]:
                result.update(xcconfig(child, active))
        else:
            setting = re.match(r'([\w]+)\s*(\+?=)\s*(.*?)\s*;?$', line)
            if setting:
                name, op, value = setting.groups()
                previous = ' '.join(words(result.get(name, '')))
                result[name] = (previous + ' ' + value if op == '+=' else value.replace('$(inherited)', previous)).strip()
    active.remove(path)
    return result


class Project:
    def __init__(self, path, configuration):
        self.path = path.resolve()
        self.root = self.path.parent
        data = read_plist(self.path / 'project.pbxproj')
        self.objects = data['objects']
        self.project = self.objects[data['rootObject']]
        self.configuration = configuration
        self.paths = {}
        self.targets = {self.objects[ref]['name']: ref for ref in self.project['targets']}
        def visit(ref, parent):
            obj = self.objects[ref]
            tree = obj.get('sourceTree', '<group>')
            if tree not in ('<group>', 'SOURCE_ROOT', '<absolute>'):
                return
            base = self.root if tree == 'SOURCE_ROOT' else parent
            path = base / obj.get('path', '')
            self.paths[ref] = path
            for child in obj.get('children', []):
                visit(child, path)
        visit(self.project['mainGroup'], self.root)

    def subproject_path(self, ref):
        if ref in self.paths:
            return self.paths[ref]
        # A registered subproject may be outside the navigator's main group.
        obj = self.objects[ref]
        if obj.get('sourceTree', '<group>') in ('<group>', 'SOURCE_ROOT', '<absolute>') and obj.get('path'):
            return self.root / obj['path']
        raise ValueError(f'Cannot resolve subproject reference in {self.path}: {obj}')

    def subproject_paths(self):
        refs = {ref for ref, path in self.paths.items()
                if path.suffix == '.xcodeproj' and self.objects[ref].get('isa') == 'PBXFileReference'}
        refs.update(entry['ProjectRef'] for entry in self.project.get('projectReferences', []) if entry.get('ProjectRef'))
        return [self.subproject_path(ref) for ref in sorted(refs)]

    def settings(self, ref, optional=False):
        result = {}
        for owner in (self.project, self.objects[ref]):
            configs = self.objects[owner['buildConfigurationList']]['buildConfigurations']
            config = next((self.objects[c] for c in configs if self.objects[c]['name'] == self.configuration), None)
            if config is None:
                if optional:
                    return {}
                raise ValueError(f'Missing {self.configuration} configuration in {self.path}')
            layer = {}
            if config.get('baseConfigurationReference'):
                layer.update(xcconfig(self.paths[config['baseConfigurationReference']]))
            layer.update(config.get('buildSettings', {}))
            for key, value in layer.items():
                inherited = words(result.get(key, ''))
                result[key] = [v for item in value for v in (inherited if item == '$(inherited)' else [item])] if isinstance(value, list) else str(value).replace('$(inherited)', ' '.join(inherited))
        return result

    def expand(self, value, ref, settings):
        variables = dict(settings, SRCROOT=str(self.root), SOURCE_ROOT=str(self.root), PROJECT_DIR=str(self.root),
                         TARGET_NAME=self.objects[ref]['name'], CONFIGURATION=self.configuration)
        def replace(match):
            key = match[1] or match[2]
            key, _, modifier = key.partition(':')
            result = str(variables.get(key, match[0]))
            return re.sub(r'[^A-Za-z0-9.-]', '-', result) if modifier == 'rfc1034identifier' else result
        for _ in range(16):
            expanded = re.sub(r'\$\(([^)]+)\)|\$\{([^}]+)\}', replace, str(value))
            if expanded == value:
                break
            value = expanded
        return value

    def flags(self, value, ref, settings, seen=()):
        """The compiler flags of a build setting, with the settings they name put in."""
        result = []
        for word in words(value):
            # Split first, so a path with spaces stays one argument. A word that
            # only names another setting stands for all of that setting's flags.
            reference = re.fullmatch(r'\$(?:\(([^():]+)\)|\{([^{}:]+)\})', word)
            name = reference and (reference[1] or reference[2])
            if name in settings:
                if name not in seen:
                    result += self.flags(settings[name], ref, settings, (*seen, name))
                continue
            expanded = self.expand(word, ref, settings)
            # As in Xcode, a setting that doesn't exist is empty.
            if not (reference and expanded == word):
                result.append(expanded)
        return result

    def files(self, ref, kind):
        for phaseid in self.objects[ref].get('buildPhases', []):
            phase = self.objects[phaseid]
            if phase['isa'] != kind:
                continue
            for entryid in phase.get('files', []):
                entry = self.objects[entryid]
                fileid = entry.get('fileRef')
                if fileid is None:
                    if entry == {'isa': 'PBXBuildFile'}:
                        continue
                    raise ValueError(f'{self.objects[ref]["name"]}: {kind} entry {entryid} has no file reference')
                obj = self.objects[fileid]
                for child in obj.get('children', []) if obj['isa'] == 'PBXVariantGroup' else [fileid]:
                    yield child, entry.get('settings', {})


FRAMEWORK_TYPES = ('com.apple.product-type.framework', 'com.apple.product-type.framework.static')
EXTENSION_TYPES = ('com.apple.product-type.app-extension', 'com.apple.product-type.extensionkit-extension')
LIBRARY_TYPES = (*FRAMEWORK_TYPES, 'com.apple.product-type.library.static',
                 'com.apple.product-type.library.dynamic')


OUTPUT_LOCK = threading.Lock()


def is_warning_flag(flag):
    """Whether a compiler flag only sets which warnings clang gives."""
    return (flag in ('-w', '-pedantic', '-pedantic-errors')
            or (flag.startswith('-W') and not flag.startswith(('-Wl,', '-Wa,', '-Wp,'))))


def write_output(stdout, stderr=b''):
    """Writes a command's output whole, as one thread at a time."""
    with OUTPUT_LOCK:
        for stream, data in ((sys.stdout, stdout), (sys.stderr, stderr)):
            if data:
                stream.flush()
                stream.buffer.write(data)
                stream.buffer.flush()


class Build:
    def __init__(self, args):
        self.args = args
        self.swift_objects = set()
        # The theme the platform chose (ProjectCenter's Deployment); the
        # application's default is used unless a framework needs a provider.
        self.theme = args.theme or os.environ.get('GNUSTEP_APPLICATION_THEME') or None
        self.theme_package, self.sdk = self.load_theme(self.theme)
        if self.theme and not self.theme_package:
            print(f'warning: the theme {self.theme} is not installed; building without it', file=sys.stderr)
        self.replacements = getattr(self.sdk, 'REPLACED_FRAMEWORKS', {})
        self.projects = {}
        self.ordered = []
        self.visiting = set()
        self.requirements = {}
        self.link_requirements = {}
        self.dynamic_types = {}
        self.load(args.project)
        self.root = self.projects[args.project.resolve()]
        self.build_dir = (args.build_dir or self.root.root / 'build/ProjectCenter' / args.configuration).resolve()
        self.selected_targets = []
        self.missing_pkg_config_folders = set()
        if args.target_reference:
            for path, identifier in args.target_reference:
                project = self.load(posix_path(Path(path)))
                ref = identifier if identifier in project.targets.values() else project.targets.get(identifier)
                if ref is None:
                    raise ValueError(f'Target {identifier} is missing from {project.path}')
                target = (project, ref)
                if target not in self.selected_targets:
                    self.selected_targets.append(target)
        else:
            self.selected_targets = [(self.root, self.root.targets[name])
                                     for name in args.target or [self.choose_target()]]
        for project, ref in self.selected_targets:
            self.visit(project, ref)
        self.selected = self.selected_targets[0]
        self.target_frameworks = {}
        self.select_webkit_sdk()
        selected_settings = self.selected[0].settings(self.selected[1])
        self.option_flags = [flag for key, flags in GNUSTEP_OPTIONS.items()
                             if str(selected_settings.get(key, '')).upper() == 'YES' for flag in flags]
        self.commands = []
        self.prefix_headers = set()
        self.compiler_times = {}
        self.object_sources = {}
        self.library_objects = {}
        self.undefined_symbols = {}
        self.completed_scripts = set()
        self.generated_headers = {}
        self.sdk_library = None
        self.separate_sdk = self.sdk is not None and any(self.is_dynamic_library(*target) for target in self.ordered)

    def load_theme(self, theme):
        if not theme:
            return None, None
        package = 'gnustep-theme-' + theme
        try:
            installed = subprocess.run(['pkg-config', '--exists', package]).returncode == 0
        except FileNotFoundError:
            installed = False
        if not installed:
            return None, None
        module = output(['pkg-config', '--variable=xcode_sdk', package])
        path = path_in_build_environment(module) if module else None
        if path is None or not path.is_file():
            # Older theme metadata may omit the SDK path.
            libdir = output(['pkg-config', '--variable=libdir', package])
            if not libdir:
                return package, None
            path = path_in_build_environment(libdir) / 'GNUstep' / 'ThemeSDK' / theme / 'Compatibility' / 'xcode-sdk.py'
            if not path.is_file():
                return package, None
        spec = importlib.util.spec_from_file_location('theme_sdk', path)
        sdk = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sdk)
        return package, sdk

    def frameworks_for_targets(self, targets):
        frameworks = set()
        for project, ref in targets:
            target = (project, ref)
            if target not in self.target_frameworks:
                names = {Path(project.objects[fileid].get('path', '')).stem
                         for fileid, _ in project.files(ref, 'PBXFrameworksBuildPhase')}
                if 'WebKit' not in names:
                    # Xcode autolinks frameworks when their headers are imported.
                    sources = {project.paths[fileid] for fileid, _ in project.files(ref, 'PBXSourcesBuildPhase')
                               if fileid in project.paths}
                    files = sources | {source.with_suffix('.h') for source in sources}
                    files.update(project.paths[fileid] for fileid, _ in project.files(ref, 'PBXHeadersBuildPhase')
                                 if fileid in project.paths)
                    settings = project.settings(ref)
                    for key in ('GCC_PREFIX_HEADER', 'SWIFT_OBJC_BRIDGING_HEADER'):
                        if settings.get(key):
                            files.add(project.root / project.expand(settings[key], ref, settings))
                    if any(path.is_file() and re.search(
                            rb'^\s*#\s*(?:import|include)\s*[<"]WebKit/WebKit\.h[>"]',
                            path.read_bytes(), re.MULTILINE) for path in files):
                        names.add('WebKit')
                self.target_frameworks[target] = names
            frameworks.update(self.target_frameworks[target])
        return frameworks

    def select_webkit_sdk(self):
        if 'WebKit' not in self.frameworks_for_targets(self.ordered):
            return
        if 'WebKit' in self.replacements:
            return
        # A WebKit view needs a theme that can host GTK widgets. When the
        # deployment uses Application Default, select an installed GTK SDK.
        if not self.theme_package or self.theme == 'Default':
            for theme in ('GTK4Native', 'GTK4Adwaita'):
                package, sdk = self.load_theme(theme)
                replacements = getattr(sdk, 'REPLACED_FRAMEWORKS', {})
                if 'WebKit' in replacements:
                    self.theme, self.theme_package, self.sdk = theme, package, sdk
                    self.replacements = replacements
                    print(f'note: using the installed {theme} theme for WebKit', file=sys.stderr)
                    # The SDK may also replace products such as Sparkle.
                    self.ordered.clear()
                    self.requirements.clear()
                    self.link_requirements.clear()
                    for project, ref in self.selected_targets:
                        self.visit(project, ref)
                    return
        if self.args.action == 'build' and not self.args.describe:
            message = ('WebKit requires a GTK4Native or GTK4Adwaita theme SDK. '
                       'Choose an installed GTK theme in the target\'s Deployment settings '
                       'or rebuild its GNUstep toolchain with that theme.')
            if any(Path(project.objects[fileid].get('path', '')).stem == 'WebKit'
                   for project, ref in self.ordered
                   for fileid, _ in project.files(ref, 'PBXFrameworksBuildPhase')):
                raise ValueError(message)
            # An import may be guarded by an Apple-only conditional.
            print(f'warning: {message}', file=sys.stderr)

    def load(self, path):
        path = path.resolve()
        if path not in self.projects:
            self.projects[path] = Project(path, self.args.configuration)
        return self.projects[path]

    def choose_target(self):
        targets = [name for name, ref in self.root.targets.items() if self.root.objects[ref].get('productType') == 'com.apple.product-type.application']
        native = [name for name in targets if self.is_gnustep_target(self.root, self.root.targets[name])]
        if len(native) == 1:
            return native[0]
        if len(targets) != 1:
            raise ValueError('Select a scheme/target: the project does not have exactly one application target')
        return targets[0]

    def is_gnustep_target(self, project, ref):
        settings = project.settings(ref, optional=True)
        return ('gnustep' in words(settings.get('SUPPORTED_PLATFORMS', []))
                or settings.get('SDKROOT') in ('linux', 'gnustep'))

    def is_mobile_only_target(self, project, ref):
        settings = project.settings(ref, optional=True)
        mobile = ('iphoneos', 'iphonesimulator', 'appletvos', 'appletvsimulator',
                  'watchos', 'watchsimulator', 'xros', 'xrsimulator')
        platforms = [platform.lower() for platform in words(settings.get('SUPPORTED_PLATFORMS', []))]
        if any(platform in ('macosx', 'gnustep', 'linux') for platform in platforms):
            return False
        if platforms and all(platform in mobile for platform in platforms):
            return True
        sdk = Path(project.expand(settings.get('SDKROOT', ''), ref, settings)).name.lower()
        return sdk.startswith(mobile)

    def target_dependencies(self, project, ref):
        for depid in project.objects[ref].get('dependencies', []):
            dep = project.objects[depid]
            if dep.get('target'):
                yield project, dep['target']
            elif dep.get('targetProxy'):
                proxy = project.objects[dep['targetProxy']]
                portal = proxy['containerPortal']
                child = project if project.objects[portal].get('isa') == 'PBXProject' else self.load(project.subproject_path(portal))
                yield child, proxy['remoteGlobalIDString']

    def referenced_projects(self, project):
        pending = project.subproject_paths()
        seen = {project.path}
        while pending:
            path = pending.pop().resolve()
            if path in seen or not (path / 'project.pbxproj').is_file():
                continue
            seen.add(path)
            child = self.load(path)
            yield child
            pending.extend(child.subproject_paths())

    def matches_product(self, project, ref, name):
        target = project.objects[ref]
        kind = target.get('productType')
        if kind not in LIBRARY_TYPES or not target.get('productReference'):
            return False
        product = project.objects[target['productReference']]
        path = product.get('path', product.get('name', ''))
        if Path(path).name == name:
            return True

        # A configuration can rename the framework while the product reference
        # still carries the original name of the target's product.
        settings = project.settings(ref, optional=True)
        if '$' in path and Path(project.expand(path, ref, settings)).name == name:
            return True
        full_name = settings.get('FULL_PRODUCT_NAME')
        if full_name and project.expand(full_name, ref, settings) == name:
            return True
        if kind in FRAMEWORK_TYPES:
            product_name = project.expand(settings.get('PRODUCT_NAME', target['name']), ref, settings)
            extension = project.expand(settings.get('WRAPPER_EXTENSION', 'framework'), ref, settings)
            return name == f'{product_name}.{extension}'
        return False

    def resolve_product(self, name, candidates, origin):
        candidates = list(dict.fromkeys(candidates))
        if len(candidates) > 1:
            native = [target for target in candidates if self.is_gnustep_target(*target)]
            if len(native) == 1:
                return native[0]
            desktop = [target for target in (native or candidates) if not self.is_mobile_only_target(*target)]
            if len(desktop) == 1:
                return desktop[0]
            project, owner, fileid = origin
            choices = []
            for p, r in candidates:
                target = p.objects[r]
                settings = p.settings(r, optional=True)
                choices.append(f'{p.path}: {target["name"]} (target {r}, product {target["productReference"]}, '
                               f'SDKROOT={settings.get("SDKROOT", "<unset>")}, '
                               f'SUPPORTED_PLATFORMS={settings.get("SUPPORTED_PLATFORMS", "<unset>")})')
            raise ValueError(f'Ambiguous build product {name} referenced by {project.objects[owner]["name"]} '
                             f'in {project.path} (file {fileid}, configuration {project.configuration}): '
                             + ', '.join(choices))
        return candidates[0] if candidates else None

    def dependency(self, project, owner, fileid):
        file = project.objects[fileid]
        if Path(file.get('path', '')).stem in self.replacements:
            return None
        if file.get('isa') == 'PBXReferenceProxy':
            proxy = project.objects[file['remoteRef']]
            dependency = self.load(project.subproject_path(proxy['containerPortal']))
            target = next((ref for ref in dependency.targets.values() if dependency.objects[ref].get('productReference') == proxy['remoteGlobalIDString']), None)
            if target is None:
                raise ValueError(f'Unresolved subproject product: {file}')
            return dependency, target
        for ref in project.targets.values():
            if project.objects[ref].get('productReference') == fileid:
                return project, ref

        # Xcode can list a subproject's product as a plain PBXFileReference
        # instead of a PBXReferenceProxy, particularly for implicit products.
        path = file.get('path', file.get('name', ''))
        name = Path(path).name
        tree = file.get('sourceTree', '<group>')
        if (file.get('isa') != 'PBXFileReference' or tree == 'SDKROOT'
                or Path(name).suffix not in ('.framework', '.a', '.dylib', '.so')):
            return None

        origin = (project, owner, fileid)
        explicit = [target for target in self.target_dependencies(project, owner)
                    if self.matches_product(*target, name)]
        if explicit:
            return self.resolve_product(name, explicit, origin)

        # Look up implicit products only in the project graph. A concrete path
        # to an external framework must retain its identity.
        built = tree == 'BUILT_PRODUCTS_DIR' or path.startswith((
            '$(BUILT_PRODUCTS_DIR)/', '${BUILT_PRODUCTS_DIR}/',
            '$(CONFIGURATION_BUILD_DIR)/', '${CONFIGURATION_BUILD_DIR}/'))
        if not built and (tree not in ('<group>', 'SOURCE_ROOT') or path != name
                          or project.paths.get(fileid, project.root / path).exists()):
            return None

        # A scheme can name a framework target in another project by its
        # BuildableReference without a projectReferences entry in the app.
        selected = [target for target in self.selected_targets if target != (project, owner)
                    and self.matches_product(*target, name)]
        if selected:
            return self.resolve_product(name, selected, origin)

        local = (project, *self.referenced_projects(project))
        candidates = [(p, ref) for p in local
                      for ref in p.targets.values() if (p, ref) != (project, owner)
                      and self.matches_product(p, ref, name)]
        if candidates:
            return self.resolve_product(name, candidates, origin)

        # A framework can link a sibling project registered by the root
        # project rather than having its own reference to that sibling.
        projects = dict.fromkeys((self.root, *self.referenced_projects(self.root), *self.projects.values()))
        candidates = [(p, ref) for p in projects if p not in local
                      for ref in p.targets.values() if self.matches_product(p, ref, name)]
        return self.resolve_product(name, candidates, origin)

    def visit(self, project, ref):
        key = (project, ref)
        if key in self.ordered:
            return
        if key in self.visiting:
            raise ValueError('Cyclic PBX target dependencies')
        self.visiting.add(key)
        requirements = []
        for dependency in self.target_dependencies(project, ref):
            dependency_project, dependency_ref = dependency
            if dependency_project.objects[dependency_ref].get('productType') in EXTENSION_TYPES:
                # Only macOS's system services load app extensions, such as
                # Quick Look's previews: no GNUstep application does.
                print(f'note: {dependency_project.objects[dependency_ref]["name"]}: '
                      'app extensions are not built for GNUstep', file=sys.stderr)
            else:
                requirements.append(dependency)
        linked = set()
        for fileid, _ in project.files(ref, 'PBXFrameworksBuildPhase'):
            dependency = self.dependency(project, ref, fileid)
            if dependency:
                linked.add(dependency)
                if dependency not in requirements:
                    requirements.append(dependency)
        link_requirements = list(requirements)
        # An Embed Frameworks copy phase can name a framework which the
        # application will open at runtime rather than link directly.
        for phaseid in project.objects[ref].get('buildPhases', []):
            phase = project.objects[phaseid]
            if phase['isa'] != 'PBXCopyFilesBuildPhase' or str(phase.get('dstSubfolderSpec')) != '10':
                continue
            for entryid in phase.get('files', []):
                fileid = project.objects[entryid].get('fileRef')
                dependency = self.dependency(project, ref, fileid) if fileid else None
                if dependency and self.is_dynamic_library(*dependency):
                    if dependency not in requirements:
                        requirements.append(dependency)
                    if dependency not in linked and dependency in link_requirements:
                        link_requirements.remove(dependency)
        for requirement in requirements:
            self.visit(*requirement)
        self.requirements[key] = requirements
        self.link_requirements[key] = link_requirements
        self.visiting.remove(key)
        self.ordered.append(key)

    def closure(self, key, linking=False):
        """The target and every target it depends on, directly or not, in
        build order. A tool it depends on is built on its own: it is
        listed, but not what the tool depends on. For linking, omit products
        that are only copied into the bundle."""
        result = []
        pending = [key]
        requirements = self.link_requirements if linking else self.requirements
        while pending:
            current = pending.pop()
            if current not in result:
                result.append(current)
                if current == key or not self.is_tool(*current):
                    pending += requirements.get(current, [])
        return [target for target in self.ordered if target in result]

    def is_tool(self, project, ref):
        return project.objects[ref].get('productType') == 'com.apple.product-type.tool'

    def is_dynamic_library(self, project, ref):
        if WINDOWS or (sys.platform == 'darwin' and not (os.environ.get('GNUSTEP_SYSROOT') or os.environ.get('GNUSTEP_TOOLCHAIN'))):
            return False
        key = (project, ref)
        if key not in self.dynamic_types:
            kind = project.objects[ref].get('productType')
            self.dynamic_types[key] = (kind in ('com.apple.product-type.framework', 'com.apple.product-type.library.dynamic')
                                       and project.settings(ref).get('MACH_O_TYPE') != 'staticlib')
        return self.dynamic_types[key]

    def is_dynamic_framework(self, project, ref):
        return self.is_dynamic_library(project, ref) and project.objects[ref].get('productType') in FRAMEWORK_TYPES

    def name(self, project, ref):
        settings = project.settings(ref)
        name = project.expand(settings.get('PRODUCT_NAME', project.objects[ref]['name']), ref, settings)
        if not name or name in ('.', '..') or '/' in name or '\\' in name:
            raise ValueError(f'Invalid product name: {name}')
        return name

    def directory(self, project, ref):
        suffix = hashlib.sha256(str(project.path).encode()).hexdigest()[:8]
        return self.build_dir / (self.name(project, ref) + '-' + suffix)

    def product_path(self, project, ref):
        name = self.name(project, ref)
        kind = project.objects[ref].get('productType')
        suffix = '.exe' if WINDOWS else ''
        if kind == 'com.apple.product-type.application':
            return self.build_dir / (name + '.app') / (name + suffix)
        if kind == 'com.apple.product-type.tool':
            return self.build_dir / (name + suffix)
        if self.is_dynamic_framework(project, ref):
            return self.build_dir / (name + '.framework') / name
        if self.is_dynamic_library(project, ref):
            return self.build_dir / ('lib' + name + '.so')
        return self.directory(project, ref) / 'Products' / ('lib' + name + '.a')

    def library_binary(self, project, ref):
        product = self.product_path(project, ref)
        if self.is_dynamic_framework(project, ref):
            return product.parent / 'Versions' / 'A' / ('lib' + product.name + '.so')
        return product

    def derived_directory(self, project, ref):
        return self.directory(project, ref) / 'DerivedSources'

    def build_settings(self, project, ref, product=None):
        settings = project.settings(ref)
        directory = self.directory(project, ref)
        derived = directory / 'DerivedSources'
        if product is None:
            if ((project, ref) not in self.selected_targets and project.objects[ref].get('productType') in LIBRARY_TYPES
                    and not self.is_dynamic_library(project, ref)):
                product = directory / ('lib' + self.name(project, ref) + '.a')
            elif (project, ref) not in self.selected_targets and self.is_tool(project, ref):
                product = directory / (self.name(project, ref) + ('.exe' if WINDOWS else ''))
            else:
                product = self.product_path(project, ref)
        bundle = product.parent.suffix in ('.app', '.framework')
        target_directory = product.parent.parent if bundle else product.parent
        full_name = product.parent.name if bundle else product.name
        resources = Path(full_name) / 'Resources' if bundle else Path('Resources')
        settings.update(PROJECT_NAME=project.path.stem, PROJECT_FILE_PATH=str(project.path),
                        PRODUCT_NAME=self.name(project, ref), FULL_PRODUCT_NAME=full_name,
                        BUILT_PRODUCTS_DIR=str(self.build_dir), CONFIGURATION_BUILD_DIR=str(target_directory),
                        BUILD_DIR=str(self.build_dir), BUILD_ROOT=str(self.build_dir),
                        TARGET_BUILD_DIR=str(target_directory), TARGET_TEMP_DIR=str(directory),
                        TEMP_DIR=str(directory), OBJECT_FILE_DIR=str(directory),
                        DERIVED_FILE_DIR=str(derived), DERIVED_SOURCES_DIR=str(derived),
                        EXECUTABLE_NAME=product.name, EXECUTABLE_PATH=str(product.relative_to(target_directory)),
                        CONTENTS_FOLDER_PATH=full_name if bundle else '',
                        UNLOCALIZED_RESOURCES_FOLDER_PATH=str(resources),
                        INFOPLIST_PATH=str(resources / 'Info-gnustep.plist'), ACTION='build')
        return settings

    def shell_phases(self, project, ref):
        """Group scripts by the preceding compiler or resource build phase."""
        phases = project.objects[ref].get('buildPhases', [])
        sources = next((index for index, phaseid in enumerate(phases, 1)
                        if project.objects[phaseid]['isa'] == 'PBXSourcesBuildPhase'), None)
        stage = 'before_sources'
        for position, phaseid in enumerate(phases, 1):
            phase = project.objects[phaseid]
            kind = phase['isa']
            if kind == 'PBXShellScriptBuildPhase':
                yield stage, position, phaseid, phase
            elif kind == 'PBXSourcesBuildPhase':
                stage = 'before_link'
            elif sources is None or position > sources:
                if kind == 'PBXFrameworksBuildPhase':
                    stage = 'after_link'
                elif kind == 'PBXResourcesBuildPhase':
                    stage = 'after_resources'

    def resources_before_link(self, project, ref):
        for phaseid in project.objects[ref].get('buildPhases', []):
            kind = project.objects[phaseid]['isa']
            if kind == 'PBXResourcesBuildPhase':
                return True
            if kind == 'PBXFrameworksBuildPhase':
                return False
        return True

    def script_environment(self, project, ref, phase, product):
        settings = self.build_settings(project, ref, product)
        settings.update(SRCROOT=str(project.root), SOURCE_ROOT=str(project.root), PROJECT_DIR=str(project.root),
                        TARGET_NAME=project.objects[ref]['name'], CONFIGURATION=project.configuration)
        settings = {key: ' '.join(map(str, value)) if isinstance(value, list) else str(value)
                    for key, value in settings.items()}
        environment = {key: project.expand(value, ref, settings) for key, value in settings.items()
                       if re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', key)}

        def path(value):
            return project.root / Path(project.expand(value, ref, settings)).expanduser()

        def files(direction):
            direct = [path(value) for value in phase.get(direction + 'Paths', [])]
            lists = [path(value) for value in phase.get(direction + 'FileListPaths', [])]
            prefix = 'SCRIPT_' + direction.upper()
            environment[prefix + '_FILE_COUNT'] = str(len(direct))
            environment[prefix + '_FILE_LIST_COUNT'] = str(len(lists))
            for index, file in enumerate(direct):
                environment[f'{prefix}_FILE_{index}'] = str(file)
            for index, file in enumerate(lists):
                environment[f'{prefix}_FILE_LIST_{index}'] = str(file)
            entries = [path(line.strip()) for file in lists for line in file.read_text().splitlines()
                       if line.strip() and not line.lstrip().startswith('#')]
            return direct + entries, lists

        inputs, input_lists = files('input')
        outputs, output_lists = files('output')
        return environment, inputs + input_lists + output_lists, outputs

    def run_shell_phases(self, project, ref, stage, product=None):
        ran = False
        for timing, position, phaseid, phase in self.shell_phases(project, ref):
            key = (project, ref, phaseid)
            if timing != stage or key in self.completed_scripts:
                continue
            name = phase.get('name') or 'Run Script'
            description = (f'{name!r} (phase #{position}, ID {phaseid}) in target '
                           f'{project.objects[ref]["name"]!r} of {project.path}, configuration {project.configuration}')
            script = phase.get('shellScript', '')
            if re.search(r'\bcodesign\b', script) or 'signing' in name.lower():
                print('note: Apple code-signing phase is not used by GNUstep', file=sys.stderr)
                self.completed_scripts.add(key)
                continue
            try:
                environment, inputs, outputs = self.script_environment(project, ref, phase, product)
                self.generated_headers.setdefault((project, ref), set()).update(
                    path for path in outputs if path.suffix in ('.h', '.pch'))
                directory = self.directory(project, ref) / 'Scripts'
                directory.mkdir(parents=True, exist_ok=True)
                self.derived_directory(project, ref).mkdir(parents=True, exist_ok=True)
                Path(environment['TARGET_BUILD_DIR']).mkdir(parents=True, exist_ok=True)
                script_path = directory / (hashlib.sha256(phaseid.encode()).hexdigest()[:12] + '.sh')
                signature = script_path.with_suffix('.command')
                shell = phase.get('shellPath') or '/bin/sh'
                command = [shell, str(script_path)]
                digest = hashlib.sha256(json.dumps([shell, script, environment, list(map(str, inputs)),
                                                    list(map(str, outputs))], sort_keys=True).encode()).hexdigest()
                if (phase.get('alwaysOutOfDate') not in (1, '1', 'YES') and outputs
                        and signature.is_file() and signature.read_text() == digest
                        and all(path.exists() for path in inputs + outputs)
                        and all(path.stat().st_mtime_ns <= signature.stat().st_mtime_ns for path in inputs)):
                    self.completed_scripts.add(key)
                    continue
                script_path.write_text(script)
                signature.unlink(missing_ok=True)
                print(f'Run script {description}', flush=True)
                subprocess.run(command, cwd=project.root, env=dict(os.environ, **environment), check=True)
                signature.write_text(digest)
                ran = True
                self.completed_scripts.add(key)
            except (OSError, ValueError, subprocess.CalledProcessError) as error:
                raise ValueError(f'Shell build phase {description} failed: {error}') from error
        return ran

    def file_path(self, project, ref, fileid, settings=None):
        if fileid in project.paths:
            return project.paths[fileid]
        file = project.objects[fileid]
        if file.get('sourceTree') in ('DERIVED_FILE_DIR', 'DERIVED_SOURCES_DIR'):
            settings = settings or self.build_settings(project, ref)
            return self.derived_directory(project, ref) / project.expand(file.get('path', file.get('name', '')), ref, settings)
        raise ValueError(f'Cannot resolve file {fileid} in target {project.objects[ref]["name"]} of {project.path}')

    def describe(self):
        return dict(executable=native_path(self.product_path(*self.selected)), build_directory=native_path(self.build_dir),
                    targets=[dict(project=native_path(p.path), target=p.objects[r]['name'],
                                  sources=[native_path(self.file_path(p, r, f)) for f, _ in p.files(r, 'PBXSourcesBuildPhase')])
                             for p, r in self.ordered])

    def prepare_headers(self):
        include = self.build_dir / 'Headers'
        if include.exists():
            shutil.rmtree(include)
        for project, ref in self.ordered:
            namespace = include / self.name(project, ref)
            namespace.mkdir(parents=True, exist_ok=True)
            generated = {path for path in self.derived_directory(project, ref).rglob('*')
                         if path.suffix in ('.h', '.pch') and path.is_file()}
            generated.update(path for path in (self.directory(project, ref) / 'SwiftHeader').glob('*.h')
                             if path.is_file())
            self.generated_headers.setdefault((project, ref), set()).update(generated)
            derived = {path.name: path for path in sorted(generated) if path.suffix == '.h'}
            paths = [path for path in project.paths.values() if path.name not in derived]
            paths.extend(derived.values())
            for path in paths:
                if path.suffix != '.h' or not path.is_file():
                    continue
                for dest in (namespace / path.name, include / path.name):
                    if dest.is_symlink() and dest.resolve() == path.resolve():
                        continue
                    if dest.exists() or dest.is_symlink():
                        # Each framework retains its own namespaced headers.
                        if dest.parent == include:
                            continue
                        dest.unlink()
                    dest.symlink_to(path.resolve())
        self.write_module_map(include)
        return include

    def module_name(self, project, ref):
        """The target's module name, as Swift imports it (PRODUCT_MODULE_NAME)."""
        settings = project.settings(ref)
        name = project.expand(settings.get('PRODUCT_MODULE_NAME', self.name(project, ref)), ref, settings)
        name = re.sub(r'[^A-Za-z0-9_]', '_', name)
        return '_' + name if not name or name[0].isdigit() else name

    def write_module_map(self, include):
        """A Clang module of each framework target's headers in
        include/module.modulemap, as Xcode makes for a framework, so that
        Swift can import it: its umbrella header <Module>.h, else the
        headers its Headers phase makes public."""
        modules = []
        for project, ref in self.ordered:
            if project.objects[ref].get('productType') not in FRAMEWORK_TYPES:
                continue
            name = self.module_name(project, ref)
            folder = self.name(project, ref)
            if (include / folder / (name + '.h')).is_file():
                lines = [f'  umbrella header "{folder}/{name}.h"', '  export *', '  module * { export * }']
            else:
                public = sorted({self.file_path(project, ref, fileid).name for fileid, settings in project.files(ref, 'PBXHeadersBuildPhase')
                                 if 'Public' in settings.get('ATTRIBUTES', []) and
                                 (fileid in project.paths or project.objects[fileid].get('sourceTree') in ('DERIVED_FILE_DIR', 'DERIVED_SOURCES_DIR'))})
                if not public:
                    continue
                lines = [f'  header "{folder}/{header}"' for header in public] + ['  export *']
            modules.append('module ' + name + ' {\n' + '\n'.join(lines) + '\n}\n')
        if modules:
            (include / 'module.modulemap').write_text(''.join(modules))

    def sdk_framework_flags(self, target):
        flags = getattr(self.sdk, 'framework_flags', None)
        if flags is None:
            return [], []
        return flags(self.frameworks_for_targets(self.closure(target)))

    @staticmethod
    def subfolders(path):
        """All folders in path, for a recursive search path."""
        result = []
        for parent, names, _ in os.walk(path):
            names[:] = sorted(name for name in names if not name.startswith('.')
                              and not name.endswith(('.lproj', '.xcassets', '.framework')))
            result += [os.path.join(parent, name) for name in names]
        return result

    # As Xcode's lex rule: the scanner a lex file makes, in the language
    # its extension names.
    LEX_OUTPUTS = {'.l': '.c', '.lm': '.m', '.lmm': '.mm', '.lpp': '.cpp', '.lxx': '.cpp'}

    def lex(self, source, settings, project, ref):
        """The source to compile for source: for a lex file, the scanner flex
        makes of it in DerivedSources, made again when the lex file is newer."""
        suffix = self.LEX_OUTPUTS.get(source.suffix)
        if suffix is None:
            return source
        if not source.is_file():
            raise FileNotFoundError(source)
        generated = self.derived_directory(project, ref) / (source.stem + '.yy' + suffix)
        if generated.exists() and generated.stat().st_mtime_ns >= source.stat().st_mtime_ns:
            return generated
        lex = os.environ.get('LEX') or shutil.which('flex') or shutil.which('lex')
        if not lex:
            raise ValueError(f'{source.name} needs flex: install it to build lex files.')
        generated.parent.mkdir(parents=True, exist_ok=True)
        flags = project.flags(settings.get('LEXFLAGS'), ref, settings)
        print(f'Lex {source}', flush=True)
        subprocess.run([lex, *flags, '-o', str(generated), str(source)], check=True)
        return generated

    def pkg_config_flags(self, target, option):
        project, ref = target
        settings = project.settings(ref)
        packages = project.flags(settings.get('GNUSTEP_PKG_CONFIG_PACKAGES'), ref, settings)
        if not packages:
            return []
        # A project's own dependencies, such as those it builds into its
        # checkout, come before the installed packages.
        folders = [project.root / folder
                   for folder in project.flags(settings.get('GNUSTEP_PKG_CONFIG_PATH'), ref, settings)]
        environment = None
        if folders:
            for folder in folders:
                if not folder.is_dir() and folder not in self.missing_pkg_config_folders:
                    self.missing_pkg_config_folders.add(folder)
                    print(f'note: {project.objects[ref]["name"]}: GNUSTEP_PKG_CONFIG_PATH names {folder}, '
                          "which doesn't exist: build the project's dependencies first", file=sys.stderr)
            environment = dict(os.environ, PKG_CONFIG_PATH=os.pathsep.join(
                [str(folder) for folder in folders] + [p for p in [os.environ.get('PKG_CONFIG_PATH')] if p]))
        return words(output(['pkg-config', option, *packages], env=environment))

    def compile_target(self, project, ref, include, sdk_only=False):
        settings = self.build_settings(project, ref)
        directory = self.directory(project, ref)
        directory.mkdir(parents=True, exist_ok=True)
        common = shlex.split(output(['gnustep-config', '--objc-flags']))
        common = [flag for flag in common if flag != '-DDEBUG']
        if not WINDOWS and '-fPIC' not in common:
            common.append('-fPIC')
        common += ['-I' + str(self.derived_directory(project, ref)), '-I' + str(include),
                   '-I' + str(include / self.name(project, ref))]
        for key, flag in (('HEADER_SEARCH_PATHS', '-I'), ('SYSTEM_HEADER_SEARCH_PATHS', '-isystem')):
            values = words(settings.get(key, []))
            # A list's entry can be quoted, too: Xcode does so for a path with spaces.
            values = [word for value in values
                      for word in (shlex.split(value) if value.startswith('"') else [value])]
            for value in values:
                value = project.expand(value, ref, settings)
                # As in Xcode, dir/** is the folder and all folders in it.
                recursive = value.endswith('/**')
                path = project.root / (value[:-3] if recursive else value)
                if path.exists():
                    common += [flag + str(path)]
                    if recursive:
                        common += [flag + folder for folder in self.subfolders(path)]
        for value in words(settings.get('GCC_PREPROCESSOR_DEFINITIONS', [])):
            # As Xcode does: a setting that names others is split after
            # they are put in, as in $(GCC_PREPROCESSOR_DEFINITIONS_COMMON).
            expanded = project.expand(value, ref, settings)
            common += ['-D' + definition for definition in (words(expanded) if expanded != value else [value])]
        if settings.get('ENABLE_NS_ASSERTIONS') == 'NO':
            common += ['-DNS_BLOCK_ASSERTIONS']
        sdk_flags = self.sdk.compiler_flags() if self.sdk else []
        common += sdk_flags
        common += self.pkg_config_flags((project, ref), '--cflags')
        common += ['-I' + str(override_headers(self.build_dir / 'Compatibility' / 'Overrides'))]
        common += ['-idirafter', str(compatibility_headers(self.build_dir / 'Compatibility'))]
        common += self.option_flags
        common += ['-O' + str(settings.get('GCC_OPTIMIZATION_LEVEL', '0'))]
        entries = [] if sdk_only else [(self.file_path(project, ref, fileid, settings), flags)
                                      for fileid, flags in project.files(ref, 'PBXSourcesBuildPhase')]
        sdk_sources = set()
        framework_cflags = []
        if self.sdk and (sdk_only or ((project, ref) in self.selected_targets and not self.separate_sdk)):
            framework_cflags, _ = self.sdk_framework_flags((project, ref))
            sdk_sources = {Path(source) for source in self.sdk.SOURCES}
            entries += [(Path(source), {'COMPILER_FLAGS': '-fobjc-arc'}) for source in self.sdk.SOURCES]
        headers = []
        if not sdk_only:
            headers += [p for q in self.projects.values() for p in q.paths.values() if p.suffix in ('.h', '.pch', '.xcconfig') and p.is_file()]
            headers += [path for target in self.closure((project, ref))
                        for path in self.generated_headers.get(target, ()) if path.is_file()]
        headers += [Path(__file__)]
        if self.sdk:
            headers += [Path(p) for p in self.sdk.build_inputs()]
        newest_header = max(p.stat().st_mtime_ns for p in headers)
        # A port can keep the Objective-C interface's name even when it
        # builds the target under a different Swift module name.
        swift_header = None
        if any(source.suffix == '.swift' for source, _ in entries):
            module_name = self.module_name(project, ref)
            header_name = project.expand(
                settings.get('SWIFT_OBJC_INTERFACE_HEADER_NAME', module_name + '-Swift.h'),
                ref, dict(settings, PRODUCT_MODULE_NAME=module_name))
            if header_name:
                if header_name in ('.', '..') or '/' in header_name or '\\' in header_name:
                    raise ValueError(f'Invalid Swift Objective-C interface header name: {header_name}')
                swift_header = directory / 'SwiftHeader' / header_name
        entries = [(self.lex(source, settings, project, ref), file_settings) for source, file_settings in entries]
        objects = []
        swift_sources = []
        prefixed = []
        for source, file_settings in entries:
            if source.suffix == '.swift':
                if not source.is_file():
                    raise FileNotFoundError(source)
                if file_settings.get('COMPILER_FLAGS'):
                    raise ValueError(f'Per-file Swift compiler flags are unsupported: {source}')
                swift_sources.append(source)
                continue
            if source.suffix not in ('.m', '.mm', '.c', '.cc', '.cpp', '.cxx', '.c++'):
                raise ValueError(f'Unsupported source language: {source}')
            if not source.is_file():
                raise FileNotFoundError(source)
            obj = directory / (hashlib.sha256(str(source).encode()).hexdigest()[:12] + '-' + source.name + '.o')
            cpp = source.suffix in ('.mm', '.cc', '.cpp', '.cxx', '.c++')
            compiler = os.environ.get('CXX', 'clang++') if cpp else os.environ.get('CC', 'clang')
            # Prefer the native framework headers in the adapters themselves.
            # WebKitGTK's webkit/webkit.h and the SDK's WebKit/WebKit.h collide
            # on case-insensitive filesystems.
            command = [compiler, *(framework_cflags if source in sdk_sources else []),
                       *common, '-I' + str(source.parent)]
            if swift_header:
                command += ['-I' + str(swift_header.parent)]
            if cpp:
                command += ['-std=' + settings.get('CLANG_CXX_LANGUAGE_STANDARD', 'gnu++17')]
            if source.suffix in ('.m', '.mm'):
                command += ['-fobjc-arc' if settings.get('CLANG_ENABLE_OBJC_ARC') == 'YES' else '-fno-objc-arc']
            # As Xcode does: warning flags, then other flags, then the file's own.
            xcode_flags = [flag for value in (settings.get('WARNING_CFLAGS'), settings.get('OTHER_CFLAGS'),
                                              file_settings.get('COMPILER_FLAGS'))
                           for flag in project.flags(value, ref, settings)]
            # Apple Clang's explicit opt-out is unknown to upstream Clang.
            xcode_flags = [flag for flag in xcode_flags if flag != '-fno-bounds-safety']
            newest = max(newest_header, source.stat().st_mtime_ns, self.compiler_time(compiler))
            inputs = [swift_header] if swift_header else []
            # Xcode includes the prefix header in C and C++ sources, too.
            prefix = settings.get('GCC_PREFIX_HEADER')
            if prefix:
                prefix = project.root / project.expand(prefix, ref, settings)
                if str(settings.get('GCC_PRECOMPILE_PREFIX_HEADER', 'NO')).upper() == 'YES':
                    # Which one is decided once all the target's sources are known.
                    prefixed.append((command, len(command), inputs, prefix, source, xcode_flags))
                else:
                    command += ['-include', str(prefix)]
            command += xcode_flags
            command += ['-c', str(source), '-o', str(obj)]
            objects.append(obj)
            self.object_sources[obj] = (source,)
            # The Swift header is written by this build, so its time is read when
            # the file is compiled, after the Swift sources.
            self.commands.append((command, obj, newest, inputs, []))
        self.use_prefix_headers(prefixed, newest_header)
        if swift_sources:
            swiftc = os.environ.get('SWIFTC')
            if not swiftc and not os.environ.get('GNUSTEP_TOOLCHAIN'):
                swiftc = shutil.which('swiftc')
            if not swiftc and os.environ.get('GNUSTEP_TOOLCHAIN'):
                raise ValueError(f"Swift sources require swiftc, and the toolchain in {os.environ['GNUSTEP_TOOLCHAIN']} "
                                 'has none: set the user default GNUstepSwift to YES and make the toolchain again '
                                 'with Make Toolchain.')
            if not swiftc:
                raise ValueError('Swift sources require swiftc.')
            compiler_path = shutil.which(swiftc)
            if compiler_path is None:
                raise FileNotFoundError(swiftc)
            newest_header = max(newest_header, Path(compiler_path).stat().st_mtime_ns)
            # The toolchain's Swift modules (Foundation, FoundationEssentials):
            # an object compiled before they were made again names the
            # libraries they had then for the linker.
            if os.environ.get('GNUSTEP_TOOLCHAIN'):
                modules = Path(os.environ['GNUSTEP_TOOLCHAIN']).glob('sysroot/*/*/lib/swift/linux/*.swiftmodule')
                newest_header = max([newest_header, *(module.stat().st_mtime_ns for module in modules)])
            obj = directory / 'SwiftSources.o'
            # Diagnostics as clang writes them, one line each, which
            # ProjectCenter's issue list reads; Swift's own style adds
            # snippet lines that repeat them.
            command = [swiftc, '-whole-module-optimization', '-module-name', module_name,
                       '-module-cache-path', str(directory / 'SwiftModuleCache'), '-diagnostic-style=llvm']
            if (project, ref) not in self.selected_targets or all(source.name != 'main.swift' for source in swift_sources):
                command.append('-parse-as-library')
            if settings.get('SWIFT_VERSION'):
                command += ['-swift-version', str(settings['SWIFT_VERSION']).split('.')[0]]
            if settings.get('SWIFT_OPTIMIZATION_LEVEL'):
                command += words(settings['SWIFT_OPTIMIZATION_LEVEL'])
            # The Objective-C headers Swift imports are read with the runtime
            # version GNUstep is built for: without it clang falls back to an
            # older one and ignores newer features such as direct properties.
            for flag in common:
                if flag.startswith(('-I', '-D', '-fobjc-runtime=')):
                    command += ['-Xcc', flag]
            for dependency in self.shared_dependencies((project, ref)):
                if self.is_dynamic_framework(*dependency):
                    modules = self.product_path(*dependency).parent / 'Modules'
                    if any(modules.glob('*.swiftmodule')):
                        command += ['-I', str(modules)]
            if settings.get('SWIFT_OBJC_BRIDGING_HEADER'):
                header = project.root / project.expand(settings['SWIFT_OBJC_BRIDGING_HEADER'], ref, settings)
                command += ['-import-objc-header', str(header)]
                newest_header = max(newest_header, header.stat().st_mtime_ns)
            swift_flags = settings.get('OTHER_SWIFT_FLAGS', '')
            if isinstance(swift_flags, str):
                command += words(project.expand(swift_flags, ref, settings))
            else:
                command += [project.expand(flag, ref, settings) for flag in words(swift_flags)]
            if swift_header:
                swift_header.parent.mkdir(exist_ok=True)
                command += ['-emit-objc-header', '-emit-objc-header-path', str(swift_header)]
            module_file = None
            if self.is_dynamic_framework(project, ref):
                module_file = directory / 'SwiftModule' / (module_name + '.swiftmodule')
                module_file.parent.mkdir(exist_ok=True)
                command += ['-emit-module', '-emit-module-path', str(module_file)]
            command += ['-c', *map(str, swift_sources), '-o', str(obj)]
            self.swift_objects.add(obj)
            objects.append(obj)
            self.object_sources[obj] = tuple(swift_sources)
            self.commands.append((command, obj, max(newest_header, *(p.stat().st_mtime_ns for p in swift_sources)),
                                  [], [path for path in (swift_header, module_file) if path]))
        return objects

    def compiler_time(self, compiler):
        """When the compiler was installed: objects kept from an earlier
        build, as Archive keeps them, are made again by a new compiler."""
        if compiler not in self.compiler_times:
            path = shutil.which(compiler)
            self.compiler_times[compiler] = Path(path).resolve().stat().st_mtime_ns if path else 0
        return self.compiler_times[compiler]

    def use_prefix_headers(self, prefixed, newest_header):
        """As Xcode does with GCC_PRECOMPILE_PREFIX_HEADER: each prefix header
        compiled once for the sources that share its language and flags, in
        this target and in the others. Each source's own folder and warning
        flags are left out: they do not change what the header holds. A
        header that would serve a single source is included as text, as
        compiling it first would only make that source wait."""
        groups = {}
        for command, at, inputs, prefix, source, xcode_flags in prefixed:
            language = {'.m': 'objective-c', '.mm': 'objective-c++', '.c': 'c'}.get(source.suffix, 'c++')
            flags = [flag for flag in command[:at] if flag != '-I' + str(source.parent)] + xcode_flags
            key = shlex.join([flag for flag in flags if not is_warning_flag(flag)]
                             + ['-x', language + '-header', str(prefix)])
            pch = (self.build_dir / 'PrefixHeaders'
                   / (hashlib.sha256(key.encode()).hexdigest()[:12] + '-' + prefix.name + '.pch'))
            groups.setdefault(pch, []).append((command, at, inputs, prefix, flags, language))
        for pch, users in groups.items():
            if len(users) < 2 and pch not in self.prefix_headers:
                for command, at, _, prefix, _, _ in users:
                    command[at:at] = ['-include', str(prefix)]
                continue
            for command, at, inputs, _, _, _ in users:
                command[at:at] = ['-include-pch', str(pch)]
                inputs.append(pch)
            if pch in self.prefix_headers:
                continue
            self.prefix_headers.add(pch)
            pch.parent.mkdir(parents=True, exist_ok=True)
            command, _, inputs, prefix, flags, language = users[0]
            # -c as the sources have it: without it, linker inputs in the
            # flags, as OTHER_CFLAGS' -framework Cocoa, make clang link too
            # ("cannot specify -o when generating multiple output files").
            # Clang finds some of the sources' flags, as -fobjc-exceptions,
            # unused for a header alone.
            self.commands.append(([*flags, '-Wno-unused-command-line-argument',
                                   '-c', '-x', language + '-header', str(prefix), '-o', str(pch)], pch,
                                  max(newest_header, self.compiler_time(command[0])),
                                  [path for path in inputs if path != pch], []))

    def compile_one(self, entry):
        command, obj, newest, inputs, outputs = entry
        signature = obj.with_suffix('.command')
        key = shlex.join(command)
        newest = max([newest, *(p.stat().st_mtime_ns for p in inputs if p.exists())])
        # Swift can generate a different header without rewriting identical
        # object code. The signature marks when the command last succeeded.
        if (obj.exists() and signature.exists() and signature.read_text() == key
                and max(obj.stat().st_mtime_ns, signature.stat().st_mtime_ns) > newest
                and all(p.exists() for p in outputs)):
            return
        title = (('Precompile ' + command[-3]) if obj in self.prefix_headers
                 else 'Compile ' + command[command.index('-c') + 1])
        write_output((title + '\n').encode())
        # Compiles run side by side: each one's diagnostics are written when
        # it ends, in one piece, so that their lines do not run together.
        result = subprocess.run(command, capture_output=True)
        write_output(result.stdout, result.stderr)
        if result.returncode:
            raise subprocess.CalledProcessError(result.returncode, command)
        signature.write_text(key)

    def resources(self, project, ref, destination):
        for fileid, _ in project.files(ref, 'PBXResourcesBuildPhase'):
            source = self.file_path(project, ref, fileid)
            if source.suffix == '.xcassets':
                # Preserve raster image sets, including the configured app icon.
                for image in source.rglob('*'):
                    if image.suffix.lower() in ('.png', '.jpg', '.jpeg'):
                        shutil.copy2(image, destination / image.name)
                self.color_assets(source, destination / 'Colors')
                print(f'note: copied raster images from asset catalog: {source}', file=sys.stderr)
                continue
            if source.suffix == '.icon':
                # Xcode compiles Icon Composer documents into the app icon
                # (see app_icon); they are not resources of the bundle.
                if not source.is_dir():
                    print(f'warning: the Icon Composer document {source} is missing', file=sys.stderr)
                continue
            target = destination / source.name
            if source.parent.suffix == '.lproj':
                target = destination / source.parent.name / source.name
            target.parent.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, target, dirs_exist_ok=True)
            else:
                shutil.copy2(source, target)

    def color_assets(self, catalog, destination):
        """Install color sets by their asset names, including opted-in namespaces."""
        for contents in sorted(catalog.rglob('*.colorset/Contents.json')):
            relative = contents.relative_to(catalog)
            folder = catalog
            namespace = destination
            for group in relative.parts[:-2]:
                folder /= group
                metadata = folder / 'Contents.json'
                if metadata.is_file():
                    properties = json.loads(metadata.read_text(encoding='utf-8')).get('properties', {})
                    if properties.get('provides-namespace') is True:
                        namespace /= group
            target = namespace / contents.parent.name / contents.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(contents, target)

    def app_icon(self, project, ref, settings, destination):
        """Copies the largest image of the target's app icon set
        (ASSETCATALOG_COMPILER_APPICON_NAME) as <name>.<extension> and
        returns its file name, or None."""
        name = project.expand(settings.get('ASSETCATALOG_COMPILER_APPICON_NAME', ''), ref, settings)
        if not name:
            return None
        for fileid, _ in project.files(ref, 'PBXResourcesBuildPhase'):
            catalog = project.paths[fileid]
            folder = catalog / (name + '.appiconset')
            if catalog.suffix != '.xcassets' or not folder.is_dir():
                continue
            def pixels(entry):
                try:
                    size = float(str(entry.get('size', '0')).split('x')[0])
                    scale = float(str(entry.get('scale', '1x')).rstrip('x'))
                except ValueError:
                    return 0
                return size * scale
            try:
                entries = json.loads((folder / 'Contents.json').read_text()).get('images', [])
            except (OSError, ValueError):
                entries = []
            images = [(pixels(e), folder / e['filename']) for e in entries
                      if e.get('filename') and (folder / e['filename']).is_file()]
            images += [(0, f) for f in sorted(folder.iterdir())
                       if f.suffix.lower() in ('.png', '.svg') and f not in [i for _, i in images]]
            images = [i for i in images if i[1].suffix.lower() in ('.png', '.svg')]
            if not images:
                break
            # Desktops show icons up to 512 pixels; a larger one is only bigger.
            fitting = [i for i in images if i[0] <= 512]
            _, image = max(fitting or images, key=lambda i: i[0])
            icon = name + image.suffix.lower()
            shutil.copy2(image, destination / icon)
            print(f'note: application icon: {image.relative_to(project.root)}', file=sys.stderr)
            return icon
        for fileid, _ in project.files(ref, 'PBXResourcesBuildPhase'):
            document = self.file_path(project, ref, fileid)
            if document.suffix == '.icon' and document.stem == name:
                image = self.icon_composer_image(document)
                if image is None:
                    break
                icon = name + image.suffix.lower()
                shutil.copy2(image, destination / icon)
                print(f'note: application icon: the layer {image.name} of {document.name}', file=sys.stderr)
                return icon
        print(f'warning: the app icon set {name} is not in an asset catalog of the target', file=sys.stderr)
        return None

    @staticmethod
    def icon_composer_image(document):
        """Returns the image of the top layer of an Icon Composer document
        (<name>.icon), or None. Its other layers, fills and effects are not
        composed: GNUstep shows one image."""
        assets = document / 'Assets'
        try:
            groups = json.loads((document / 'icon.json').read_text()).get('groups', [])
        except (OSError, ValueError):
            groups = []
        names = [layer.get('image-name') for group in groups for layer in group.get('layers', [])]
        images = [assets / n for n in names if n] + (sorted(assets.iterdir()) if assets.is_dir() else [])
        return next((i for i in images if i.suffix.lower() in ('.png', '.svg') and i.is_file()), None)

    def external_libraries(self, targets, libs):
        """Adds the libraries that the targets' Link Binary With Libraries
        phases name to libs."""
        # Native SDK frameworks are supplied by GNUstep; local products are
        # compiled above. Unknown external libraries must not disappear silently.
        sdk_libraries = {
            'Carbon': (),  # GNUstep supplies the virtual key codes in Carbon/Carbon.h.
            'CoreFoundation': ('-lgnustep-corebase',),
            'CoreGraphics': ('-lopal',),
            'CoreServices': ('-lgnustep-corebase',),  # CoreBase has its FSEvents.
            'ExceptionHandling': (),  # There is no NSExceptionHandler in GNUstep.
            'IOKit': (),  # There is no Apple IOKit library in GNUstep.
            'Network': (),  # There is no Apple Network library in GNUstep.
            'Quartz': ('-lQuartzCore',),  # Quartz reexports QuartzCore on macOS.
            'QuartzCore': ('-lQuartzCore',),
            'Security': (),  # There is no Apple Security library in GNUstep.
            'UniformTypeIdentifiers': ('-lgnustep-gui',),
            'UserNotifications': (),  # GNUstep's NSUserNotification is in Foundation.
            'OpenGL': ('-lGL',),
            'libGL': ('-lGL',),
            'libEGL': ('-lEGL',),
            'libicucore': ('-licui18n', '-licuuc', '-licudata'),
            'libxml2': ('-lxml2',),
            'libz': ('-lz',),
        }
        for p, r in targets:
            for fileid, _ in p.files(r, 'PBXFrameworksBuildPhase'):
                file = p.objects[fileid]
                stem = Path(file.get('path', '')).stem
                if stem in self.replacements:
                    print(f'note: {stem}: {self.replacements[stem]}', file=sys.stderr)
                elif self.dependency(p, r, fileid) or stem in ('Cocoa', 'Foundation', 'AppKit'):
                    continue
                elif stem in sdk_libraries:
                    for library in sdk_libraries[stem]:
                        if library not in libs:
                            libs.append(library)
                elif (file.get('sourceTree', '<group>') != 'SDKROOT'
                      and Path(file.get('path', '')).suffix in ('.a', '.so')
                      and fileid in p.paths and p.paths[fileid].is_file()):
                    # A library in the project's folders that no target
                    # makes, such as one a vendored autotools build left:
                    # linked by its path, as Xcode does.
                    if str(p.paths[fileid]) not in libs:
                        libs.append(str(p.paths[fileid]))
                else:
                    raise ValueError(f'Unsupported external library: {file.get("path")} '
                                     f'(target {p.objects[r]["name"]} in {p.path}, '
                                     f'sourceTree={file.get("sourceTree", "<group>")})')

    def theme_link_flags(self, include_provider):
        if not self.theme_package:
            return []
        flags = words(output(['pkg-config', '--libs', self.theme_package]))
        if include_provider:
            return flags
        # A theme provider is an application-linked static archive. Keep the
        # provider and its entry point in the executable, while frameworks
        # and the SDK adapter can link to its external toolkit libraries.
        libraries = []
        provider = False
        for flag in flags:
            if flag in ('-Wl,--whole-archive', '-Wl,-all_load'):
                provider = True
            elif flag in ('-Wl,--no-whole-archive', '-Wl,-noall_load'):
                provider = False
            elif not provider and flag not in ('-Wl,--export-dynamic', '-Wl,-export_dynamic'):
                libraries.append(flag)
        return libraries

    def runtime_libraries(self, target, gui=True, external=True, include_provider=True):
        libs = self.theme_link_flags(include_provider) if gui else []
        libs += words(output(['gnustep-config', '--gui-libs' if gui else '--base-libs']))
        folders = [path_in_build_environment(flag[2:]) for flag in libs if flag.startswith('-L')]
        # CoreFoundation, dispatch and CoreGraphics can be included by
        # Foundation and AppKit without appearing in the Xcode link phase.
        if '-ldispatch' not in libs and any((folder / name).exists()
                                            for folder in folders for name in ('libdispatch.so', 'libdispatch.a')):
            libs.append('-ldispatch')
        link_corebase(libs, folders)
        if gui and '-lopal' not in libs and any((folder / name).exists()
                                                for folder in folders for name in ('libopal.so', 'libopal.a')):
            libs.append('-lopal')
        if self.sdk and gui:
            libs += self.sdk.link_flags()
            _, framework_libs = self.sdk_framework_flags(target)
            libs += framework_libs
        if external:
            targets = self.closure(target, linking=True)
            self.external_libraries(targets, libs)
            for dependency in targets:
                libs += self.pkg_config_flags(dependency, '--libs')
        return libs

    def static_dependencies(self, target):
        """Archives incorporated into this product, stopping at shared libraries."""
        result = set()
        pending = list(self.link_requirements.get(target, []))
        while pending:
            dependency = pending.pop()
            if dependency in result or self.is_tool(*dependency) or self.is_dynamic_library(*dependency):
                continue
            result.add(dependency)
            pending.extend(self.link_requirements.get(dependency, []))
        return [dependency for dependency in self.ordered if dependency in result]

    def links_appkit(self, target):
        """Whether the target, or a library it links, has AppKit (or Cocoa,
        which holds it) in its Link Binary With Libraries phase."""
        for p, r in self.closure(target, linking=True):
            for fileid, _ in p.files(r, 'PBXFrameworksBuildPhase'):
                if Path(p.objects[fileid].get('path', '')).stem in ('AppKit', 'Cocoa'):
                    return True
        return False

    def shared_dependencies(self, target):
        return [dependency for dependency in self.closure(target, linking=True)
                if dependency != target and self.is_dynamic_library(*dependency)]

    def relative_rpaths(self, origins, directories):
        paths = []
        for origin in origins:
            for directory in directories:
                relative = os.path.relpath(directory, origin)
                value = '$ORIGIN' if relative == '.' else '$ORIGIN/' + relative
                if value not in paths:
                    paths.append(value)
        return ['-Wl,-rpath,' + path for path in paths]

    def link_inputs(self, target, target_objects, products, executable, application=False):
        static = self.static_dependencies(target)
        archives = [products[dependency] for dependency in static if dependency in products]
        shared = [products[dependency] for dependency in self.shared_dependencies(target)]
        if self.sdk_library:
            shared.append(self.sdk_library)
        # Swift's autolink entries have to reach the Swift driver directly,
        # including those from static library targets.
        objects = list(target_objects[target])
        objects.extend(sorted({obj for dependency in static for obj in target_objects[dependency]
                               if obj in self.swift_objects and obj not in objects}))
        flags = ['-Wl,--whole-archive', *map(str, archives), '-Wl,--no-whole-archive'] if archives else []
        if shared:
            flags += ['-Wl,--no-as-needed', *map(str, shared), '-Wl,--as-needed']
        directories = [library.parent for library in shared]
        if application:
            directories += [products[dependency].parent for dependency in self.closure(target)
                            if dependency != target and self.is_dynamic_library(*dependency) and products[dependency] not in shared]
        if directories:
            origins = [executable.parent]
            if self.is_dynamic_framework(*target):
                origins.append(self.product_path(*target).parent)
            if application:
                # The executable can move with the app, including frameworks
                # and libraries stored in its Frameworks directory.
                directories = [executable.parent / 'Frameworks' / directory.relative_to(self.build_dir)
                               for directory in directories] + directories
            flags += self.relative_rpaths(origins, directories)
        return objects, flags, archives + shared

    def linker_path(self, value):
        path = Path(value)
        if WINDOWS and re.match(r'^[A-Za-z]:[\\/]', value):
            path = posix_path(path)
        return path.resolve() if path.is_absolute() else path

    def linker_library_objects(self, value):
        path = self.linker_path(value)
        if path in self.library_objects:
            return self.library_objects[path]
        matches = [members for binary, members in self.library_objects.items() if binary.name == path.name]
        return matches[0] if len(matches) == 1 else []

    def linker_reference_objects(self, context):
        """Find the object named by an lld reference, including archive members."""
        value, _, _ = context.partition(':(')
        archive = context.rpartition(' in archive ')[2] if ' in archive ' in context else None
        member = re.fullmatch(r'(.+?\.a)\((.+)\)', value)
        if member:
            archive, value = member.groups()
        if not value.endswith(('.o', '.obj')):
            return []
        path = self.linker_path(value)
        if path in self.object_sources:
            return [path]
        objects = self.linker_library_objects(archive) if archive else self.object_sources
        matches = [obj for obj in objects if obj.name == path.name]
        return matches if len(matches) == 1 else []

    def undefined_objects(self, symbol, objects):
        """A shared-library error names the DSO; recover its referencing objects."""
        pending = list(dict.fromkeys(obj for obj in objects if obj not in self.undefined_symbols))
        for start in range(0, len(pending), 64):
            batch = pending[start:start + 64]
            try:
                result = subprocess.run([os.environ.get('NM', 'nm'), '-P', '-u', '-C', *map(str, batch)],
                                        capture_output=True, text=True, errors='replace')
            except OSError:
                break
            self.undefined_symbols.update({obj: set() for obj in batch})
            current = batch[0] if len(batch) == 1 else None
            names = {str(obj): obj for obj in batch}
            for line in result.stdout.splitlines():
                if line.endswith(':'):
                    current = names.get(line[:-1])
                elif current is not None:
                    match = re.fullmatch(r'(.*?)\s+U(?:\s+.*)?', line)
                    if match:
                        self.undefined_symbols[current].add(match[1])
        return list(dict.fromkeys(obj for obj in objects if symbol in self.undefined_symbols.get(obj, ())))

    def linker_source_location(self, reference, objects):
        sources = list(dict.fromkeys(source for obj in objects for source in self.object_sources.get(obj, ())))
        # With debug information lld prints a basename followed by the full
        # path and line in parentheses. Without it, use the object's source.
        full = (re.fullmatch(r'(.*) \(((?:/|[A-Za-z]:[\\/]).+)\)', reference)
                or re.fullmatch(r'(.*) \((.+)\)', reference))
        locations = [full[2], full[1]] if full else [reference]
        for location in locations:
            match = re.fullmatch(r'(.*?):([0-9]+)(?::([0-9]+))?', location)
            if match:
                location, line, column = match[1], int(match[2]), int(match[3] or 0)
            else:
                line, column = 0, 0
            if not location:
                continue
            path = self.linker_path(location)
            if (path.is_absolute() and path.is_file() and
                    path.suffix.lower() in ('.c', '.m', '.mm', '.cc', '.cpp', '.cxx', '.h', '.hh', '.hpp', '.inc', '.swift', '.s')):
                return path, line, column
            matches = [source for source in sources if source.name == path.name]
            if not matches:
                matches = list({source for paths in self.object_sources.values() for source in paths
                                if source.name == path.name})
            if len(matches) == 1:
                return matches[0], line, column
        if len(sources) == 1:
            return sources[0], 0, 0
        return None

    def linker_diagnostics(self, diagnostics):
        """Emit clang-style locations for undefined symbols, preserving lld's details."""
        lines = diagnostics.splitlines(keepends=True)
        result = []
        index = 0
        while index < len(lines):
            line = lines[index]
            error = re.search(r'\berror: (undefined (?:symbol|reference)(?: due to [^:]+)?: (.+?))\s*$', line)
            if error is None:
                result.append(line)
                index += 1
                continue
            end = index + 1
            while end < len(lines) and lines[end].lstrip().startswith('>>>'):
                end += 1
            details = lines[index + 1:end]
            locations = []
            reference = ''
            for detail in details:
                text = detail.lstrip()[3:].strip()
                if text.startswith('referenced by '):
                    if reference:
                        location = self.linker_source_location(reference, [])
                        if location:
                            locations.append(location)
                    reference = text[len('referenced by '):]
                    library = reference.split(' (disallowed by ', 1)[0]
                    members = self.linker_library_objects(library)
                    if members:
                        for obj in self.undefined_objects(error[2], members):
                            location = self.linker_source_location('', [obj])
                            if location:
                                locations.append(location)
                        reference = ''
                else:
                    objects = self.linker_reference_objects(text)
                    location = self.linker_source_location(reference, objects)
                    if location:
                        locations.append(location)
                    reference = ''
            if reference:
                location = self.linker_source_location(reference, [])
                if location:
                    locations.append(location)
            locations = list(dict.fromkeys(locations))
            precise = {source for source, row, _ in locations if row}
            locations = [location for location in locations if location[1] or location[0] not in precise]
            locations.sort(key=lambda location: location[1] == 0)
            if locations:
                for position, (source, row, column) in enumerate(locations):
                    message = f'error: {error[1]}' if position == 0 else f'note: {error[2]} also referenced here'
                    result.append(f'{native_path(source)}:{row}:{column}: {message}\n')
            else:
                result.append(line)
            result.extend(details)
            index = end
        return ''.join(result)

    def native_link(self, executable, objects, flags, libs, inputs, shared=False, extra_inputs=()):
        swift = any(obj in self.swift_objects for obj in objects)
        if swift:
            swiftc = os.environ.get('SWIFTC') or shutil.which('swiftc')
            command = [swiftc, *(['-emit-library'] if shared else []), *map(str, objects), '-o', str(executable)]
            for flag in [*flags, *libs, '-lstdc++']:
                command += ['-Xclang-linker', flag]
        else:
            command = [os.environ.get('CXX', 'clang++'), *(['-shared'] if shared else []), *map(str, objects),
                       *flags, '-o', str(executable), *libs]
        signature = self.build_dir / 'LinkCommands' / (hashlib.sha256(str(executable).encode()).hexdigest() + '.command')
        key = shlex.join(command)
        if (not executable.exists() or not signature.exists() or signature.read_text() != key
                or any(path.stat().st_mtime_ns > executable.stat().st_mtime_ns
                       for path in [*objects, *inputs, *extra_inputs])):
            executable.parent.mkdir(parents=True, exist_ok=True)
            signature.unlink(missing_ok=True)
            result = subprocess.run(command, stderr=subprocess.PIPE, text=True, errors='replace')
            if result.stderr:
                sys.stderr.write(self.linker_diagnostics(result.stderr) if result.returncode else result.stderr)
            result.check_returncode()
            signature.parent.mkdir(parents=True, exist_ok=True)
            signature.write_text(key)
        if shared:
            members = list(objects)
            for path in inputs:
                if path.suffix == '.a':
                    members.extend(self.library_objects.get(path.resolve(), ()))
            self.library_objects[executable.resolve()] = members

    def setup_framework(self, project, ref):
        product = self.product_path(project, ref)
        framework = product.parent
        version = self.library_binary(project, ref).parent
        version.mkdir(parents=True, exist_ok=True)
        for folder in ('Headers', 'Modules', 'Resources'):
            path = version / folder
            if path.exists():
                shutil.rmtree(path)
            path.mkdir()
        links = [(framework / 'Versions' / 'Current', 'A'),
                 (version / product.name, self.library_binary(project, ref).name)]
        for name in (product.name, self.library_binary(project, ref).name, 'Headers', 'Modules', 'Resources'):
            links.append((framework / name, 'Versions/Current/' + name))
        for path, target in links:
            if path.is_symlink() and os.readlink(path) == target:
                continue
            if path.is_dir() and not path.is_symlink():
                shutil.rmtree(path)
            else:
                path.unlink(missing_ok=True)
            path.symlink_to(target)

    def install_framework_headers(self, project, ref):
        framework = self.product_path(project, ref).parent
        headers = framework / 'Headers'
        namespace = self.build_dir / 'Headers' / self.name(project, ref)
        for fileid, settings in project.files(ref, 'PBXHeadersBuildPhase'):
            if 'Public' not in settings.get('ATTRIBUTES', []):
                continue
            path = self.file_path(project, ref, fileid)
            if (namespace / path.name).is_file():
                path = namespace / path.name
            if path.is_file():
                shutil.copy2(path, headers / path.name)
        module = self.module_name(project, ref)
        umbrella = namespace / (module + '.h')
        if umbrella.is_file() and not (headers / umbrella.name).exists():
            shutil.copy2(umbrella, headers / umbrella.name)
        for path in (self.directory(project, ref) / 'SwiftHeader').glob('*.h'):
            shutil.copy2(path, headers / path.name)
        for path in (self.directory(project, ref) / 'SwiftModule').glob('*'):
            if path.is_file():
                shutil.copy2(path, framework / 'Modules' / path.name)
        public = sorted(headers.glob('*.h'))
        if public:
            if (headers / (module + '.h')).is_file():
                lines = [f'  umbrella header "{module}.h"', '  export *', '  module * { export * }']
            else:
                lines = [f'  header "{path.name}"' for path in public] + ['  export *']
            (framework / 'Modules' / 'module.modulemap').write_text(
                'framework module ' + module + ' {\n' + '\n'.join(lines) + '\n}\n')

    def framework_registration(self, project, ref, objects):
        """GNUstep's NSFramework_ class associates Objective-C classes with their bundle."""
        classes = set()
        nm = os.environ.get('NM', 'nm')
        for start in range(0, len(objects), 64):
            symbols = output([nm, '-P', '-g', '--defined-only', *objects[start:start + 64]])
            for line in symbols.splitlines():
                match = re.match(r'(?:\._OBJC_CLASS_|__objc_class_name_)([A-Za-z0-9_.$]+)\s', line)
                if match:
                    classes.add(match[1])
        if not classes:
            return None
        name = self.name(project, ref).replace('_', '__').replace('-', '_0').replace('+', '_1')
        marker = 'NSFramework_' + name
        if not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', marker):
            raise ValueError(f'Cannot register Objective-C classes for framework {self.name(project, ref)}')
        directory = self.directory(project, ref)
        source = directory / (marker + '.m')
        obj = directory / (marker + '.o')
        names = ', '.join('@"' + value + '"' for value in sorted(classes))
        contents = ('#import <Foundation/Foundation.h>\n'
                    f'@interface {marker} : NSObject\n@end\n@implementation {marker}\n'
                    '+ (NSString *)frameworkVersion { return @"A"; }\n'
                    f'static NSString *allClasses[] = {{{names}, NULL}};\n'
                    '+ (NSString *const *)frameworkClasses { return allClasses; }\n@end\n')
        if not source.exists() or source.read_text() != contents:
            source.write_text(contents)
        command = [os.environ.get('CC', 'clang'), *words(output(['gnustep-config', '--objc-flags'])),
                   '-fPIC', '-fno-objc-arc', '-c', str(source), '-o', str(obj)]
        self.object_sources[obj] = (source,)
        self.compile_one((command, obj, source.stat().st_mtime_ns, [], []))
        return obj

    def prepare_framework_resources(self, project, ref):
        resources = self.product_path(project, ref).parent / 'Resources'
        self.resources(project, ref, resources)
        if self.sdk:
            self.sdk.prepare_resources(resources)
        info = self.bundle_info(project, ref)
        name = self.name(project, ref)
        info.update(CFBundleExecutable=name, NSExecutable=name, CFBundlePackageType='FMWK')
        (resources / 'Info-gnustep.plist').write_bytes(plistlib.dumps(info))

    def link_shared_library(self, project, ref, target_objects, products):
        target = (project, ref)
        executable = self.library_binary(project, ref)
        product = self.product_path(project, ref)
        framework = self.is_dynamic_framework(project, ref)
        resources_first = self.resources_before_link(project, ref)
        if framework:
            self.install_framework_headers(project, ref)
            if resources_first:
                self.prepare_framework_resources(project, ref)
        if resources_first:
            self.run_shell_phases(project, ref, 'after_resources', product)
        objects, flags, inputs = self.link_inputs(target, target_objects, products, executable)
        if framework:
            members = list(objects)
            for dependency in self.static_dependencies(target):
                members.extend(obj for obj in target_objects[dependency] if obj not in members)
            registration = self.framework_registration(project, ref, members)
            if registration:
                objects.append(registration)
        # A framework's own definitions are bound within its shared library,
        # including data symbols whose names another framework also uses.
        flags += ['-Wl,-soname,' + executable.name, '-Wl,-Bsymbolic']
        self.native_link(executable, objects, flags, self.runtime_libraries(target, include_provider=False), inputs, shared=True)
        products[target] = executable
        self.run_shell_phases(project, ref, 'after_link', product)
        if not resources_first:
            if framework:
                self.prepare_framework_resources(project, ref)
            self.run_shell_phases(project, ref, 'after_resources', product)

    def build_sdk_library(self, pool, include):
        if not self.separate_sdk or not self.sdk.SOURCES:
            return
        start = len(self.commands)
        objects = self.compile_target(*self.selected, include, sdk_only=True)
        self.compile_commands(pool, self.commands[start:])
        executable = self.build_dir / 'libProjectCenterSDK.so'
        self.native_link(executable, objects, ['-Wl,-soname,' + executable.name],
                         self.runtime_libraries(self.selected, external=False, include_provider=False), [], shared=True)
        self.sdk_library = executable

    def embed_shared_libraries(self, target, products, destination):
        dependencies = {dependency for dependency in self.closure(target)
                        if dependency != target and self.is_dynamic_library(*dependency)}
        for tool in self.closure(target):
            if self.is_tool(*tool):
                dependencies.update(dependency for dependency in self.closure(tool)
                                    if self.is_dynamic_library(*dependency))
        libraries = [products[dependency] for dependency in self.ordered if dependency in dependencies]
        if self.sdk_library:
            libraries.append(self.sdk_library)
        sources = [self.build_dir / library.relative_to(self.build_dir).parts[0] for library in libraries]
        names = {source.name for source in sources}
        manifest = self.directory(*target) / 'embedded-frameworks.json'
        private = destination.with_name('PrivateFrameworks')

        def remove(path):
            if path.is_dir() and not path.is_symlink():
                shutil.rmtree(path)
            else:
                path.unlink(missing_ok=True)

        if manifest.is_file():
            for name in set(json.loads(manifest.read_text())) - names:
                if name not in ('', '.', '..') and Path(name).name == name:
                    remove(destination / name)
                    alias = private / name
                    if not private.is_symlink() and alias.is_symlink() and os.readlink(alias) == '../Frameworks/' + name:
                        alias.unlink()
        if not sources:
            manifest.unlink(missing_ok=True)
            return
        destination.mkdir(parents=True, exist_ok=True)
        # NSBundle on GNUstep calls this directory PrivateFrameworks. Keep
        # the conventional Frameworks layout used by Xcode build products too.
        if not private.exists() and not private.is_symlink():
            private.symlink_to(destination.name, target_is_directory=True)
        for source in sources:
            dest = destination / source.name
            remove(dest)
            if source.is_dir():
                shutil.copytree(source, dest, symlinks=True)
            else:
                shutil.copy2(source, dest)
            if private.is_dir() and not private.is_symlink():
                alias = private / source.name
                if not alias.exists() and not alias.is_symlink():
                    alias.symlink_to('../Frameworks/' + source.name)
        temporary = manifest.with_suffix('.tmp')
        temporary.write_text(json.dumps(sorted(names)))
        temporary.replace(manifest)

    def link_tool(self, tool, target_objects, products, destination):
        """Links a command-line tool that a target depends on, as Sparkle's
        Autoupdate, and puts it in the application bundle beside the
        application's executable, where NSBundle finds an auxiliary
        executable."""
        project, ref = tool
        name = self.name(project, ref)
        executable = self.directory(project, ref) / (name + ('.exe' if WINDOWS else ''))
        resources_first = self.resources_before_link(project, ref)
        if resources_first:
            self.run_shell_phases(project, ref, 'after_resources', executable)
        objects, flags, inputs = self.link_inputs(tool, target_objects, products, executable, application=True)
        # A tool that links AppKit, as TextMate's mate does for NSWorkspace,
        # needs gnustep-gui; other tools only Foundation.
        themed = self.separate_sdk or bool(self.theme_package and self.shared_dependencies(tool))
        # It draws no window, so it gets the theme's libraries, not the theme.
        libs = self.runtime_libraries(tool, gui=themed or self.links_appkit(tool), include_provider=themed)
        self.native_link(executable, objects, flags, libs, inputs)
        self.run_shell_phases(project, ref, 'after_link', executable)
        if not resources_first:
            self.run_shell_phases(project, ref, 'after_resources', executable)
        if destination is not None:
            shutil.copy2(executable, destination / executable.name)

    def archive_objects(self, archive, members):
        archive.parent.mkdir(parents=True, exist_ok=True)
        command = [os.environ.get('AR', 'ar'), 'rcs', str(archive), *map(str, members)]
        signature = archive.with_suffix('.command')
        key = shlex.join(command)
        if (not archive.exists() or not signature.exists() or signature.read_text() != key
                or any(obj.stat().st_mtime_ns > archive.stat().st_mtime_ns for obj in members)):
            temporary = archive.with_suffix('.tmp.a')
            temporary.unlink(missing_ok=True)
            subprocess.run([*command[:2], str(temporary), *command[3:]], check=True)
            temporary.replace(archive)
            signature.write_text(key)
        self.library_objects[archive.resolve()] = list(members)

    def compile_commands(self, pool, commands):
        # Swift first: its headers are imported by the other sources.
        swift = [entry for entry in commands if entry[1] in self.swift_objects]
        list(pool.map(self.compile_one, swift))
        # Then the prefix headers, which the other sources read. Each source
        # waits for its own one only. The headers are queued first, so they
        # all have a thread before any source waits for one.
        headers = {entry[1]: pool.submit(self.compile_one, entry)
                   for entry in commands if entry[1] in self.prefix_headers}

        def compile_after_header(entry):
            for path in entry[3]:
                if path in headers:
                    headers[path].result()
            self.compile_one(entry)

        list(pool.map(compile_after_header, [entry for entry in commands
                                             if entry not in swift and entry[1] not in headers]))
        for future in headers.values():
            future.result()

    def build_library(self, project, ref, target_objects, products):
        if self.is_dynamic_library(project, ref):
            self.link_shared_library(project, ref, target_objects, products)
            return
        if self.is_tool(project, ref):
            return
        members = [obj for obj in target_objects[project, ref] if obj not in self.swift_objects]
        if not members or not any((project, ref) in self.requirements.get(target, []) for target in self.ordered):
            return
        archive = self.directory(project, ref) / ('lib' + self.name(project, ref) + '.a')
        self.archive_objects(archive, members)
        products[project, ref] = archive

    def finish_target(self, project, ref, target_objects, products, resources=None):
        kind = project.objects[ref].get('productType')
        if self.is_dynamic_library(project, ref):
            print(self.product_path(project, ref), flush=True)
        elif kind in LIBRARY_TYPES:
            archive = self.product_path(project, ref)
            self.archive_objects(archive, target_objects[project, ref])
            self.run_shell_phases(project, ref, 'after_link', archive)
            if not self.resources_before_link(project, ref):
                self.run_shell_phases(project, ref, 'after_resources', archive)
            print(archive, flush=True)
        elif kind in ('com.apple.product-type.application', 'com.apple.product-type.tool'):
            self.link_product(project, ref, target_objects, products, resources)
        else:
            raise ValueError(f'{project.objects[ref]["name"]}: unsupported build product {kind}')

    def build(self):
        sonames = {}
        for project, ref in self.ordered:
            if self.is_dynamic_library(project, ref):
                soname = self.library_binary(project, ref).name
                if soname in sonames:
                    other, other_ref = sonames[soname]
                    raise ValueError(f'Two shared libraries produce {soname}: {other.path}: '
                                     f'{other.objects[other_ref]["name"]}, {project.path}: {project.objects[ref]["name"]}')
                sonames[soname] = (project, ref)
        for project, ref in sonames.values():
            if self.is_dynamic_framework(project, ref):
                self.setup_framework(project, ref)
        include = self.prepare_headers()
        target_objects = {}
        products = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, int(os.environ.get('JOBS', '4')))) as pool:
            self.build_sdk_library(pool, include)
            if sonames or any(any(self.shell_phases(p, r)) for p, r in self.ordered):
                # Complete dependencies first so a target can link to their
                # products and import their generated headers and modules.
                for project, ref in self.ordered:
                    kind = project.objects[ref].get('productType')
                    resources = None
                    if (project, ref) in self.selected_targets and kind in (
                            'com.apple.product-type.application', 'com.apple.product-type.tool'):
                        resources = self.reset_resource_directory(self.product_path(project, ref))
                    if self.run_shell_phases(project, ref, 'before_sources'):
                        include = self.prepare_headers()
                    start = len(self.commands)
                    target_objects[project, ref] = self.compile_target(project, ref, include)
                    self.compile_commands(pool, self.commands[start:])
                    self.run_shell_phases(project, ref, 'before_link')
                    if (kind in LIBRARY_TYPES and not self.is_dynamic_library(project, ref)
                            and self.resources_before_link(project, ref)):
                        self.run_shell_phases(project, ref, 'after_resources')
                    self.build_library(project, ref, target_objects, products)
                    if (project, ref) in self.selected_targets:
                        self.finish_target(project, ref, target_objects, products, resources)
                    elif self.is_tool(project, ref):
                        self.link_tool((project, ref), target_objects, products, None)
                    elif not self.is_dynamic_library(project, ref):
                        self.run_shell_phases(project, ref, 'after_link', products.get((project, ref)))
                        self.run_shell_phases(project, ref, 'after_resources', products.get((project, ref)))
                    if self.is_dynamic_framework(project, ref) or any(self.shell_phases(project, ref)):
                        include = self.prepare_headers()
            else:
                start = len(self.commands)
                target_objects = {(p, r): self.compile_target(p, r, include) for p, r in self.ordered}
                self.compile_commands(pool, self.commands[start:])
                for project, ref in self.ordered:
                    self.build_library(project, ref, target_objects, products)
                for project, ref in self.selected_targets:
                    self.finish_target(project, ref, target_objects, products)

    def reset_resource_directory(self, executable):
        resources = executable.parent / 'Resources' if executable.parent.suffix == '.app' else self.build_dir / 'Resources'
        if resources.exists():
            shutil.rmtree(resources)
        resources.mkdir(parents=True)
        return resources

    def bundle_info(self, project, ref):
        settings = project.settings(ref)
        info = read_plist(project.root / project.expand(settings['INFOPLIST_FILE'], ref, settings)) if settings.get('INFOPLIST_FILE') else {}
        name = self.name(project, ref)
        settings = dict(settings, PRODUCT_NAME=name, EXECUTABLE_NAME=name)
        def expand_info(value):
            if isinstance(value, str):
                return project.expand(value, ref, settings)
            if isinstance(value, dict):
                return {k: expand_info(v) for k, v in value.items()}
            if isinstance(value, list):
                return [expand_info(v) for v in value]
            return value
        info.update({key[len('INFOPLIST_KEY_'):]: value for key, value in settings.items() if key.startswith('INFOPLIST_KEY_')})
        if settings.get('PRODUCT_BUNDLE_IDENTIFIER'):
            info.setdefault('CFBundleIdentifier', settings['PRODUCT_BUNDLE_IDENTIFIER'])
        return expand_info(info)

    def prepare_product_resources(self, project, ref, resources, app_targets):
        for p, r in app_targets:
            self.resources(p, r, resources)
        if self.sdk:
            self.sdk.prepare_resources(resources)
        icon = self.app_icon(project, ref, project.settings(ref), resources)
        info = self.bundle_info(project, ref)
        name = self.name(project, ref)
        info.update(CFBundleExecutable=name, NSExecutable=name, NSPrincipalClass=info.get('NSPrincipalClass', 'NSApplication'))
        if icon and not info.get('NSIcon'):
            # GNUstep's application icon. A CFBundleIconFile that names
            # something else still wins, as it does in GNUstep.
            info['NSIcon'] = icon
        exported = {entry['UTTypeIdentifier']: entry for entry in info.get('UTExportedTypeDeclarations', []) if entry.get('UTTypeIdentifier')}
        for document in info.get('CFBundleDocumentTypes', []):
            # GNUstep dispatches document APIs using CFBundleTypeName, whereas
            # Cocoa uses the UTI declared in LSItemContentTypes.
            types = document.get('LSItemContentTypes', [])
            if types:
                document['CFBundleTypeName'] = types[0]
                tags = exported.get(types[0], {}).get('UTTypeTagSpecification', {})
                extensions = tags.get('public.filename-extension')
                if extensions and not document.get('CFBundleTypeExtensions'):
                    document['CFBundleTypeExtensions'] = extensions if isinstance(extensions, list) else [extensions]
            if not document.get('NSDocumentClass'):
                document.pop('NSDocumentClass', None)
        (resources / 'Info-gnustep.plist').write_bytes(plistlib.dumps(info))

    def desktop_entry_path(self, project, ref):
        """The desktop entry of an application target, in the user's data
        folder, and the app ID it is named for, or (None, None) for another
        product. GNUstep's backends give windows the bundle identifier, with
        characters an app ID can't have as '_', or else the executable's
        name, as their app ID (Wayland); desktops match it to the entry's
        name."""
        executable = self.product_path(project, ref)
        if executable.parent.suffix != '.app':
            return None, None
        identifier = self.bundle_info(project, ref).get('CFBundleIdentifier') or executable.name
        identifier = re.sub(r'[^A-Za-z0-9._-]', '_', identifier)
        data = Path(os.environ.get('XDG_DATA_HOME') or Path.home() / '.local/share')
        return data / 'applications' / f'{identifier}.desktop', identifier

    def install_desktop_entry(self, project, ref):
        """Registers a built application with a desktop entry of the user's
        that runs it from the build folder, in the build's GNUstep."""
        entry, identifier = self.desktop_entry_path(project, ref)
        if entry is None:
            return
        if sys.platform in ('darwin', 'win32', 'cygwin', 'msys'):
            print('note: desktop entries are for Linux and other freedesktop.org desktops', file=sys.stderr)
            return
        # A package's entry, in the system's folders, wins: the user's folder
        # would hide it. So does one the user wrote.
        folders = os.environ.get('XDG_DATA_DIRS') or '/usr/local/share:/usr/share'
        installed = [Path(f) / 'applications' / entry.name for f in folders.split(':') if f]
        installed = next((p for p in installed if p.is_file()), None)
        if installed:
            print(f'note: {installed} is the desktop entry of {identifier}; not registering the build', file=sys.stderr)
            return
        if entry.is_file() and desktop_entry_fields(entry).get(DESKTOP_ENTRY_MARK) != 'true':
            print(f'note: {entry} is not ProjectCenter\'s; not replacing it', file=sys.stderr)
            return
        executable = self.product_path(project, ref)
        resources = executable.parent / 'Resources'
        try:
            info = plistlib.loads((resources / 'Info-gnustep.plist').read_bytes())
        except (OSError, ValueError):
            info = self.bundle_info(project, ref)
        name = info.get('CFBundleDisplayName') or info.get('CFBundleName') or executable.name
        # The app runs in the GNUstep it was built with, wherever that is.
        environment = [f'{key}={os.environ[key]}' for key in
                       ('LD_LIBRARY_PATH', 'GNUSTEP_CONFIG_FILE', 'GNUSTEP_USER_CONFIG_FILE') if os.environ.get(key)]
        command = ['env', *environment, str(executable)] if environment else [str(executable)]
        lines = ['[Desktop Entry]', 'Type=Application', f'Name={desktop_string(name)}',
                 'Exec=' + ' '.join(desktop_exec_argument(a) for a in command)
                 + (' %F' if info.get('CFBundleDocumentTypes') else ''),
                 f'TryExec={desktop_string(str(executable))}']
        icon = info.get('NSIcon') or info.get('CFBundleIconFile')
        if icon and Path(icon).suffix.lower() in ('.png', '.svg') and (resources / icon).is_file():
            lines.append(f'Icon={desktop_string(str(resources / icon))}')
        lines += [f'StartupWMClass={desktop_string(executable.name)}', 'Terminal=false',
                  f'{DESKTOP_ENTRY_MARK}=true', f'{DESKTOP_ENTRY_MARK}-Bundle={desktop_string(str(executable.parent))}']
        entry.parent.mkdir(parents=True, exist_ok=True)
        temporary = entry.with_name(f'.{entry.name}.{os.getpid()}')
        temporary.write_text('\n'.join(lines) + '\n')
        temporary.replace(entry)
        print(f'note: registered {executable.parent} as {entry}', file=sys.stderr)

    def remove_desktop_entry(self, project, ref):
        """Removes the desktop entry install_desktop_entry wrote for this
        build's application, and no other."""
        entry, _ = self.desktop_entry_path(project, ref)
        if entry is None or not entry.is_file():
            return
        fields = desktop_entry_fields(entry)
        if (fields.get(DESKTOP_ENTRY_MARK) == 'true'
                and fields.get(f'{DESKTOP_ENTRY_MARK}-Bundle') == desktop_string(str(self.product_path(project, ref).parent))):
            entry.unlink()

    def link_product(self, project, ref, target_objects, products, resources=None):
        executable = self.product_path(project, ref)
        executable.parent.mkdir(parents=True, exist_ok=True)
        if resources is None:
            resources = self.reset_resource_directory(executable)
        product = (project, ref)
        app_targets = self.closure(product)
        resources_first = not any(self.shell_phases(project, ref)) or self.resources_before_link(project, ref)
        if resources_first:
            self.prepare_product_resources(project, ref, resources, app_targets)
            self.run_shell_phases(project, ref, 'after_resources', executable)
        tools = [target for target in app_targets if target != product and self.is_tool(*target)]
        for tool in tools:
            self.link_tool(tool, target_objects, products, executable.parent)
        application = executable.parent.suffix == '.app'
        if application:
            self.embed_shared_libraries(product, products, executable.parent / 'Frameworks')
        objects, flags, inputs = self.link_inputs(product, target_objects, products, executable, application=application)
        if application and any(self.is_dynamic_library(*dependency) for dependency in app_targets if dependency != product):
            flags.append('-Wl,--export-dynamic')
        extra_inputs = []
        if self.theme_package:
            extra_inputs = [path_in_build_environment(p)
                            for p in words(output(['pkg-config', '--variable=archives', self.theme_package]))]
        self.native_link(executable, objects, flags, self.runtime_libraries(product), inputs, extra_inputs=extra_inputs)
        self.run_shell_phases(project, ref, 'after_link', executable)
        if not resources_first:
            self.prepare_product_resources(project, ref, resources, app_targets)
            self.run_shell_phases(project, ref, 'after_resources', executable)
        print(executable, flush=True)


DESKTOP_ENTRY_MARK = 'X-ProjectCenter-Build'


def desktop_exec_argument(value):
    """An argument of a desktop entry's Exec key, quoted as the Desktop Entry
    Specification asks: '%' doubled, and reserved characters in double quotes,
    where a backslash takes four (the string escapes apply first)."""
    value = value.replace('%', '%%')
    if re.fullmatch(r'[A-Za-z0-9_@%+=:,./-]+', value):
        return value
    for character, escaped in (('\\', '\\\\\\\\'), ('"', '\\\\"'), ('`', '\\\\`'), ('$', '\\\\$')):
        value = value.replace(character, escaped)
    return f'"{value}"'


def desktop_string(value):
    """A value of a string key of a desktop entry."""
    return value.replace('\\', '\\\\').replace('\n', '\\n').replace('\t', '\\t').replace('\r', '\\r')


def desktop_entry_fields(path):
    """The keys of the [Desktop Entry] group of the desktop entry at path."""
    fields, group = {}, None
    for line in path.read_text(errors='replace').splitlines():
        line = line.strip()
        if line.startswith('['):
            group = line
        elif group == '[Desktop Entry]' and '=' in line and not line.startswith('#'):
            key, value = line.split('=', 1)
            fields[key.strip()] = value.strip()
    return fields


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project', type=Path, required=True)
    parser.add_argument('--target', action='append')
    parser.add_argument('--target-reference', nargs=2, action='append', metavar=('PROJECT', 'TARGET_ID'))
    parser.add_argument('--configuration', default='Debug')
    parser.add_argument('--build-dir', type=Path)
    parser.add_argument('--theme')
    parser.add_argument('--describe', action='store_true')
    parser.add_argument('--action', choices=('build', 'clean'), default='build')
    # On the development computer: register each application built with a
    # desktop entry of the user's, as a package does in /usr/share, so that
    # desktops show its windows with its name and icon. Clean removes it.
    parser.add_argument('--desktop-entry', action='store_true')
    args = parser.parse_args()
    args.project = posix_path(args.project)
    args.build_dir = posix_path(args.build_dir)
    build = Build(args)
    if args.describe:
        print(json.dumps(build.describe()))
    else:
        build.build_dir.mkdir(parents=True, exist_ok=True)
        # Two IDEs or an IDE and a command-line build may share a product tree.
        with (build.build_dir / '.build.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if args.action == 'clean':
                for p, r in build.ordered:
                    shutil.rmtree(build.directory(p, r), ignore_errors=True)
                    if build.is_dynamic_framework(p, r):
                        shutil.rmtree(build.product_path(p, r).parent, ignore_errors=True)
                    elif build.is_dynamic_library(p, r):
                        build.product_path(p, r).unlink(missing_ok=True)
                if build.separate_sdk:
                    (build.build_dir / 'libProjectCenterSDK.so').unlink(missing_ok=True)
                for project, ref in build.selected_targets:
                    product = build.product_path(project, ref)
                    if args.desktop_entry:
                        build.remove_desktop_entry(project, ref)
                    if product.parent.suffix == '.app':
                        shutil.rmtree(product.parent, ignore_errors=True)
                    elif product.is_file():
                        product.unlink()
            else:
                build.build()
                if args.desktop_entry:
                    for project, ref in build.selected_targets:
                        build.install_desktop_entry(project, ref)



if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, FileNotFoundError, subprocess.CalledProcessError) as error:
        print(f'error: {error}', file=sys.stderr)
        sys.exit(1)
