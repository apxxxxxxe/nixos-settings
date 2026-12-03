#include "chord.h"
#include <assert.h>
#define K(b, v) chord_feed(&c, EV_KEY, b, v)
int main(void) {
  struct chord c = {.threshold = 25};
  assert(K(BTN_RIGHT, 1) == PASS && K(BTN_RIGHT, 0) == PASS);           /* 右だけ */
  assert(K(BTN_LEFT, 1) == PASS && K(BTN_RIGHT, 1) == FIRE);            /* 左+右 */
  assert(K(BTN_RIGHT, 0) == DROP && K(BTN_LEFT, 0) == PASS);
  K(BTN_LEFT, 1); K(BTN_RIGHT, 1);                                      /* 左を先に離す */
  assert(K(BTN_LEFT, 0) == PASS && K(BTN_RIGHT, 0) == DROP);
  assert(K(BTN_RIGHT, 1) == PASS && K(BTN_RIGHT, 0) == PASS);           /* 次の右は通る */
  K(BTN_LEFT, 1); chord_feed(&c, EV_REL, REL_X, -30);                   /* ドラッグ中 */
  assert(K(BTN_RIGHT, 1) == PASS && K(BTN_RIGHT, 0) == PASS);
  K(BTN_LEFT, 0); K(BTN_LEFT, 1);                                       /* 移動量は押すたび 0 */
  assert(K(BTN_RIGHT, 1) == FIRE);
  assert(chord_feed(&c, EV_REL, REL_WHEEL_HI_RES, 120) == PASS && K(BTN_SIDE, 1) == PASS);
  return 0;
}
