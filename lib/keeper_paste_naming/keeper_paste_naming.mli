(** The file name of a spilled paste. The turn-setup delivery
    ([Keeper_paste_delivery]) recognises staged pastes with this module.

    Shape: [pasted-<now_iso>-<nonce>.txt]. *)

type parsed =
  { now_iso : string
  ; nonce : string
  }

val file_name : now_iso:string -> nonce:string -> string

val parse : string -> parsed option
(** Sound partial parser: only the exact {!file_name} shape decodes.
    [nonce] is the segment after the last dash, so dashes inside [now_iso]
    stay part of it. *)

val is_paste_file : string -> bool
(** [true] exactly when {!parse} accepts the name. *)
