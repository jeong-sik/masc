(** Reads what the host sends. Each reader takes exactly the
    fields that {!Trpg_table_worker_tools} describes. Whether the table takes
    what they say now is not judged here. *)

type error = [ `Log_error of string ]
(** What the arguments are not. The name is that of the shared JSON readers. *)

val context : Yojson.Safe.t -> (Yojson.Safe.t, [> error ]) result
(** The instance and the incarnation that the host calls. *)

val observing : Yojson.Safe.t -> (Yojson.Safe.t, [> error ]) result
(** The context of an observation. The table binds no source. *)

val empty : Yojson.Safe.t -> string -> (unit, [> error ]) result
val delivery : Yojson.Safe.t -> (string * Yojson.Safe.t, [> error ]) result

(** {1 An action} *)

type action =
  | Open of Trpg_table.Flow.opening
  | Close of int option
  | Sit of Trpg_table.Play.sitter
  | Follow of Trpg_table.Ending.next
  | Stop
  | Export of int option

type acting = { called : Yojson.Safe.t;  (** The context. *) request_id : string; asked : Yojson.Safe.t }

val acting : Yojson.Safe.t -> (acting, [> error ]) result
val action : Trpg_table.Package.t -> acting -> (action, [> error ]) result
(** An action by its kind, or the close that a cable names by its id. *)
