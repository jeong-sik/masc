(** Durable source evidence for a source fact whose code output could not yet be
    decided. No credentials, executable callbacks or provider poll cache live
    here. The engine persists this alongside the immutable pending source fact. *)
type scope = Host | Native_clients | Endpoint of string [@@deriving yojson]
type checkout = {
  path : string; common_dir : string; branch : string; head : string; tree : string;
  origin : string option; remotes : string list; known_heads : string list;
} [@@deriving yojson]
type work_ref = {
  repository_id : string; repository_url : string; head_repository_url : string;
  branch : string; head : string;
} [@@deriving yojson]
type pull_state = Open | Closed | Merged [@@deriving yojson]
type pull = {
  canonical_id : string; repository_url : string; head_repository_url : string option;
  head_branch : string; head : string; head_tree : string option;
  title : string; body : string; draft : bool;
  created_at : float; updated_at : float; state : pull_state;
} [@@deriving yojson]
type end_ref = { path : string; head : string; branch : string; origin : string option } [@@deriving yojson]
type git_baseline = { scope : scope; checkouts : checkout list; ending : end_ref list } [@@deriving yojson]
type pull_baseline = { work : work_ref; end_work : work_ref; pulls : pull list } [@@deriving yojson]
type unresolved =
  | Source_unreadable of string
  | Baseline_unattestable of string
[@@deriving yojson]
type descriptor = {
  keeper_name : string;
  turn_ref : string;
  began_at : float;
  ended_at : float;
  baseline_unknown : unresolved list;
  git : git_baseline list;
  pulls : pull_baseline list;
} [@@deriving yojson]
type status =
  | Waiting_on_source of unresolved list
  | Unattestable of unresolved list
[@@deriving yojson]
type t = { descriptor : descriptor; status : status } [@@deriving yojson]

val validate : t -> (unit,string) result
(** Reject malformed immutable Git references and contradictory observation
    states before a recovered row is allowed to perform source reads. *)
