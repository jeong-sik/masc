(** Sends an add-on's exact request out as the event [out.exact:<output>], and
    reads the receipts of the walks that took it.

    The add-on host asks for both through {!Lane_addon_exact_rings.port} and does
    not know the Patchbay. What the host reads is only a walk's answer. A
    Keeper, a panel or another add-on on the same output hears the event as any
    other, and what it does with it answers no request.

    @stability Evolving *)

val event_id : Lane_addon_exact_rings.asked -> string
(** The same for the same declaration, request and ring number, so a ring that is
    sent again finds the walks it started and runs none twice. *)

val envelope : Lane_addon_exact_rings.asked -> Patchbay_signal.trigger_envelope
(** The exact request seen by the engine. Constructing it for a settings
    preview neither starts a walk nor publishes an event. *)

val port : Lane_addon_exact_rings.port
(** [ring] routes the event in a fiber of the server switch, through one reading of
    the enabled patches. The walks it names are those whose host holds a receipt
    for the event, whether this pass took it or an earlier one.

    [read] reads the walk's receipt and, when it settled with an answer, the
    answer's file. *)
