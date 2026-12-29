#ifndef MASC_ALSA_H
#define MASC_ALSA_H

#include <alsa/asoundlib.h>
#include <dlfcn.h>
#include <errno.h>
#include <string.h>

// alsa-lib before 1.2.10 does not name this capability bit.
#ifndef SND_SEQ_PORT_CAP_INACTIVE
#define SND_SEQ_PORT_CAP_INACTIVE (1 << 8)
#endif

// Swift cannot call the function-like macros of the sequencer API, and the
// SysEx payload is a packed member of a union. These read and fill an event.
static inline void masc_seq_to_subscribers(snd_seq_event_t *event, int port) {
    snd_seq_ev_set_source(event, port);
    snd_seq_ev_set_subs(event);
    snd_seq_ev_set_direct(event);
}
// Whether the event says that a port left, or a client with all of its ports
// (`port` is then -1).
static inline int masc_seq_departed(const snd_seq_event_t *event, int *client, int *port) {
    if (event->type != SND_SEQ_EVENT_CLIENT_EXIT && event->type != SND_SEQ_EVENT_PORT_EXIT) return 0;
    *client = event->data.addr.client;
    *port = event->type == SND_SEQ_EVENT_CLIENT_EXIT ? -1 : event->data.addr.port;
    return 1;
}
static inline void masc_seq_set_sysex(snd_seq_event_t *event, void *bytes, unsigned int length) {
    snd_seq_ev_set_sysex(event, length, bytes);
}
// NULL when the event is not SysEx.
static inline const unsigned char *masc_seq_sysex(const snd_seq_event_t *event, unsigned int *length) {
    if (event->type != SND_SEQ_EVENT_SYSEX) return NULL;
    *length = event->data.ext.len;
    return (const unsigned char *)event->data.ext.ptr;
}
static inline int masc_seq_is_none(const snd_seq_event_t *event) {
    return event->type == SND_SEQ_EVENT_NONE;
}

// MIDI 2.0 came with alsa-lib 1.2.10, which the oldest distributions that MASC
// runs on do not have. Its functions are looked up in the library that is
// there; without them every port is a MIDI 1.0 one.
static inline void *masc_alsa_function(const char *name) { return dlsym((void *)0, name); }
static inline int masc_seq_midi_version(const snd_seq_client_info_t *client) {
    int (*version)(const snd_seq_client_info_t *) =
        (int (*)(const snd_seq_client_info_t *))masc_alsa_function("snd_seq_client_info_get_midi_version");
    return version ? version(client) : 0;
}
static inline int masc_seq_speak_midi2(snd_seq_t *seq) {
    int (*speak)(snd_seq_t *, int) = (int (*)(snd_seq_t *, int))masc_alsa_function("snd_seq_set_client_midi_version");
    return speak ? speak(seq, 2) : -ENOSYS;
}
// snd_seq_ump_event_t, which older headers do not declare.
typedef struct {
    unsigned char type, flags, tag, queue;
    snd_seq_timestamp_t time;
    snd_seq_addr_t source, dest;
    unsigned int words[4];
} masc_seq_ump_event_t;
enum { MASC_SEQ_EVENT_UMP = 1 << 5 };
static inline int masc_seq_send_ump(snd_seq_t *seq, int port, const unsigned int *words, int count) {
    int (*output)(snd_seq_t *, void *) = (int (*)(snd_seq_t *, void *))masc_alsa_function("snd_seq_ump_event_output_direct");
    masc_seq_ump_event_t event;
    if (!output) return -ENOSYS;
    memset(&event, 0, sizeof event);
    event.flags = MASC_SEQ_EVENT_UMP;
    memcpy(event.words, words, (size_t)count * sizeof *words);
    snd_seq_ev_set_source(&event, port);
    snd_seq_ev_set_subs(&event);
    snd_seq_ev_set_direct(&event);
    return output(seq, &event);
}
// 1 with a message, 0 with another event, or the error of the sequencer.
static inline int masc_seq_read_ump(snd_seq_t *seq, snd_seq_addr_t *sender, unsigned int *words) {
    int (*input)(snd_seq_t *, void **) = (int (*)(snd_seq_t *, void **))masc_alsa_function("snd_seq_ump_event_input");
    void *read = NULL;
    int status = input ? input(seq, &read) : -ENOSYS;
    const masc_seq_ump_event_t *event = (const masc_seq_ump_event_t *)read;
    if (status < 0) return status;
    if (!event || !(event->flags & MASC_SEQ_EVENT_UMP)) return 0;
    *sender = event->source;
    memcpy(words, event->words, sizeof event->words);
    return 1;
}

#endif
