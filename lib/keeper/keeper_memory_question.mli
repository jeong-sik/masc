(** A question about the asking Keeper's ordinary current claims. The
    Keeper's own order supplies the Exact slots. Neither stage uses tools.
    Only the second sees memories, as request-local numbered candidates. *)

type refusal =
  | Access_denied
  | Snapshot_changed
  | Order_unavailable
  | Order_busy
  | Instructions_unavailable
  | Expansion_failed
  | Ranking_failed
  | Judgment_failed

val refusal_kind : refusal -> string
val refusal_text : refusal -> string

type answer

val ask
  :  config:Workspace.config
  -> keeper_name:string
  -> binding:Keeper_memory_writers.binding
  -> query:string
  -> question:string
  -> (Keeper_memory_observation.t * answer, refusal) result
(** Read a single writer-confirmed projection. Check the same workspace,
    owner, model order and writer image before each outbound request
    (including token measurements) and before accepting an answer.
    Unavailable ranking or a failed model never stands for abstention. *)

val page
  :  limit:int
  -> answer
  -> Keeper_memory_os_types.fact list * (string * Yojson.Safe.t) list
(** Limit only the returned evidence. Include the judgment's scope and
    coverage even when its evidence would occupy more than one page. *)
