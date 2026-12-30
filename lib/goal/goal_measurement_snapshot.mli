(** Latest measurements and the committed rows waiting to be applied to them. *)

type t = {
  id : string;
  goal_id : string;
  criterion_revision : string;
  observed_value : Goal_reading.t;
  evidence : string;
  actor : string;
  recorded_at : string;
}

val fields : string -> string list -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
val text : Yojson.Safe.t -> string -> (string, string) result
val evidence_reference : string -> (string, string) result
val decode : Yojson.Safe.t -> (t, string) result
val to_yojson : t -> Yojson.Safe.t
val filename : string
val path : Workspace_utils.config -> string
val load : Workspace_utils.config -> (t list, string) result
val remove_goal : Workspace_utils.config -> goal_id:string -> (unit, string) result

val has_pending : Goal_document.state -> bool
val with_pending : Goal_document.state -> t list -> (t list, string) result
(** Overlay pending observations in Goal commit order. The latest observation stays with its Goal across criterion edits. Creation
    of a new Goal with a reused ID separates the two histories. *)

val materialize : Workspace_utils.config -> Goal_document.state -> (unit, string) result
(** Under the caller's Goal lock, apply pending measurements to the latest
    snapshot. Other kinds have no effect on measurement storage. *)
