// Small UDP helper for the L1 LAN discovery e2e; it runs on the emulator (built with the NDK).
//
//   udpping send <src_ip> <dst_ip> <port> <hex payload> <timeout_ms>
//       Binds <src_ip>:0 (an address assigned to this namespace), sends the payload once
//       (SO_BROADCAST on, so 255.255.255.255 works), then prints every datagram received until the
//       timeout: "SENT <src>:<port> <n>" first, then "REPLY <from>:<port> <len> <hex>" per datagram.
//   udpping listen <port> <seconds>
//       Prints "FROM <ip>:<port> <len>" for every datagram and answers each with "ok".
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}

static int unhex(const char *h, unsigned char *out, int max) {
  int n = 0;
  while (h[0] && h[1] && n < max) {
    unsigned v;
    if (sscanf(h, "%2x", &v) != 1) return -1;
    out[n++] = (unsigned char)v;
    h += 2;
  }
  return n;
}

static int wait_readable(int s, long left) {
  struct pollfd p = {s, POLLIN, 0};
  return poll(&p, 1, (int)left) > 0;
}

int main(int argc, char **argv) {
  unsigned char buf[4096];
  if (argc >= 7 && !strcmp(argv[1], "send")) {
    int n = unhex(argv[5], buf, sizeof buf);
    int s = socket(AF_INET, SOCK_DGRAM, 0), one = 1;
    if (s < 0 || n < 0) { printf("ERR socket/payload %s\n", strerror(errno)); return 1; }
    setsockopt(s, SOL_SOCKET, SO_BROADCAST, &one, sizeof one);
    struct sockaddr_in a = {0}, d = {0};
    a.sin_family = AF_INET;
    if (inet_pton(AF_INET, argv[2], &a.sin_addr) != 1) { printf("ERR src\n"); return 1; }
    if (bind(s, (struct sockaddr *)&a, sizeof a)) { printf("ERR bind %s\n", strerror(errno)); return 1; }
    d.sin_family = AF_INET;
    d.sin_port = htons((unsigned short)atoi(argv[4]));
    if (inet_pton(AF_INET, argv[3], &d.sin_addr) != 1) { printf("ERR dst\n"); return 1; }
    socklen_t l = sizeof a;
    getsockname(s, (struct sockaddr *)&a, &l);
    if (sendto(s, buf, n, 0, (struct sockaddr *)&d, sizeof d) != n) {
      printf("ERR send %s\n", strerror(errno));
      return 1;
    }
    printf("SENT %s:%d %d\n", argv[2], ntohs(a.sin_port), n);
    fflush(stdout);
    long end = now_ms() + atol(argv[6]);
    for (long left; (left = end - now_ms()) > 0;) {
      if (!wait_readable(s, left)) continue;
      struct sockaddr_in f;
      socklen_t fl = sizeof f;
      int r = recvfrom(s, buf, sizeof buf, 0, (struct sockaddr *)&f, &fl);
      if (r < 0) continue;
      char ip[INET_ADDRSTRLEN];
      inet_ntop(AF_INET, &f.sin_addr, ip, sizeof ip);
      printf("REPLY %s:%d %d ", ip, ntohs(f.sin_port), r);
      for (int i = 0; i < r; i++) printf("%02x", buf[i]);
      printf("\n");
      fflush(stdout);
    }
    return 0;
  }
  if (argc >= 4 && !strcmp(argv[1], "listen")) {
    int s = socket(AF_INET, SOCK_DGRAM, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET;
    a.sin_port = htons((unsigned short)atoi(argv[2]));
    if (bind(s, (struct sockaddr *)&a, sizeof a)) { printf("ERR bind %s\n", strerror(errno)); return 1; }
    printf("LISTEN %s\n", argv[2]);
    fflush(stdout);
    long end = now_ms() + atol(argv[3]) * 1000L;
    for (long left; (left = end - now_ms()) > 0;) {
      if (!wait_readable(s, left)) continue;
      struct sockaddr_in f;
      socklen_t fl = sizeof f;
      int r = recvfrom(s, buf, sizeof buf, 0, (struct sockaddr *)&f, &fl);
      if (r < 0) continue;
      char ip[INET_ADDRSTRLEN];
      inet_ntop(AF_INET, &f.sin_addr, ip, sizeof ip);
      printf("FROM %s:%d %d\n", ip, ntohs(f.sin_port), r);
      fflush(stdout);
      sendto(s, "ok", 2, 0, (struct sockaddr *)&f, fl);
    }
    return 0;
  }
  fprintf(stderr, "usage: udpping send <src> <dst> <port> <hex> <ms> | listen <port> <s>\n");
  return 2;
}
