(** Narration for the Dashboard's live World view. The route requires an
    administrator session because it calls the host's default model order.
    It resolves memory references as the admitted reader. It does not
    enter a conversation and has no tools. *)

type activity = Choosing | Waiting | Measuring | Requesting

val answer
  :  base_path:string
  -> caller:Auth_gate.authenticated
  -> ?report:(Server_world_evidence.stage -> activity -> unit)
  -> string
  -> (Yojson.Safe.t, Server_refusal.t) result
(** [report] observes the actual stage and seat or dispatch decision.
    It may run with a model permit held and must not block.
    A queued call rechecks the session on account changes and expiry, and
    its memory coverage on in-process writes or changes of readership.
    Dispatch and publication recheck even when no change was announced.
    A whole-scene question first selects from the visible catalog. Pinned
    readings keep all supplied links, comparisons require both endpoints.
    Only a draft supported by a separate review is returned. The response
    names the runtimes, the positions read and the subset cited, numbered
    from one in the original request. *)
