(** One instruction, pending or stamped with the turn it was included in.
    The Keeper store and TUI use the same fields and byte limit.
    [note_id] is absent only for records written before save IDs. *)
type delivery = Pending | Consumed of { at : float; turn : int }

type t =
  { note_id : string option
  ; text : string
  ; created_at : float
  ; created_by : string
  ; delivery : delivery
  }

val max_bytes : int
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** A missing stamp is not evidence of a pending note. Both stamp fields
    must be present and either both null or both valid. *)
