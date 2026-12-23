(** World Memory wire codecs: claims, conflicts, writers, and the recovery acts. *)

val world_memory_path : string

val keeper_memory_act_path : keeper:string -> string

(** {1 World Memory, Temporal Memory Diff & Keeper Memory Recovery Acts} *)

type world_ledger_state =
  | World_ledger_missing
  | World_ledger_available

type briefing_status =
  | Briefing_missing
  | Briefing_current

type writer_state =
  | Writer_open
  | Writer_idle
  | Writer_asking
  | Writer_resting
  | Writer_refused_at_bottom
  | Writer_booting
  | Writer_retired
  | Writer_stopped of string
  | Writer_no_writer

type memory_recovery_act =
  | Act_resume
  | Act_adopt of { observed : string }
  | Act_restart_reading of { observed : string }
  | Act_skip_item of { turn_log : string; line : int }
  | Act_skip_line of { offset : int }

type world_edge_kind =
  | World_edge_supersedes
  | World_edge_refines
  | World_edge_contradicts

val equal_world_edge_kind : world_edge_kind -> world_edge_kind -> bool

type world_memory_edge = {
  from_fact_id : string;
  to_fact_id : string;
  kind : world_edge_kind;
  reason : string;
}

type world_claim = {
  claim_id : string;
  claim : string;
  stage : string;
  supporting_keepers : string list;
  support_count : int;
  category : string;
  scope : string;
}

type competing_claim = {
  keeper_id : string;
  claim_sha256 : string;
  claim : string;
  origin : string;
}

type memory_conflict = {
  conflict_id : string;
  description : string;
  member_count : int;
  competing_claims : competing_claim list;
}

type snapshot_file_status =
  | Snapshot_file_present of { sha : string; bytes : int }
  | Snapshot_file_fault of string

type librarian_writer_row = {
  keeper : string;
  state : writer_state;
  available_act_tokens : string list;
  snapshot_file : snapshot_file_status option;
}

type librarian_writers_section =
  | Writers_none_in_process
  | Writers_running of {
      error_count : int;
      warn_count : int;
      keepers : librarian_writer_row list;
    }

type world_briefing = {
  status : briefing_status;
  text : string option;
  source_ids_count : int;
}

type world_memory = {
  ledger_state : world_ledger_state;
  ledger_sha256 : string option;
  claims_count : int;
  facts_count : int;
  conflicts_count : int;
  claims : world_claim list;
  edges : world_memory_edge list;
  active_conflicts : memory_conflict list;
  briefing : world_briefing;
  librarian_writers : librarian_writers_section;
}

type memory_act_answer =
  | Memory_act_done of writer_state
  | Memory_act_refused of { code : string; detail : string option }
  | Memory_act_invalid of string
  | Memory_act_no_writer

val decode_world_memory : Yojson.Safe.t -> (world_memory, string) result
val encode_memory_act_request : memory_recovery_act -> Yojson.Safe.t
val decode_memory_act_answer :
  status_code:int -> Yojson.Safe.t -> (memory_act_answer, string) result

val decode_writer_state_string : Yojson.Safe.t -> string -> (writer_state, string) result

val decode_snapshot_file_opt : Yojson.Safe.t -> (snapshot_file_status option, string) result
