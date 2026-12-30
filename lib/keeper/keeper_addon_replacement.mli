(** A turn keeps its original capabilities. A published replacement can
    answer the same scoped read, or check a new decision against that read.
    No call gains access to a tool missing from either generation. *)
module Export = Lane_addon_tool_export

type plan = private
  | New_turn
  (** The installation and package now offer the name from a different
      worker. Keep the refusal and tell the Keeper its turn holds the old
      tool. This case carries no authority to invoke the current worker. *)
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
(** [None] preserves the refusal without advice about a different worker,
    including for an absent, conflicting or unrelated tool. [live] is the
    caller's isolated list. Only [Read] and [Check] may contact a worker. *)

val confirms :
  revision_field:string -> arguments:Yojson.Safe.t -> status:Yojson.Safe.t -> bool
(** Require an explicit nonempty revision from a fresh worker read. *)
