// The cassettes embedded in the executable, which the C files that sd-cli cassette generates register before
// main runs.
//
// The generated files declare the structure and the function themselves, so that the C targets that hold them need
// no headers: change them only together, and change the version in the function's name when their layout changes.

#ifndef CASSETTE_REGISTRY_H
#define CASSETTE_REGISTRY_H

#include <stddef.h>

/// A cassette embedded in the executable.
struct swiftduet_cassette_node {
    /// The name under which the application finds the cassette, in UTF-8.
    const char *name;
    /// The cassette's bytes, in the executable's read-only data.
    const unsigned char *bytes;
    /// The number of bytes.
    size_t length;
    /// The cassette registered before this one, or `NULL`.
    struct swiftduet_cassette_node *next;
};

/// Adds a cassette to the registry. A generated C file calls it from a constructor, before main runs; it's safe to call
/// from any thread.
void swiftduet_cassette_register_v1(struct swiftduet_cassette_node *node);

/// The cassette registered last, whose `next` leads to the others, or `NULL` if there are none.
const struct swiftduet_cassette_node *swiftduet_cassette_last(void);

#endif
