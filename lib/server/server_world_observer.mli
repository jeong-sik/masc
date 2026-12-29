(** Narration for the Dashboard's live World view. The route requires an
    administrator session because it calls the host's default model order.
    Its only input is a question and the scene the reader saw. It looks
    up no Keeper, does not enter a conversation and has no tools. *)

val answer
  :  base_path:string
  -> string
  -> (Yojson.Safe.t, Server_refusal.t) result
(** A whole-scene question first selects from the visible catalog. Pinned
    readings keep all supplied links, comparisons require both endpoints.
    Only a draft supported by a separate review is returned. The response
    names the runtimes, the positions read and the subset cited, numbered
    from one in the original request. *)
