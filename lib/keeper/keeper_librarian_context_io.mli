type captured =
  { input : Keeper_librarian_context.input
  ; pending_queue_empty : bool
  ; stored_version : Keeper_librarian_context.version option
  ; stored_has_pockets : bool
  }

val capture_with_queue_state :
  base_path:string -> keepers_dir:string -> keeper_name:string -> captured
(** Like {!capture}, and also reports whether both authoritative pending queues
    were read cleanly and contained zero pending entries before readership
    filtering, along with the stored snapshot version and pocket presence. *)

val capture : base_path:string -> keepers_dir:string -> keeper_name:string -> Keeper_librarian_context.input
(** Read-only event and outstanding-chat snapshots, without Owner mailbox
    calls or growing pagination. Invoke on an IO worker. Nothing is claimed
    or consumed. Source read failures are recorded in [input.unavailable].
    Queue sources and retained pockets are filtered through the server-bound
    Keeper's current Board readership before any raw payload reaches a model. *)

val sources_departed :
  base_path:string -> keeper_name:string -> Keeper_librarian_context.input -> bool
(** On an IO worker, check the original event and outstanding chat identities
    against both unfiltered queues. Only a complete read can establish that
    all inputs left. A running chat still counts. No source is consumed. *)
