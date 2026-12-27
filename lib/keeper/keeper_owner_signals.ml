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
    owner, and it ends the run, not the request: the native call stays open
    for the next server start to resume. It is the process layer's
    [Stop_without_grace]: nothing waits on the abandoned turn's processes, so
    they get SIGKILL without the TERM grace. Before, a vendor CLI or a
    TERM-ignoring tool held shutdown for the full grace (#49684). *)
exception Stop_active_child = Posix_spawn_process_mgr.Stop_without_grace

type stop =
  | Server_stop
  | Operator_stop

(* Eio combines the reasons that reached one switch. A wrapper says what its
   reason says, and an unrelated error among the reasons leaves the end
   unexplained. Between the two deliberate stops the operator's counts: a
   person called the request off, so no later server start picks it up. *)
let rec deliberate_stop = function
  | Stop_active_child -> Some Server_stop
  | Keeper_operator_interrupt.Operator_interrupt -> Some Operator_stop
  | Eio.Cancel.Cancelled inner | Stdlib.Fun.Finally_raised inner -> deliberate_stop inner
  | Eio.Exn.Multiple [] -> None
  | Eio.Exn.Multiple ((first, _backtrace) :: rest) ->
    List.fold_left
      (fun stop (member, _backtrace) ->
         match stop, deliberate_stop member with
         | None, _ | _, None -> None
         | Some Server_stop, Some Server_stop -> Some Server_stop
         | Some Operator_stop, Some (Server_stop | Operator_stop)
         | Some Server_stop, Some Operator_stop -> Some Operator_stop)
      (deliberate_stop first)
      rest
  | _ -> None
;;

let is_owner_cancel_reason exn = Option.is_some (deliberate_stop exn)

let is_server_stop exn =
  match deliberate_stop exn with
  | Some Server_stop -> true
  | Some Operator_stop | None -> false
;;
