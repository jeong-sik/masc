(** A question about the asking Keeper's ordinary current claims. The
    Keeper's own order supplies the Exact slots. Only the judge receives
    numbered claims. Request other expressions only when the original
    searches leave the question open with records still unseen. *)

type refusal

val refusal_kind : refusal -> string
val refusal_text : refusal -> string
val failure_class : refusal -> Tool_result.tool_failure_class
val refusal_fields : refusal -> (string * Yojson.Safe.t) list
val effect_disposition : refusal -> Tool_result.failure_effect_disposition

type answer

val writer_failure
  :  keeper_name:string
  -> answer:answer
  -> Librarian_store.stop Librarian_observation_laws.notice
  -> refusal
(** A final check in the publishing tool lost the writer after [ask].
    Keep its typed reason and whether any dispatch was admitted. *)

val ask
  :  config:Workspace.config
  -> keeper_name:string
  -> binding:Keeper_memory_writers.binding
  -> query:string
  -> question:string
  -> (Keeper_memory_observation.t * answer, refusal) result
(** Let an ongoing publication settle before the first read. Never wait for
    a writer while holding a model seat. Check the same workspace,
    owner, model order and writer image before each outbound request
    (including token measurements) and before accepting an answer.
    Unavailable ranking or a failed model never stands for abstention. *)

val page
  :  limit:int
  -> answer
  -> Keeper_memory_os_types.fact list * (string * Yojson.Safe.t) list
(** Limit only the returned evidence. [limit] is the validated question
    limit, at least two. Interleave conflicting accounts so each retains
    a cited claim. The entry for each returned claim gives the first
    search that found it and, for a conflict, its side. *)
