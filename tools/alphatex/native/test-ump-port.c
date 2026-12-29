// A MIDI 2.0 port on the ALSA sequencer for check-alsa-midi2.mjs. It sends each
// line of hexadecimal words that it reads to whoever is connected, and prints
// each message that it receives the same way. Needs alsa-lib 1.2.10.
#include <alsa/asoundlib.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>

static int checked(int status, const char *operation) {
    if (status < 0) { fprintf(stderr, "%s: %s\n", operation, snd_strerror(status)); exit(1); }
    return status;
}
static int words_of(unsigned int first) {
    static const int counts[16] = {1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4};
    return counts[first >> 28];
}

int main(int argc, char **argv) {
    snd_seq_t *seq;
    struct pollfd waiting[2] = {{.fd = 0, .events = POLLIN}};
    char line[256];
    if (argc != 2) { fprintf(stderr, "usage: test-ump-port NAME\n"); return 2; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    setvbuf(stdin, NULL, _IONBF, 0);
    checked(snd_seq_open(&seq, "default", SND_SEQ_OPEN_DUPLEX, SND_SEQ_NONBLOCK), "open the sequencer");
    checked(snd_seq_set_client_midi_version(seq, SND_SEQ_CLIENT_UMP_MIDI_2_0), "speak MIDI 2.0");
    checked(snd_seq_set_client_name(seq, argv[1]), "name the client");
    int port = checked(snd_seq_create_simple_port(seq, argv[1],
        SND_SEQ_PORT_CAP_READ | SND_SEQ_PORT_CAP_SUBS_READ | SND_SEQ_PORT_CAP_WRITE | SND_SEQ_PORT_CAP_SUBS_WRITE,
        SND_SEQ_PORT_TYPE_MIDI_GENERIC | SND_SEQ_PORT_TYPE_APPLICATION), "create the port");
    checked(snd_seq_poll_descriptors(seq, &waiting[1], 1, POLLIN), "watch the sequencer");
    puts("ready");
    for (;;) {
        snd_seq_ump_event_t *event;
        int status;
        while ((status = snd_seq_ump_event_input(seq, &event)) >= 0) {
            if (!snd_seq_ev_is_ump(event)) continue;
            for (int i = 0, count = words_of(event->ump[0]); i < count; i++) printf("%s%08x", i ? " " : "", event->ump[i]);
            putchar('\n');
        }
        if (status != -EAGAIN) checked(status, "receive");
        if (poll(waiting, 2, -1) < 0) return 1;
        if (waiting[0].revents) {
            if (!fgets(line, sizeof line, stdin)) return 0;
            snd_seq_ump_event_t sent = {0};
            char *at = line, *end;
            for (int i = 0; i < 4; i++) {
                unsigned long word = strtoul(at, &end, 16);
                if (end == at) break;
                sent.ump[i] = (unsigned int)word; at = end;
            }
            snd_seq_ev_set_ump(&sent);
            snd_seq_ev_set_source(&sent, port);
            snd_seq_ev_set_subs(&sent);
            snd_seq_ev_set_direct(&sent);
            checked(snd_seq_ump_event_output_direct(seq, &sent), "send");
        }
    }
}
