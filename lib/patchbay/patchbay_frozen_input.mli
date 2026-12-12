(** Private original records for references crossing source, Join and receiver
    custody. Kept separately from every public trigger and Keeper receipt. *)
type t = Goal of Patchbay_goal_input.t | Task of Patchbay_task_input.evidence | Addon of Patchbay_addon_input.t
val event_id : t -> string
val matches_ref : t -> Patchbay_first_class.payload_ref -> bool
val equal : t -> t -> bool
val merge : t list -> (t list, string) result
val goals : t list -> Patchbay_goal_input.t list
val tasks : t list -> Patchbay_task_input.evidence list
val addons : t list -> Patchbay_addon_input.t list
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t,string) result
