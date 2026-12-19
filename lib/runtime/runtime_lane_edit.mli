(** Pure lane edits against the declarations of one runtime.toml observation.
    Runtime owns path resolution, journal admission, locking, reads, whole-file
    validation and commit. The admitted runtime/slot catalog is not edit input. *)

type exact_slot_move = Move_slot_up | Move_slot_down | Move_slot_first

type error
val error_to_string : error -> string

type edit
(** A request whose arguments have been trimmed and validated. Construction
    reads no configuration and is performed before acquiring the writer lock.
    Declaration-dependent refusals belong to {!plan}. *)

val create : lane_id:string -> runtime_ids:string list -> (edit, error) result
val rename : lane_id:string -> new_lane_id:string -> (edit, error) result
val remove : lane_id:string -> (edit, error) result
val set_exact_slots : lane:Standalone_lane.t -> slots:string list -> (edit, error) result
val append_exact_slot : lane:Standalone_lane.t -> slot:string -> (edit, error) result
val drop_exact_slot : lane:Standalone_lane.t -> slot:string -> (edit, error) result
val move_exact_slot :
  lane:Standalone_lane.t -> slot:string -> move:exact_slot_move -> (edit, error) result
val replace_exact_slot :
  lane:Standalone_lane.t -> slot:string -> replacement:string -> (edit, error) result

val plan : content:string -> Runtime_schema.config -> edit -> (string, error) result
(** Return the edited text or the first refusal. [content] and [config] must
    describe the same freshly read observation under the caller's writer lock.
    Rename rewrites the lane and all declared routing references together;
    exact-slot edits write the one [slots] list and keep the order of the
    slots they do not move. A slot's kind is not edit input: the whole-file
    load reads it from the runtime the id names.
    Success is a text plan, not validation or evidence of a committed write. *)
