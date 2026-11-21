/* A stand-in for q800sim's host network (net.cc, libslirp): ooo_core's
 * Quadra 800 board (m68k_board.cc) never enables it (no --net), so the
 * SONIC's frames are dropped as in q800sim without --net.  Built with
 * Q8_FLAGS against q800sim's net.hh. */
#include "net.hh"

net_t::net_t() {}
net_t::~net_t() {}
void net_t::send(const uint8_t *frame, uint32_t len) {
  (void)frame;
  (void)len;
}
void net_t::poll(int timeout_ms) { (void)timeout_ms; }
