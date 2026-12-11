(** Frozen source identity for a pending Board publication. The writer and
    the turn are captured before confirmation, even if a post is later edited. *)
type target = Post of Board_types.Post_id.t | Comment of Board_types.Comment_id.t
type t = { target : target; producer : string; turn : Ids.Turn_ref.t; revision : string }
val event_id : t -> string
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
