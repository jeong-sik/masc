(** Small painted lights placed in an environment before its occupant. *)
type motif = Votives | Stars

val paint :
  motif -> seed:string -> width:int -> height:int -> scale:float ->
  x:float -> y:float -> bytes -> unit
(** The same sanctuary SHA-256 digest gives each motif the same light pattern.
    [x] and [y] are image pixels at the votive shelf or the constellation.
    [scale] converts brush units (a 640px-wide painting) to image pixels. *)
