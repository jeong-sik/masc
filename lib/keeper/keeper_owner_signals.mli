(** Signals the Keeper owner raises into a turn, readable by runtime adapters.

    See the implementation for why this module exists separately from
    [Keeper_owner]: the owner calls the adapters, so they cannot depend on it.
    The operator interrupt classifier lives in a lower-level registry module. *)

exception Stop_active_child
(** Server shutdown stops an owner's running turn with this reason. It is
    the same constructor as [Posix_spawn_process_mgr.Stop_without_grace]:
    the turn is abandoned, so the processes it started end with SIGKILL and
    no TERM grace (#49684). *)

(** Who stopped a turn on purpose. *)
type stop =
  | Server_stop  (** The server is going down. The request goes on after it. *)
  | Operator_stop  (** A person called the request off. *)

val deliberate_stop : exn -> stop option
(** Read a cancellation through every Eio wrapper and combined shape. A
    combined reason is a deliberate stop only when each member is one, and an
    operator's stop among them counts over the server's. [None] is an
    unrelated or mixed cancellation. *)

val is_owner_cancel_reason : exn -> bool
(** Whether {!deliberate_stop} names one. Any other cancellation remains
    ambiguous to the native session store. *)

val is_server_stop : exn -> bool
(** Only [Server_stop]: the native call this cancellation reaches stays open
    for a later process. *)
