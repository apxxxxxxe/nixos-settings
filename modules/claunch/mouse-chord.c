/* マウスを占有して同じ能力の仮想マウスへ流し直し、「左を押しながら右」だけ取り除いて
 * Unix ソケットの接続先に "open\n" を送る。
 *   mouse-chord <evdev のパス> <ソケットのパス> <動いたとみなす量>
 * 終了すると (異常終了でも) カーネルが占有を解くので、マウスは直接動く状態に戻る。 */
#define _GNU_SOURCE
#include "chord.h"
#include <errno.h>
#include <fcntl.h>
#include <libevdev/libevdev-uinput.h>
#include <libevdev/libevdev.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#define MAXC 8
static int cl[MAXC], ncl;

static void fire(void) {
  for (int i = 0; i < ncl;)
    if (send(cl[i], "open\n", 5, MSG_NOSIGNAL | MSG_DONTWAIT) < 0) {
      close(cl[i]);
      cl[i] = cl[--ncl];
    } else i++;
}
static int any_key(struct libevdev *d) {
  for (int k = BTN_MOUSE; k < BTN_JOYSTICK; k++)
    if (libevdev_get_event_value(d, EV_KEY, k)) return 1;
  return 0;
}

int main(int argc, char **argv) {
  if (argc != 4) return 2;
  int fd;
  while ((fd = open(argv[1], O_RDONLY | O_NONBLOCK)) < 0) sleep(1); /* 接続待ち */
  struct libevdev *d;
  struct libevdev_uinput *u;
  struct input_event e;
  if (libevdev_new_from_fd(fd, &d) < 0) return 1;
  while (any_key(d)) { /* 押したまま占有すると離しが失われる */
    usleep(20000);
    while (libevdev_next_event(d, LIBEVDEV_READ_FLAG_NORMAL, &e) >= 0) {}
  }
  if (libevdev_uinput_create_from_device(d, LIBEVDEV_UINPUT_OPEN_MANAGED, &u) < 0) {
    perror("uinput");
    return 1;
  }
  int ls = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  struct sockaddr_un a = {.sun_family = AF_UNIX};
  strncpy(a.sun_path, argv[2], sizeof a.sun_path - 1);
  unlink(argv[2]);
  if (ls < 0 || bind(ls, (void *)&a, sizeof a) < 0 || chmod(argv[2], 0660) < 0 || listen(ls, 4) < 0) {
    perror("socket");
    return 1;
  }
  sleep(1); /* X が仮想マウスを認識するまで */
  while (libevdev_next_event(d, LIBEVDEV_READ_FLAG_NORMAL, &e) >= 0) {}
  if (any_key(d)) return 1; /* systemd が起動し直す */
  if (libevdev_grab(d, LIBEVDEV_GRAB) < 0) {
    perror("grab");
    return 1;
  }
  struct chord c = {.threshold = atoi(argv[3])};
  struct pollfd p[2] = {{.fd = fd, .events = POLLIN}, {.fd = ls, .events = POLLIN}};
  for (;;) {
    if (poll(p, 2, -1) < 0 && errno != EINTR) return 1;
    if (p[1].revents & POLLIN) {
      int s = accept4(ls, 0, 0, SOCK_CLOEXEC);
      if (s >= 0 && ncl < MAXC) cl[ncl++] = s;
      else if (s >= 0) close(s);
    }
    if (p[0].revents & (POLLERR | POLLHUP)) return 1; /* 抜かれた */
    if (!(p[0].revents & POLLIN)) continue;
    int flag = LIBEVDEV_READ_FLAG_NORMAL, r;
    while ((r = libevdev_next_event(d, flag, &e)) >= 0) {
      flag = r == LIBEVDEV_READ_STATUS_SYNC ? LIBEVDEV_READ_FLAG_SYNC : LIBEVDEV_READ_FLAG_NORMAL;
      if (e.type == EV_SYN && e.code == SYN_DROPPED) continue;
      int v = chord_feed(&c, e.type, e.code, e.value);
      if (v == FIRE) fire();
      if (v == PASS && libevdev_uinput_write_event(u, e.type, e.code, e.value) < 0) return 1;
    }
    if (r == -ENODEV) return 1;
  }
}
