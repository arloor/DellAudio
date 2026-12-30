#include "Wire.h"

xpc_object_t offer_mapping(Mapping *m, uint64_t gen, uint64_t epoch) {
    if (!gen || !epoch || m->page || m->reply)
        return NULL;
    xpc_object_t msg = packet(OFFER, gen);
    xpc_dictionary_set_uint64(msg, "epoch", epoch);
    for (unsigned i = 0; i < 2; i++) {
        size_t size = page_size(i ? sizeof(LiveReply) : sizeof(LivePage));
        void *ptr = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
        if (ptr == MAP_FAILED)
            goto fail;
        if (i)
            m->reply = ptr;
        else
            m->page = ptr;
        xpc_object_t obj = xpc_shmem_create(ptr, size);
        if (!obj)
            goto fail;
        xpc_dictionary_set_value(msg, i ? "feedback" : "production", obj);
        xpc_release(obj);
    }
    da_init(&m->page->production, &m->reply->feedback, gen, epoch);
    arc4random_buf(&m->page->challenge, sizeof m->page->challenge);
    m->page->challenge |= 1;
    atomic_init(&m->page->running, 0);
    atomic_init(&m->page->writeLead, INT64_MIN);
    atomic_init(&m->page->scalar, 0);
    atomic_init(&m->reply->echo, 0);
    if (!da_bind(&m->ring, &m->page->production, sizeof(Production), &m->reply->feedback,
                 sizeof(Feedback), gen, epoch))
        goto fail;
    return msg;
fail:
    unmap_pair(m);
    xpc_release(msg);
    return NULL;
}

bool accept_mapping(Mapping *m, xpc_object_t msg) {
    if (m->page || m->reply || parse(msg) != OFFER)
        return false;
    for (unsigned i = 0; i < 2; i++) {
        void *ptr = NULL;
        size_t length =
            xpc_shmem_map(xpc_dictionary_get_value(msg, i ? "feedback" : "production"), &ptr);
        if (!ptr || !length || length != page_size(i ? sizeof(LiveReply) : sizeof(LivePage))) {
            if (ptr && length)
                munmap(ptr, length);
            goto fail;
        }
        if (i)
            m->reply = ptr;
        else
            m->page = ptr;
    }
    if (mprotect(m->page, page_size(sizeof(LivePage)), PROT_READ) || !m->page->challenge ||
        !da_bind(&m->ring, &m->page->production, sizeof(Production), &m->reply->feedback,
                 sizeof(Feedback), number(msg, "generation"), number(msg, "epoch")))
        goto fail;
    atomic_store(&m->reply->echo, m->page->challenge);
    return true;
fail:
    unmap_pair(m);
    return false;
}
