(** The two views of each committed item transfer, newest first. A gift has the
    same 1-based ledger sequence on both sides, including gifts of the same
    item recorded during the same second. *)

type role = Giver | Recipient

type t =
  { seq : int
  ; role : role
  ; from_keeper : string
  ; to_keeper : string
  ; item : Keeper_portrait_item.t
  ; at : Candle_time.t
  }

val read :
  base_path:string -> keeper:Keeper_id.Keeper_name.t -> seq:int option ->
  (t list, string) result
(** Reads and validates one immutable historical ledger observation.
    [Some seq] returns at most the requested Keeper's half of that event.
    Past gifts remain available when the current shop is closed. *)
