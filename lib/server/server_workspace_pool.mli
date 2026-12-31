(** A controller lives for the server switch. Work continues if the browser
    disconnects. No mutations take place when observing a workspace. *)

type t
type action = Enable | Disable | Verify | Update_shim | Update_worker | Internet of bool
type rejection = Invalid | Busy | Changed | Protected | Unavailable

val create :
  sw:Eio.Switch.t ->
  base_path:string ->
  inspect:(base_path:string -> selection:Managed_workspace_pool.selection -> (Yojson.Safe.t, string) result) ->
  prepare:(task:Managed_workspace_pool.web_task -> base_path:string -> selection:Managed_workspace_pool.selection ->
           update:(Server_workspace_pool_worker.progress -> unit) -> (int, string) result) ->
  t

val observe : ?refresh:bool -> t -> (Yojson.Safe.t, rejection) result
(** Read the selection. Start at most one resource probe; an absent sample
    means no measurement yet, not an idle guest. [refresh] requests a new
    measurement without discarding the last complete sample. *)

val refresh : t -> unit
(** Invalidate the sample on a manual fleet refresh. *)

val start :
  t -> Yojson.Safe.t ->
  settled:(action -> id:string -> success:bool -> unit) ->
  (Yojson.Safe.t, rejection) result
(** Requires a single action and the exact revision returned by [observe].
    The result is acceptance, never completion. *)

val action_name : action -> string

type terminal_target =
  { worker : string
  ; keeper : string
  ; generation : string
  ; revision : string
  }

val terminal_selection :
  t -> terminal_target -> (Managed_workspace_pool.selection, rejection) result
(** Check a terminal request against this controller's observation, current
    managed endpoint and Keeper declaration. The target uses the observation's
    [terminal_revision], separate from one-use setup confirmations. This
    function does no guest I/O.
    The worker independently checks and pins the generation before handoff. *)

val still_assigned : t -> terminal_target -> bool
(** Re-read the selection and declaration while a channel is open. A check
    of the same worker does not displace an attached terminal. No inference
    from the last dashboard sample, which can already be stale. *)
