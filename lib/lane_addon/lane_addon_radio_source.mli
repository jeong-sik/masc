(** The radio source in the checkout this MASC was built from.

    The radio is published on its own, so a new MASC can run beside an older
    radio. A radio worker compares this name with the one its publisher
    recorded and shows the answer in its readings. Nothing here acts on it. *)

val environment : string array
(** What a host worker gets beside its own environment: one
    [MASC_RADIO_SOURCE=<source>@<commit time>] entry, the time in Unix seconds
    of the commit this binary was built from. Empty when the build knew no
    checkout. *)
