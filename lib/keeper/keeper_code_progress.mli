(** Code output observed around one cable-admitted Keeper turn. These reads
    are observations of Git objects and provider work, never tool-call or
    conversation classifiers. They grant no execution authority. *)

type work_ref = {
  repository_id : string;
  repository_url : string;
  head_repository_url : string;
  branch : string;
  head : string;
}

type pull = {
  canonical_id : string;
  repository_url : string;
  head_repository_url : string;
  head_branch : string;
  head : string;
  title : string;
  body : string;
  draft : bool;
}
(** The upstream PR's own identity and semantic content. This deliberately
    contains no inferred Keeper author. A matching PR is external work on the
    admitted checkout's exact ref, even when the provider account is shared. *)

type pull_reader =
  config:Workspace.config -> work_ref -> (pull list, string) result

val install_pull_reader : pull_reader -> unit
(** Install a reader that performs a fresh provider request on every call.
    A cached poll cannot implement this contract. Failure must remain Error,
    never an empty successful list. The server owns credentials and transport. *)

type output =
  | Git_output of { identity : string; revision : string }
  | Pull_work_revision of { identity : string; revision : string }

type comparison = {
  outputs : output list;
  unresolved : string list;
}

val compare_pulls :
  work:work_ref -> before:(pull list, string) result ->
  after:(pull list, string) result -> comparison
(** Compare two fresh complete reads. Only the precise head repository,
    branch and head of the admitted work can correlate. Title/body/draft/head
    are content; checks, reviews and updated timestamps are not code output.
    Unrelated or uncorrelatable rows do not become personal attribution. *)

type observation
val begin_turn :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  Patchbay_runtime.started_turn -> observation option
(** Capture only a turn admitted by an active cable; None on other turns.
    A failed read stays in the observation and is reported when it settles. *)
val finish_turn : observation -> unit
(** Read again and record actual output on the exact started-turn token before
    turn_closed is emitted. Neither a failed Git read nor an unreadable PR
    source is described as an unchanged worktree. *)

module For_testing : sig
  val observe_host : root:string -> keeper_name:string -> before:(unit -> unit) -> comparison
end
