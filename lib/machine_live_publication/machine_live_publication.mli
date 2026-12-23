(** Lock-free publication state shared by machine lanes. A reader may answer
    unchanged only from [Stable]; [Running] waits for the machine lock. *)
type 'mark t = No_screen | Stable of 'mark | Running of 'mark

val map : ('a -> 'b) -> 'a t -> 'b t

type change_mark = { count : int; incarnation : string }
(** Names one screen: how often the machine changed, and which installed
    machine it is. *)

type changes
(** The change count of one lane, one per process, and the publication a
    reader sees. Write it only while holding the lane's lock. Nothing resets
    the count, so one value never names two screens while the server runs. *)

val changes : unit -> changes
val count : changes -> int
val mark : changes -> incarnation:string -> change_mark

val current : changes -> change_mark t
(** An atomic read, without the lane's lock. *)

val publish_running : changes -> incarnation:string option -> unit
(** The machine runs under the lock from here. [None] publishes [No_screen],
    here and below. *)

val publish_stable : changes -> incarnation:string option -> unit
(** The run is over, or none was made, and the count stays. *)

val publish_change : changes -> incarnation:string option -> unit
(** Raises the count and publishes [Stable]. *)
