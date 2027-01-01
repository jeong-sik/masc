(** Prompt capture wire codecs: the index, one capture, and the difference of two. *)

val keeper_prompt_captures_path : keeper:string -> limit:int -> string
val keeper_prompt_capture_path : keeper:string -> turn_ref:string -> string
val keeper_prompt_diff_path :
  keeper:string -> from_ref:string -> to_ref:string -> string


(** {1 Multi-Turn Prompt & Context Captures ([/prompt-captures], [/prompt-capture], [/prompt-diff])} *)

type prompt_block_destination =
  | Dest_system_prompt
  | Dest_extra_context
  | Dest_unverified

val equal_prompt_block_destination :
  prompt_block_destination -> prompt_block_destination -> bool

type prompt_index_block = {
  pib_id : Prompt_block_id.t;
  pib_bytes : int;
  pib_sha256 : Agent_core_sha256.t;
  pib_destination : prompt_block_destination;
}

type prompt_index_entry = {
  pie_turn_ref : string;
  pie_trace_id : string;
  pie_absolute_turn : int;
  pie_captured_at_unix : float;
  pie_capture_id : Agent_core_sha256.t option;
  pie_total_block_bytes : int;
  pie_assembled_bytes : int;
  pie_has_assembled : bool;
  pie_system_prompt_bytes : int;
  pie_has_system_prompt : bool;
  pie_ordinary_memory_ids : string list option;
  pie_blocks : prompt_index_block list;
}

type prompt_capture_index = {
  pci_keeper : string;
  pci_skipped_rows : int;
  pci_entries : prompt_index_entry list;  (** Distinct [turn_ref]s, newest first. *)
}

type prompt_captured_block = {
  pcb_id : Prompt_block_id.t;
  pcb_bytes : int;
  pcb_sha256 : Agent_core_sha256.t;
  pcb_destination : prompt_block_destination;
  pcb_text : string;
}

type prompt_capture = {
  pc_keeper : string;
  pc_turn_ref : string;
  pc_trace_id : string;
  pc_absolute_turn : int;
  pc_captured_at_unix : float;
  pc_capture_id : Agent_core_sha256.t option;
  pc_blocks : prompt_captured_block list;  (** Assembly order. *)
  pc_assembled : string option;
  pc_assembled_bytes : int;
  pc_system_prompt : string option;
  pc_system_prompt_partition : Yojson.Safe.t option;
}

type prompt_diff_line =
  | Diff_context of { old_line : int; new_line : int; text : string }
  | Diff_removed of { old_line : int; text : string }
  | Diff_added of { new_line : int; text : string }

type prompt_diff_hunk = {
  pdh_old_start : int;
  pdh_old_count : int;
  pdh_new_start : int;
  pdh_new_count : int;
  pdh_lines : prompt_diff_line list;
}

type prompt_block_diff =
  | Block_diff_added of {
      id : Prompt_block_id.t;
      to_bytes : int;
      to_sha256 : Agent_core_sha256.t;
      to_destination : prompt_block_destination;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_removed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      from_destination : prompt_block_destination;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_changed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      to_sha256 : Agent_core_sha256.t;
      from_destination : prompt_block_destination;
      to_destination : prompt_block_destination;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_unchanged of {
      id : Prompt_block_id.t;
      bytes : int;
      sha256 : Agent_core_sha256.t;
      destination : prompt_block_destination;
    }

type prompt_carrier_diff =
  | Carrier_both_absent
  | Carrier_same of { bytes : int; sha256 : Agent_core_sha256.t }
  | Carrier_added of {
      to_bytes : int;
      to_sha256 : Agent_core_sha256.t;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_removed of {
      from_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_changed of {
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      to_sha256 : Agent_core_sha256.t;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }

type prompt_diff_summary = {
  pds_from_total_bytes : int;
  pds_to_total_bytes : int;
  pds_delta_bytes : int;
  pds_blocks_added : int;
  pds_blocks_removed : int;
  pds_blocks_changed : int;
  pds_blocks_unchanged : int;
}

type prompt_diff = {
  pd_keeper : string;
  pd_from_turn_ref : string;
  pd_to_turn_ref : string;
  pd_from_captured_at_unix : float;
  pd_to_captured_at_unix : float;
  pd_from_capture_id : Agent_core_sha256.t option;
  pd_to_capture_id : Agent_core_sha256.t option;
  pd_summary : prompt_diff_summary;
  pd_blocks : prompt_block_diff list;
  pd_system_prompt : prompt_carrier_diff;
  pd_assembled : prompt_carrier_diff;
}

val decode_prompt_capture_index :
  Yojson.Safe.t -> (prompt_capture_index, string) result
(** Strictly decode [masc.prompt-capture-index.v1]. Refuses unknown schema,
    unknown block ids/destinations, invalid SHA-256 digests, or mismatched counts. *)

val decode_prompt_capture : Yojson.Safe.t -> (prompt_capture, string) result
(** Strictly decode [masc.prompt-capture.v1]. Verifies block [bytes] and
    [sha256] against [text], [assembled_bytes] against [assembled], and atomic
    [system_prompt]/[system_prompt_partition] presence. Older detail responses
    omit [capture_id]. A present identifier must be a single SHA-256 digest. *)

val decode_prompt_diff : Yojson.Safe.t -> (prompt_diff, string) result
(** Strictly decode [masc.prompt-diff.v1]. Refuses unknown schema, diff status,
    hunk line kind, or inconsistent byte/block summary counts. *)
