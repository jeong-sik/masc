(** Workspace memory wire codecs: the ledger and the context each Keeper observed. *)

val workspace_memory_ledger_path : string
val workspace_memory_context_path : string

(** {1 Workspace Memory Ledger, Context & Keeper Journal} *)

type workspace_ledger_fact = {
  claim_text : string option;
  disposition_kind : string;
  disposition_detail : string option;
  source_state : string;
}

type workspace_memory_ledger = {
  status : string;
  ledger_sha256 : string option;
  claims : (string * string) list;
  conflicts : (string * string) list;
  facts : workspace_ledger_fact list;
}

type workspace_context_obs =
  | Ctx_missing
  | Ctx_unavailable of string
  | Ctx_available of { revision : int; fact_count : int }

type workspace_context_keeper = {
  keeper_id : string;
  ordinary : workspace_context_obs;
  source_bound : workspace_context_obs;
}

type workspace_context_discovery =
  | Discovery_available of workspace_context_keeper list
  | Discovery_unavailable of string

type workspace_memory_context = {
  generated_at : float;
  discovery : workspace_context_discovery;
}

val decode_workspace_memory_ledger :
  Yojson.Safe.t -> (workspace_memory_ledger, string) result
val decode_workspace_memory_context :
  Yojson.Safe.t -> (workspace_memory_context, string) result

val int_or_zero_k : Yojson.Safe.t -> string -> int

val float_or_zero_k : Yojson.Safe.t -> string -> float
