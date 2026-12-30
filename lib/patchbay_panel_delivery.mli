(** A model flow's public terminal event. Only its emitting run can be
    used as input to another flow or sent to an admitted recipient. *)
type t

val of_event : Patchbay_signal.trigger_envelope -> t option
val event : t -> Patchbay_signal.trigger_envelope

val read :
  masc_dir:string -> t -> (Panel_evidence_store.terminal_body option, string) result
(** Check the producer, one run pointer, subject, terminal port and revision.
    [None] means no recorded receipt. A mismatch is an error. Select public
    fields with {!Panel_evidence_store.selected_text} or
    {!Panel_evidence_store.selected_json} before forwarding. *)
