(** A store's last known answer per live scope. Call under the store lock. *)
module Make (Key : Hashtbl.HashedType) : sig
  val remember : Key.t -> float -> unit
  val after_answer : Key.t -> float -> bool
  type snapshot
  val snapshot : unit -> snapshot
  val reset : unit -> unit
  val restore : snapshot -> unit
end
