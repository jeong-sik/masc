#ifndef MASC_ALSA_H
#define MASC_ALSA_H

#include <alsa/asoundlib.h>

// alsa-lib before 1.2.10 does not name this capability bit.
#ifndef SND_SEQ_PORT_CAP_INACTIVE
#define SND_SEQ_PORT_CAP_INACTIVE (1 << 8)
#endif

// Swift cannot call the function-like macros of the sequencer API, and the
// SysEx payload is a packed member of a union. These read and fill an event.
static inline void masc_seq_subscribers(snd_seq_event_t *event, int port) {
    snd_seq_ev_set_source(event, port);
    snd_seq_ev_set_subs(event);
    snd_seq_ev_set_direct(event);
}
static inline int masc_seq_topology(const snd_seq_event_t *event, int *client, int *port) {
    switch (event->type) {
    case SND_SEQ_EVENT_CLIENT_START:
    case SND_SEQ_EVENT_CLIENT_EXIT:
    case SND_SEQ_EVENT_CLIENT_CHANGE:
        *client = event->data.addr.client;
        *port = -1;
        return 1;
    case SND_SEQ_EVENT_PORT_START:
    case SND_SEQ_EVENT_PORT_EXIT:
    case SND_SEQ_EVENT_PORT_CHANGE:
        *client = event->data.addr.client;
        *port = event->data.addr.port;
        return 1;
    default:
        return 0;
    }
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

#endif
