/* 左を押しながら右クリックの判定 (入出力なし。テストしやすいように分けてある) */
#ifndef CHORD_H
#define CHORD_H
#include <linux/input.h>
#include <stdlib.h>
struct chord { int left, moved, swallowing, threshold; };
enum { PASS = 0, DROP = 1, FIRE = 2 }; /* FIRE: 通知して、このイベントは捨てる */

static int chord_feed(struct chord *c, int type, int code, int value) {
  if (type == EV_REL && (code == REL_X || code == REL_Y)) {
    if (c->left) c->moved += abs(value);
  } else if (type == EV_KEY && code == BTN_LEFT) {
    c->left = value != 0;
    if (value) c->moved = 0;
  } else if (type == EV_KEY && code == BTN_RIGHT) {
    if (value == 1 && c->left && c->moved <= c->threshold) {
      c->swallowing = 1;
      return FIRE;
    }
    if (c->swallowing) {          /* 飲み込んだ押下に対応する離し */
      if (value == 0) c->swallowing = 0;
      return DROP;
    }
  }
  return PASS;
}
#endif
