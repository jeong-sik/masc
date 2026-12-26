(** A comparison time per live scope. Call under the store lock. *)
module Make (Key : Hashtbl.HashedType) : sig
  val remember : Key.t -> float -> unit
  val forget : Key.t -> unit

  val last : Key.t -> float option

  val eligible : Key.t -> float -> bool
  (** Probe settlement excludes only strictly older observations. *)

  val after_answer : Key.t -> float -> bool
  type snapshot
  val snapshot : unit -> snapshot
  val reset : unit -> unit
  val restore : snapshot -> unit
end
