(** The public error vocabulary of Keeper chat operations, shared by the
    server that sends it and the TUI that reads it back: one closed kind, its
    wire code and fixed message, and what a failure of that kind before
    acceptance says about admission. Diagnostic text never travels here; it
    stays with the server's typed cause and operator log. *)

type kind =
  | Invalid_input | Unknown_operation | Not_queued | Idempotency_conflict
  | Native_call_unsettled | Store_fenced | Store_commit_unknown | Store_unreadable
  | Owner_unavailable | Owner_stopping
  | Interrupt_failed | Operation_forbidden | Keeper_paused | Keeper_not_started | Unknown_keeper
  | Keeper_no_runtime | Turn_not_allowed | Access_unreadable
  | Journal_unreadable | Journal_corrupt | Journal_unsupported_version | Journal_missing | Journal_pruned
  | Cursor_refusal of Keeper_chat_event_log.cursor_refusal

val all : kind list
(** Every kind, derived. *)

val code : kind -> string
(** The wire value of [error] / [error_code] / a run error's [code]. *)

val message : kind -> string

val of_code : string -> kind option
(** The kind whose {!code} is [wire], read off {!all}; [None] for any other
    value. *)

(** What a failure that arrived before the client observed acceptance says
    about the operation. *)
type pre_acceptance =
  | Not_accepted
      (** This attempt admitted nothing, including when a Keeper Owner
          refused it before writing. An earlier attempt under the same
          id may still have been admitted. *)
  | Acceptance_unknown
      (** The failure may follow a durable admission. The TUI keeps the
          operation held and reads it back by its id before it acts again. *)

val pre_acceptance : kind -> pre_acceptance
(** [Owner_unavailable] is [Not_accepted]: the request never reached an
    Owner, because the inventory was not installed or the keeper's Owner was
    absent or failed to start. [Store_fenced] is [Not_accepted] when a
    prior fault prevents admission or the fork journal cannot establish
    that this ID is free. Neither case writes a new operation.
    [Store_unreadable] is [Not_accepted]: a read failed before any write.
    [Store_commit_unknown] stays [Acceptance_unknown]: the Owner may have
    committed before its store failed. [Keeper_not_started] is
    [Not_accepted]: a new message for a Keeper that only an operator starts
    is refused before the Owner is asked to record it. [Keeper_no_runtime],
    [Turn_not_allowed] and [Access_unreadable] are [Not_accepted]: the route
    refuses a person Keeper's caller before anything is queued. *)

val of_command_error : Keeper_owner_registry.command_error -> kind
(** The kind every surface answers a typed Owner command failure with: the
    HTTP submission and control routes and the Keeper chat tools. A lookup
    that reached no Owner (inventory not installed, Owner absent, unavailable
    or failed to start) is [Owner_unavailable]. *)
