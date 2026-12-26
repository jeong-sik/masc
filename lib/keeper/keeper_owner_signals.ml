(** Signals the Keeper owner raises into a turn, readable by the runtime
    adapters that observe them.

    [Keeper_owner] calls the adapters, so the adapters cannot reference it back.
    That left them unable to tell a cancellation they caused from one they did
    not: every [Eio.Cancel.Cancelled] was recorded as [Transport_interrupted],
    a recovery failure, so a turn the owner had stopped itself cost the Keeper
    the official-client session it was in (#28012).

    The signal and the lower-level typed operator-interrupt classifier can sit
    below both without inverting their dependency. The alternative was matching
    on [Printexc.to_string], which is the classifier shape #26770 removed. *)

(** The owner stopped a turn it had started. Not an ambiguity: the owner knows
    the turn did not complete and knows why. Only server shutdown stops an
    owner. A native call that is still open keeps its journal and its operation
    stays Running, so the next process goes on from it. An operation with no
    open call records [Interrupted_by_restart], or the success of a request
    whose answer the turn had stored. It is the
    process layer's [Stop_without_grace]: nothing waits on the abandoned
    turn's processes, so they get SIGKILL without the TERM grace. Before,
    a vendor CLI or a TERM-ignoring tool held shutdown for the full grace
    (#49684). *)
exception Stop_active_child = Posix_spawn_process_mgr.Stop_without_grace

let rec is_server_stop = function
  | Stop_active_child -> true
  | Eio.Cancel.Cancelled inner -> is_server_stop inner
  | Stdlib.Fun.Finally_raised inner -> is_server_stop inner
  | Eio.Exn.Multiple [] -> false
  | Eio.Exn.Multiple members ->
    List.for_all (fun (member, _backtrace) -> is_server_stop member) members
  | _ -> false

let rec is_owner_cancel_reason = function
  | Stop_active_child -> true
  | reason when Keeper_operator_interrupt.is_operator_interrupt reason -> true
  | Eio.Cancel.Cancelled inner -> is_owner_cancel_reason inner
  | Stdlib.Fun.Finally_raised inner -> is_owner_cancel_reason inner
  | Eio.Exn.Multiple [] -> false
  | Eio.Exn.Multiple members ->
    List.for_all (fun (member, _backtrace) -> is_owner_cancel_reason member) members
  | _ -> false
