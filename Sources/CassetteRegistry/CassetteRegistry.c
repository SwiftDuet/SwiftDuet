#include "CassetteRegistry.h"

#include <stdatomic.h>

/// The cassette registered last. Nodes are only ever added, at the front, so a reader that loads the head sees a
/// complete list.
static _Atomic(struct swiftduet_cassette_node *) last;

void swiftduet_cassette_register_v1(struct swiftduet_cassette_node *node) {
    struct swiftduet_cassette_node *head = atomic_load_explicit(&last, memory_order_relaxed);
    do {
        node->next = head;
    } while (!atomic_compare_exchange_weak_explicit(&last, &head, node, memory_order_release, memory_order_relaxed));
}

const struct swiftduet_cassette_node *swiftduet_cassette_last(void) {
    return atomic_load_explicit(&last, memory_order_acquire);
}
