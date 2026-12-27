#ifndef SKYMUSE_WIREGUARD_LOOP_H
#define SKYMUSE_WIREGUARD_LOOP_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Called serially on a worker thread. Copy bytes before returning. Do not
// re-enter this API or block on a queue that calls smwg_embedded_stop.
bool smwg_embedded_start(void (*deliver)(const uint8_t *, size_t));
// Nonblocking enqueue. Returns false if stopped, full, or outside the route.
bool smwg_embedded_send(const uint8_t *packet, size_t length);
bool smwg_embedded_running(void);
// Synchronous. No further callbacks occur after stop returns.
void smwg_embedded_stop(void);

#ifdef __cplusplus
}
#endif

#endif
