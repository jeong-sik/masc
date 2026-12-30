(** Typed block-level shared artifact draft, 3-way merge batch execution,
    and append-only JSONL journal (schema [masc.artifact_draft.v3],
    RFC workspace-documents-are-written-together §4.2). *)

val schema : string

type target =
  { artifact_id : string
  ; generation : string
  }

val equal_target : target -> target -> bool

type block =
  { id : Draft_block.Block_id.t
  ; parent : Draft_block.Block_id.t option
  ; body : Draft_block.body
  ; rev : int
  ; edited_by : string
  ; edited_at : string
  }

type export_record =
  { format : Export_format.t
  ; attachment : Agent_core_sha256.t
  ; draft_revision : int
  ; actor : string
  ; at : string
  }

type t = private
  { target : target
  ; base_publication : int
  ; base_sha256 : Agent_core_sha256.t
  ; rev : int
  ; blocks : block list
  ; discussion : Artifact_discussion.event list
  ; exports : export_record list
  }

type position =
  { parent : Draft_block.Block_id.t option
  ; after : Draft_block.Block_id.t option
  }

type op =
  | Insert of
      { id : Draft_block.Block_id.t
      ; at : position
      ; body : Draft_block.body
      }
  | Update of
      { id : Draft_block.Block_id.t
      ; body : Draft_block.body
      }
  | Move of
      { id : Draft_block.Block_id.t
      ; at : position
      }
  | Delete of Draft_block.Block_id.t

type save =
  { target : target
  ; expected : int
  ; request : Draft_block.Draft_request_id.t
  ; ops : op list
  ; answering : string option
  }

type structure_problem =
  | Parent_not_toggle
  | Has_children
  | Cycle

type conflict_reason =
  | Overlap of Draft_block_diff3.hunk list
  | Kind_changed
  | Deleted_meanwhile
  | Changed_meanwhile
  | Anchor_gone
  | Structure of structure_problem

type block_conflict =
  { block : Draft_block.Block_id.t
  ; reason : conflict_reason
  }

type invalid =
  | Empty_batch
  | Unknown_block of Draft_block.Block_id.t
  | Expected_ahead
  | Id_taken of Draft_block.Block_id.t
  | Attachment_unreadable of Agent_core_sha256.t
  | Unknown_thread of string
  | Request_reused

type save_unavailable =
  | Invalid_actor
  | Invalid_artifact_id
  | Draft_missing
  | Body_too_large
  | Journal_undecodable of string
      (** The stored journal does not decode as this build's draft schema
          (for example a pre-v3 draft). The reason stays internal. *)
  | Storage_failure of string

type save_result =
  | Saved of
      { rev : int
      ; blocks : block list
      ; merged : Draft_block.Block_id.t list
      }
  | Conflict of
      { current_rev : int
      ; conflicts : block_conflict list
      ; merged : block list
      }
  | Generation_changed of target
  | Invalid of invalid
  | Unavailable of save_unavailable
  | Commit_uncertain

type delta =
  { from_rev : int
  ; rev : int
  ; changed_blocks : block list
  ; deleted_blocks : Draft_block.Block_id.t list
  ; block_order : Draft_block.Block_id.t list
  }

type journal_entry =
  | Opened of
      { target : target
      ; base_publication : int
      ; base_sha256 : Agent_core_sha256.t
      ; blocks : block list
      ; actor : string
      ; at : string
      }
  | Saved_entry of
      { rev : int
      ; request : Draft_block.Draft_request_id.t
      ; fingerprint : Agent_core_sha256.t
      ; actor : string
      ; at : string
      ; changed_blocks : block list
      ; deleted_ids : Draft_block.Block_id.t list
      ; block_order : Draft_block.Block_id.t list
      ; merged_ids : Draft_block.Block_id.t list
      ; answering : string option
      }
  | Discussed of
      { event : Artifact_discussion.event
      ; rev : int option
      ; changed_block : block option
      }
  | Published of
      { publication : int
      ; base_sha256 : Agent_core_sha256.t
      ; draft_revision : int
      ; actor : string
      ; at : string
      }
  | Exported of
      { format : Export_format.t
      ; attachment : Agent_core_sha256.t
      ; draft_revision : int
      ; actor : string
      ; at : string
      }

type history

val current : history -> t
val blocks_at_rev : history -> int -> block list option
val render_at_rev : history -> int -> (string, string) result
val delta : history -> since:int -> delta option
val find_block : t -> Draft_block.Block_id.t -> block option
val blocks_of_doc_nodes :
  actor:string -> at:string -> Draft_block_markdown.doc_node list -> block list
val doc_nodes_of_blocks :
  block list -> (Draft_block_markdown.doc_node list, string) result
val render_markdown : t -> (string, string) result
val attachments_of_save : save -> Agent_core_sha256.t list

val open_entry :
  target:target ->
  base_publication:int ->
  base_sha256:Agent_core_sha256.t ->
  blocks:block list ->
  actor:string ->
  at:string ->
  (journal_entry * history, string) result

val fold_jsonl : string -> (history, string) result
val entry_to_jsonl_line : journal_entry -> string
val entry_of_json : Yojson.Safe.t -> (journal_entry, string) result

val apply_save :
  history ->
  actor:string ->
  at:string ->
  save ->
  [ `Commit of journal_entry * history * save_result | `Return of save_result ]

val apply_discussion :
  history ->
  actor:string ->
  at:string ->
  mentions:Artifact_discussion.mention_receipt list ->
  ?updated_block:block ->
  Artifact_discussion.request ->
  (journal_entry * history * Artifact_discussion.event, string) result

val apply_published :
  history ->
  publication:int ->
  base_sha256:Agent_core_sha256.t ->
  draft_revision:int ->
  actor:string ->
  at:string ->
  (journal_entry * history, string) result

val apply_exported :
  history ->
  format:Export_format.t ->
  attachment:Agent_core_sha256.t ->
  draft_revision:int ->
  actor:string ->
  at:string ->
  (journal_entry * history, string) result

val export_record_to_json : export_record -> Yojson.Safe.t

val invalid_to_string : invalid -> string
val structure_problem_to_string : structure_problem -> string

val target_to_json : target -> Yojson.Safe.t
val target_of_json : Yojson.Safe.t -> (target, string) result
val block_to_json : block -> Yojson.Safe.t
val block_of_json : Yojson.Safe.t -> (block, string) result
val position_to_json : position -> Yojson.Safe.t
val position_of_json : Yojson.Safe.t -> (position, string) result
val op_to_json : op -> Yojson.Safe.t
val op_of_author_json :
  is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  Yojson.Safe.t ->
  (op, string) result
val save_of_author_json :
  is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  Yojson.Safe.t ->
  (save, string) result

val storage_unavailable_message : string
(** Public wording for a storage failure reported by a draft operation. *)

val journal_undecodable_message : string
(** Public wording for a stored draft journal this build cannot decode. Retrying
    does not change it; an operator removes the journal. *)

val save_unavailable_message : save_unavailable -> string
(** Public wording for a save refusal. Storage diagnostics stay internal. *)

val saved_receipt_to_json :
  submitted:save ->
  next_request:Draft_block.Draft_request_id.t ->
  rev:int ->
  blocks:block list ->
  merged:Draft_block.Block_id.t list ->
  Yojson.Safe.t
(** Bind the committed revision and changed blocks to the command accepted by
    the store. Replaying that command acknowledges its original revision. *)

val save_result_to_json : save_result -> Yojson.Safe.t
