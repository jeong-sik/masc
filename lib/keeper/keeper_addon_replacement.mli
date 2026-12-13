(** A turn keeps its original capabilities. A published replacement can
    answer the same scoped read, or check a new decision against that read.
    No call gains access to a tool missing from either generation. *)
module Export = Lane_addon_tool_export

type plan = private
  | Read of Export.t
  | Check of {
      reader : Export.t;
      scope : Yojson.Safe.t;
      candidate : Export.t;
      revision_field : string;
    }

val plan :
  original:Export.t -> arguments:Yojson.Safe.t ->
  admitted:(string -> Export.t option) -> live:Export.t list -> plan option
(** [None] preserves the original refusal, including for an absent, conflicting,
    unconfigured or incompatible tool. [live] is the caller's isolated list. *)

val confirms :
  revision_field:string -> arguments:Yojson.Safe.t -> status:Yojson.Safe.t -> bool
(** Require an explicit nonempty revision from a fresh worker read. *)
