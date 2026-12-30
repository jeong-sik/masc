(** Successful deferred-tool loads that have not yet reached dispatch.

    The state is stored in one owned Checkpoint Context entry, independently
    of tool-result prose and transcript compaction. It contains only exact
    names actually installed by the loader, scoped to the current work and
    the deferred tools offered by that work.

    A load lives while the compaction epoch it was made in is the one being
    bound, called or not. The loading turn may end before calling the tool,
    and later turns of that epoch, restarted or not, are placed with it
    rather than asking again. The tool array opens every request, so a load
    retired at a turn boundary rewrote the next turn's cached prefix; the
    epoch changes only when the window front moves, where that prefix is
    rewritten anyway (RFC a-request-part-sits-where-its-change-rate-fits
    §3.7). A tool that was called is carried by history instead. *)

(** The compaction epoch of the Keeper's history when a scope is bound or a
    tool is loaded:
    [No_epoch] before the first commit, [Epoch id] for the latest committed
    anchor, [Unreadable] when the compaction store could not be read. An
    [Unreadable] epoch equals no epoch, itself included, so a bind that reads
    [Unreadable] carries no load into its turn. A load that reads [Unreadable]
    is recorded under the epoch its turn holds, and only when that one is
    [Unreadable] too does it not outlive the turn. *)
type compaction_epoch =
  | No_epoch
  | Epoch of int
  | Unreadable

type source =
  | Builtin
  | Attached of
      { provider_id : string
      ; endpoint : string
      ; remote_name : string
      }

type surface_entry =
  { source : source
  ; schema : Agent_core.Types.tool_schema
  }

type error =
  | Invalid_snapshot of string
  | Work_scope_unavailable of string

val error_to_string : error -> string

type restored

(** Validate and restore only this module's Context entry. An absent entry is
    an empty receipt state. Invalid data leaves [target] unchanged. Other
    Context entries are never copied or deleted. *)
val restore
  :  source:Agent_core.Context.t
  -> target:Agent_core.Context.t
  -> (restored, error) result

type t

(** Bind the restored receipts to this exact trace, Task (or no Task),
    compaction epoch, absolute Keeper turn, and ordered deferred surface. A
    changed scope retires its outstanding loads. Of an unchanged scope, loads
    made in [keeper_turn] or earlier remain and a load from a later turn is
    retired; loads made here record [keeper_turn]. A turn resumed under the
    same [keeper_turn] keeps its own loads while its compaction epoch reads;
    an [Unreadable] bind keeps none, the turn's own loads included.
    The surface digest includes each source identity and complete schema.
    It binds an attached tool's endpoint even if its discovery name is unchanged.
    [current_task_id] reads the authoritative work identity at each load,
    so a Task claimed during this turn owns the tools loaded for it.
    [current_compaction_epoch] is read here and again at each load: a turn
    commits its compaction while it composes a request, after this bind, and a
    load made after that belongs to the new epoch. Such a load retires the
    ones made before the commit. A load that reads [Unreadable] keeps the
    epoch held so far and retires none; a commit it could not see gives the
    next bind another epoch, which drops them. It may yield. *)
val create
  :  restored:restored
  -> trace_id:Keeper_id.Trace_id.t
  -> task_id:Keeper_id.Task_id.t option
  -> keeper_turn:int
  -> current_compaction_epoch:(unit -> compaction_epoch)
  -> current_task_id:(unit -> (Keeper_id.Task_id.t option, string) result)
  -> surface:surface_entry list
  -> t

val pending_names : t -> string list

(** Execute the actual tool-set extension, then record the installed names
    and exact load invocation in one serialized update. If [apply] raises,
    no receipt is added. An unavailable work identity returns
    [Work_scope_unavailable] without calling [apply] or changing receipts.
    Only the loader may supply [names], from the entries
    it resolved, never directly from the request. The callback must not call
    this module recursively. *)
val loaded
  :  t
  -> invocation:Agent_core.Tool_contract.Invocation.t
  -> names:string list
  -> apply:(unit -> unit)
  -> (unit, error) result

(** Consume only this name's outstanding load when its handler is reached.
    Ordinary history-based carry remains responsible for tools already used.
    A load never dispatched is retired by {!create} instead. *)
val dispatched : t -> name:string -> unit
