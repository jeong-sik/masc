(** The radio source in the checkout this MASC was built from.

    The radio is published on its own, so a new MASC can run beside an older
    radio. A radio worker compares this name with the one its publisher
    recorded and shows the answer in its readings. Nothing here acts on it. *)

val environment : string array
(** [MASC_RADIO_SOURCE=<source>@<last radio change>] dates the committed
    radio files in Unix seconds. A shallow history can give [unknown]
    for the time. Without a checkout no entry is passed. *)
