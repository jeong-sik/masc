(** A Goal occurrence already validated by its ledger producer. This private
    custody value never appears in a cable envelope or Keeper wake payload. *)
type t = private {
  event_id : string;
  goal_id : string;
  revision_digest : string;
  row : string;
  row_sha256 : string;
}
val make : event:Patchbay_signal.trigger_envelope -> row:string -> (t,string) result
val matches_ref : t -> Patchbay_first_class.payload_ref -> bool
val equal : t -> t -> bool
val merge : t list -> (t list,string) result
(** Keep distinct occurrences of the same semantic revision. Refuse different
    content for one occurrence, including when two retained paths meet. *)
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t,string) result
