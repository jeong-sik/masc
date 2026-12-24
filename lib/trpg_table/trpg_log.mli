(** The log of one campaign, [log.jsonl] in its folder. A line holds every
    event of one write, in the order they were written. The file rules are
    {!Addon_records.Log}'s. *)

type t

type line = Trpg_event.t list

val table_folder : string
(** The folder of the worker's state that holds the campaigns and the designs. *)

val create : state:string -> string list -> t
(** The log in the folder that these names lead to from the worker's state
    folder. Nothing is read or created until used. *)

val path : t -> string
val read : t -> (line list, [> Addon_records.Log.error ]) result

val confirm : ?writes:Addon_records.Writes.t -> t -> (unit, [> Addon_records.Log.error ]) result
(** Syncs what {!read} saw. A line can be visible although its write failed,
    so nothing outside follows from it before this. *)

val append : ?writes:Addon_records.Writes.t -> t -> line -> (unit, [> Addon_records.Log.error ]) result
val unreadable : line -> string option
