(** Knowledge domain wire codecs: Board posts/comments, Wiki
    ([/api/v1/wiki*]), Artifacts, World Memory ([Query.worldMemory]),
    Temporal Memory Diff ([/api/v1/memory/diff]), and Keeper Memory Recovery
    Acts ([/api/v1/keepers/:name/memory/act]). *)

open Masc_tui_core

(** {1 Endpoint Builders} *)

val board_list_path :
  ?sort_by:string ->
  ?hearth:string ->
  ?signal_only:bool ->
  ?limit:int ->
  ?offset:int ->
  unit ->
  string
(** [GET /graphql] path of [Query.boardPosts] for the Board feed. *)

val board_post_path :
  post_id:string -> ?comment_offset:int -> ?comment_limit:int -> unit -> string
(** [GET /graphql] path of [Query.boardPost] for a Board thread. *)

val board_hearths_path : string
val board_comment_path : string
val board_vote_path : string
val board_comment_vote_path : string
val board_pin_path : string
val board_delete_path : string

val wiki_index_path : string

val wiki_page_path : page:string -> string
val wiki_put_path : page:string -> string
val wiki_log_path : limit:int -> string
val wiki_search_path : query:string -> limit:int -> string
val wiki_lint_path : string
val published_artifacts_path : string
(** [GET /graphql] path of [Query.publishedArtifacts]. *)
val published_artifact_detail_path : id:string -> ?revision:int -> unit -> string
(** [GET /graphql] path of [Query.publishedArtifact]. *)
val published_artifact_checks_path : string
val published_artifact_checks_read_path : string
val published_artifact_shares_path : string
val world_memory_path : string

val memory_diff_path :
  keeper:string option ->
  ?window:string ->
  ?from_rev:int ->
  ?to_rev:int ->
  unit ->
  string

val keeper_memory_act_path : keeper:string -> string

(** {1 Board Posts & Comments} *)

type post_kind =
  | Human_post
  | Automation_post
  | System_post

type post_visibility =
  | Vis_public
  | Vis_unlisted
  | Vis_internal
  | Vis_direct

type board_media_kind =
  | Media_audio
  | Media_midi

type board_typed_media = {
  media_kind : board_media_kind;
  label : string;  (** The entry's name, else its URL or short artifact hash. *)
  bytes : int option;  (** Reported only for a stored artifact. *)
}
(** An audio or MIDI entry of [meta.attachments]. *)

type board_post = {
  id : string;
  title : string;
  body : string;
  author : string;
  hearth : string option;
  post_kind : post_kind option;
  visibility : post_visibility option;
  created_at_unix : float;
  updated_at_unix : float option;
  score : int;
  comment_count : int;
  author_karma : int Observed.t;
  succession_chain_root_id : string option;
  chain_depth : int option;
  is_signal : bool;
  pinned : bool;
  attachments : Wire_attachment.t list;
  typed_media : board_typed_media list;
}

type board_comment = {
  id : string;
  post_id : string;
  parent_id : string option;
  author : string;
  body : string;
  created_at_unix : float;
  score : int;  (** [votes_up - votes_down] from the server row. *)
  attachments : Wire_attachment.t list;
}

type board_feed = {
  posts : board_post list;
  count : int;
  sort_by : string;
  signal_only : bool;
}

val decode_board_feed :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (board_feed, string) result
(** Decodes a GraphQL [Query.boardPosts] response via
    {!Planning_graphql_normalize} and {!Board_posts_graphql_j}. *)

val decode_board_thread :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (board_post * board_comment list, string) result
(** Decodes a GraphQL [Query.boardPost] response via
    {!Planning_graphql_normalize} and {!Board_post_graphql_j}. *)

type board_post_extras = {
  audience_label : string option;
  closed_by : string option;
  closed_successor_id : string option;
  flair_label : string option;
  reaction_summary : string option;
}

type board_feed_meta = {
  has_more : bool;
  filtered_out_count : int;
  signal_scan_truncated : bool;
  post_extras : (string * board_post_extras) list;
}

type board_comment_page = {
  offset : int;
  returned : int;
  total : int;
  next_offset : int option;
}

type board_thread_meta = {
  post_id : string;
  post_extras : board_post_extras option;
  comment_page : board_comment_page option;
  comment_audiences : (string * string) list;
}

val decode_board_feed_meta : Yojson.Safe.t -> (board_feed_meta, string) result
(** Decodes feed pagination and post-extras metadata from a GraphQL
    [Query.boardPosts] response. *)

val decode_board_thread_meta : Yojson.Safe.t -> (board_thread_meta, string) result
(** Decodes thread post-extras, comment pagination, and comment audiences from
    a GraphQL [Query.boardPost] response. *)

type board_hearth_entry = {
  name : string;
  count : int;
}

val decode_board_hearths : Yojson.Safe.t -> (board_hearth_entry list, string) result

val encode_board_create :
  title:string ->
  body:string ->
  ?hearth:string ->
  ?attachment_ids:string list ->
  unit ->
  Yojson.Safe.t

val encode_board_comment :
  post_id:string -> content:string -> ?parent_id:string -> unit -> Yojson.Safe.t

val encode_board_vote :
  post_id:string -> direction:[ `Up | `Down ] -> Yojson.Safe.t

val encode_board_comment_vote :
  comment_id:string -> direction:[ `Up | `Down ] -> Yojson.Safe.t

val encode_board_pin : post_id:string -> pinned:bool -> Yojson.Safe.t
val encode_board_delete : post_id:string -> Yojson.Safe.t

(** {1 Wiki ([/api/v1/wiki*])} *)

type wiki_source =
  | Source_direct_experience
  | Source_research
  | Source_experiment
  | Source_observation

type wiki_frontmatter = {
  title : string;
  summary : string;
  source : wiki_source;
  author : string;
  created : string;
  updated : string;
  revision : int;
  tags : string list;
}

(** The link shapes the wiki does not follow, one per server
    [unsupported:<shape>] kind. *)
type wiki_unsupported_link =
  | Unsupported_anchor
  | Unsupported_scheme
  | Unsupported_path
  | Unsupported_not_markdown
  | Unsupported_wikilink

(** Where a page link points, one case per server [kind]. An unsupported link
    keeps only its shape: the server's target for it is the link's [raw]
    text, which is blank for [[x]()] and [[x](<>)]. *)
type wiki_link_target =
  | Link_page of { slug : string; exists : bool }
  | Link_own_file of string
  | Link_external of string
  | Link_invalid_name of string
  | Link_unsupported of wiki_unsupported_link

type wiki_outgoing_link = {
  text : string;
  target : wiki_link_target;
  raw : string;
  line : int;
}

type wiki_media =
  | Media_ready of { path : string }
  | Media_missing
  | Media_unavailable

type wiki_embed_target =
  | Embed_media of { sha256 : string; media : wiki_media }
      (** [exists] is [None] when the server could not read the attachment
          metadata. *)
  | Embed_wiki of { slug : string; exists : bool }
  | Embed_artifact of { id : string; exists : bool option }
      (** [exists] is [None] when the server could not read the artifact
          store. *)
  | Embed_invalid  (** A known scheme with a target that does not parse. *)
  | Embed_unsupported  (** A scheme the wiki does not know. *)

type wiki_embed_syntax =
  | Embed_obsidian  (** [![[scheme:target|label]]] *)
  | Embed_markdown_media  (** [![label](/api/v1/media/<sha256>)] *)

type wiki_embed = {
  target : wiki_embed_target;
  label : string option;
  syntax : wiki_embed_syntax;
  raw : string;
      (** What the server found outside code: the whole embed as written for
          [Embed_obsidian], only the URL for [Embed_markdown_media]. *)
}

type wiki_lint_kind =
  | Broken_link
  | Unsupported_link
  | Broken_media_embed
  | Broken_wiki_embed
  | Broken_artifact_embed
  | Invalid_embed
  | Unsupported_embed
  | Orphan_page
  | Orphan_unconfirmed
  | Missing_sources
  | Hearsay_only
  | Unreadable_page
  | Revision_log_gap
  | Revision_log_hole

val wiki_lint_kind_is_informational : wiki_lint_kind -> bool
(** [true] for diagnostics reported without a confirmed defect: links the lint
    does not follow and pages whose orphan status is not confirmed. *)

type wiki_lint_finding = {
  kind : wiki_lint_kind;
  subject : string;
  page : string option;
  file : string option;
  line : int option;
  target : string option;
  form : string option;
  reason : string option;
  log_revision : int option;
  page_revision : int option;
  missing_revision : int option;
}

type wiki_duplicate_candidate = {
  page_a : string;
  title_a : string;
  page_b : string;
  title_b : string;
  reason : string;
}

type wiki_page_summary = {
  slug : string;
  file : string;
  title : string;
  summary : string;
  source : wiki_source;
  author : string;
  created : string;
  updated : string;
  revision : int;
  tags : string list;
  backlink_count : int;
  outgoing_link_count : int;
  sources_count : int;
  hearsay_count : int;
  sha256 : string;
}

type wiki_lint_counts = {
  broken_link : int;
  unsupported_link : int;
  broken_media_embed : int;
  broken_wiki_embed : int;
  broken_artifact_embed : int;
  invalid_embed : int;
  unsupported_embed : int;
  orphan : int;
  orphan_unconfirmed : int;
  missing_sources : int;
  hearsay_only : int;
  unreadable_page : int;
  revision_log_gap : int;
  revision_log_hole : int;
  duplicate_title_candidates : int;
}

(** The header's lint numbers. [broken] is what a reader cannot follow: a
    link or an embed to nothing, and a page that does not read. [other] is
    every other confirmed finding. [informational] counts links the lint does
    not follow and unconfirmed orphans; duplicate-title candidates stay in
    [duplicates] and are informational in the header decision. *)
type wiki_lint_tally = {
  duplicates : int;
  orphans : int;
  broken : int;
  other : int;
  informational : int;
}

val wiki_lint_tally : wiki_lint_counts -> wiki_lint_tally

type wiki_index_lint = {
  counts : wiki_lint_counts;
  orphans : string list;
  duplicate_title_candidates : wiki_duplicate_candidate list;
}

type wiki_index = {
  pages_total : int;
  pages : wiki_page_summary list;
  lint : wiki_index_lint;
}

type wiki_page_detail = {
  page : string;
  slug : string;
  file : string;
  frontmatter : wiki_frontmatter;
  sha256 : string;
  body_markdown : string;
  outgoing_links : wiki_outgoing_link list;
  embeds : wiki_embed list;
  backlinks : string list;
  lint_findings : wiki_lint_finding list;
}

type wiki_log_entry = {
  idx : int;
  written_at_unix : float;
  action : string;
  revision : int;
  page : string;
  author : string option;
  note : string option;
}

type wiki_log_response = {
  total_lines : int;
  entries : wiki_log_entry list;
  unknown_action : int;
  unreadable_line : int;
  limit : int;
}

type wiki_search_snippet = {
  line : int;
  text : string;
}

type wiki_search_tier =
  | Tier_whole_query
  | Tier_every_term

type wiki_search_result = {
  slug : string;
  title : string;
  summary : string;
  source : wiki_source;
  updated : string;
  revision : int;
  tags : string list;
  score : float;
  match_tier : wiki_search_tier;
  snippets : wiki_search_snippet list;
}

type wiki_search_response = {
  query : string;
  limit : int;
  results : wiki_search_result list;
}

type wiki_lint_report = {
  pages_total : int;
  pages_unreadable : int;
  findings : wiki_lint_finding list;
  counts : wiki_lint_counts;
  duplicate_title_candidates : wiki_duplicate_candidate list;
  log_hole_suppressed : bool;
  log_unknown_action : int;
  log_unreadable_line : int;
}

type wiki_put_request = {
  expected_revision : int option;
  expected_sha256 : string option;
  title : string;
  summary : string;
  source : wiki_source;
  tags : string list;
  body : string;
  note : string;
}

val wiki_source_to_string : wiki_source -> string

val decode_wiki_index : Yojson.Safe.t -> (wiki_index, string) result
val decode_wiki_page_detail : Yojson.Safe.t -> (wiki_page_detail, string) result
val decode_wiki_log : Yojson.Safe.t -> (wiki_log_response, string) result
val decode_wiki_search : Yojson.Safe.t -> (wiki_search_response, string) result
val decode_wiki_lint : Yojson.Safe.t -> (wiki_lint_report, string) result
val encode_wiki_put_request : wiki_put_request -> Yojson.Safe.t

type wiki_put_action =
  | Wiki_page_created
  | Wiki_page_updated

type wiki_put_result = {
  action : wiki_put_action;
  revision : int;
  warnings : string list;
      (** Journal or index writes that failed after the page was saved. *)
}

val decode_wiki_put_result : Yojson.Safe.t -> (wiki_put_result, string) result
(** Decode the [PUT /api/v1/wiki/:slug] answer. It names the revision written
    but carries no rendered page, so the page is read again with
    [Query.wikiPage]. *)

(** {1 Artifacts} *)

type artifact_format = [ `Html | `Markdown ]

(** The content-addressed body of an artifact's latest revision. *)
type artifact_body = {
  sha256 : string;
  bytes : int;
  mime : string;
}

(** One [GET /api/v1/published-artifacts] row: the latest revision of a
    published artifact. [id] is the stable [artifact-<32hex>] key; [body]
    changes with every revision. *)
type artifact_entry = {
  id : string;
  revision : int;
  title : string;
  summary : string;
  author : string;
  created_at_unix : float;
  body : artifact_body;
}

val artifact_format_of_entry : artifact_entry -> artifact_format
(** Infer [`Html] vs [`Markdown] from [a.body.mime]. *)

type artifact_revision_summary = {
  revision : int;
  title : string;
  summary : string;
  format : artifact_format;
  author : string;
  created_at_unix : float option;
  sha256 : string;
  bytes : int;
  mime_type : string;
  preview : string option;
  task_id : string option;
  goal_id : string option;
}

type artifact_sharing = { shared : bool; version : int }

type published_artifact_detail = {
  artifact : artifact_entry;
  content : string;
  revisions : artifact_revision_summary list;
  sharing : artifact_sharing option;
}

val artifact_extension : artifact_format -> string
type 'a artifact_read = Artifact_loaded of 'a | Artifact_store_unavailable of string

(** Keep a temporary store outage distinct from an invalid response so the
    next visit can retry the read. *)
val decode_artifacts_list_read :
  Yojson.Safe.t -> (artifact_entry list artifact_read, string) result
val decode_published_artifact_detail_read :
  Yojson.Safe.t -> (published_artifact_detail artifact_read, string) result

val decode_artifacts_list : Yojson.Safe.t -> (artifact_entry list, string) result
(** Decode a GraphQL [Query.publishedArtifacts] response via
    {!Planning_graphql_normalize} and {!Published_artifacts_graphql_j}. *)
val decode_published_artifact_detail :
  Yojson.Safe.t -> (published_artifact_detail, string) result
(** Decode a GraphQL [Query.publishedArtifact] response via
    {!Planning_graphql_normalize} and {!Published_artifact_graphql_j}. *)

type artifact_check = {
  id : string;
  revision : int;
  body_sha256 : string;
  checked : bool;
  change_id : string;
  changed_by : string;
  changed_at : string;
}

type artifact_share_result = {
  id : string;
  shared : bool;
  version : int;
  outcome : [ `Applied | `Conflict ];
}

val decode_artifact_checks : Yojson.Safe.t -> (artifact_check list, string) result
val decode_artifact_check_reply : Yojson.Safe.t -> (artifact_check, string) result

val encode_artifact_check_request :
  ?expected_workspace:(string * string) ->
  id:string ->
  revision:int ->
  body_sha256:string ->
  checked:bool ->
  expected_change_id:string option ->
  unit ->
  Yojson.Safe.t

val encode_artifact_share_request :
  expected_workspace:(string * string) ->
  id:string ->
  shared:bool ->
  operation_id:string ->
  expected_version:int ->
  expected_artifact_revision:int ->
  expected_artifact_sha256:string ->
  Yojson.Safe.t

val decode_artifact_share_response :
  Yojson.Safe.t -> (artifact_share_result, string) result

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

type memory_scope =
  | Scope_world
  | Scope_keeper of string

type memory_diff_range = {
  window : string option;
  end_total : int option;
  (** A verified count at this range's end. Absent on older servers
      or when the source cannot establish the entire series. *)
  from_rev : int option;
  to_rev : int option;
  from_unix : float option;
  to_unix : float option;
}

type retrieval_heat_summary = {
  hot : int;
  warm : int;
  cold : int;
  never_retrieved : int;
  total_events : int;
  unreadable_event_lines : int;
}

type memory_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never_retrieved

type fact_retrieval = {
  retrieval_count : int;
  last_retrieved_at_unix : float option;
  heat : memory_heat;
}

type modification_relation =
  | Revision
  | Program_revision
  | Program_absorption

type memory_revision_tick = {
  rev : int;
  at_unix : float;
  source : string;
  added : int;
  removed : int;
  invalidated : int;
}

type memory_fact_entry = {
  event_order : int option;
  added_at_rev : int option;
  memory_id : string;
  category : string;
  origin : string;
  text : string;
  first_seen_unix : float;
  last_seen_unix : float option;
  retrieval : fact_retrieval option;
  (** [None] means the retrieval source could not be fully observed. *)
}

type successor_body_source = Same_commit | Held_before | Current_snapshot | Archived_fact

type memory_updated_fact = {
  event_order : int option;
  relation : modification_relation;
  at_rev : int option;
  at_unix : float option;
  before : memory_fact_entry;
  after : memory_fact_entry;
  after_source : successor_body_source option;
}

type memory_retracted_fact = {
  event_order : int option;
  memory_id : string;
  category : string;
  text : string;
  removed_at_rev : int option;
  at_unix : float option;
  removed_by : string option;
  drop_reason : string option;
}

type memory_invalidated_fact = {
  event_order : int option;
  memory_id : string;
  text : string;
  at_rev : int option;
  at_unix : float option;
  missing_premise_ids : string list;
}

type history_limit = Live_rows | Live_bytes | Archive_rows | Archive_bytes | Result_rows | Result_bytes

type folded_history =
  { through_seq : int; min_revision : int; max_revision : int; min_at : float; max_at : float }

type keeper_history_coverage =
  | Complete_history
  | Complete_with_retention of folded_history
  | Partial_history of
      { missing_sequences : (int * int) list
      ; unsequenced_in_window : int
      ; unplaced_in_revision_range : int
      ; folded_detail : folded_history option
      ; retention_applies : bool
      ; input_limited : bool
      ; output_limited : bool
      ; limit_causes : history_limit list
      ; conflicting_sequences : int
      ; unreadable_lines : int
      ; unresolved_successors : int
      ; snapshot_ahead : bool
      ; snapshot_behind : bool
      }

type keeper_diff_counts = {
  total_facts_now : int;
  added : int;
  updated : int;
  retracted : int;
  invalidated : int;
  journal_failures_in_window : int;
  journal_quarantines_in_window : int;
  undecodable_journal_lines : int;
  (** Historical count across the live commit log and the cold archive, including
      unresolved conflicting sequences. *)
  history_coverage : keeper_history_coverage option;
}

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of {
      state : writer_state;
      available_act_tokens : string list;
      snapshot_file : snapshot_file_status option;
    }

type world_diff_counts = {
  total_claims_now : int;
  added : int;
  updated : int;
  retracted : int;
  incomplete_batches : int;
  aborted_batches : int;
}

type world_change_history = {
  edge_changes : int;
  index_updates : int;
  digest_commits : int;
  missing_evidence : int;
  retained_from_seq : int option;
}

type world_revision_op =
  | World_op_added
  | World_op_retracted
  | World_op_other of string

val classify_world_revision_op : string -> world_revision_op

type world_revision_tick = {
  rev : int;
  batch_id : string;
  fact_id : string;
  recorded_at : string;
  op : string;
}

type world_change_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  batch_id : string;
  fact_id : string;
  summary : string;
  recorded_at : string;
  claim_text : string option;
  payload : Yojson.Safe.t;
}

type world_updated_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  fact_id : string;
  summary : string;
  recorded_at : string;
  before_text : string option;
  claim_text : string option;
  before : Yojson.Safe.t;
  after : Yojson.Safe.t;
}

type memory_diff_body =
  | Keeper_diff of {
      counts : keeper_diff_counts;
      revisions : memory_revision_tick list;
      added : memory_fact_entry list;
      updated : memory_updated_fact list;
      retracted : memory_retracted_fact list;
      invalidated : memory_invalidated_fact list;
      writer_status : keeper_writer_status option;
    }
  | World_diff of {
      counts : world_diff_counts;
      history : world_change_history option;
      unparseable_timestamps : int;
      revisions : world_revision_tick list;
      added : world_change_entry list;
      updated : world_updated_entry list;
      retracted : world_change_entry list;
    }

type memory_diff = {
  scope : memory_scope;
  range : memory_diff_range;
  retrieval_heat : retrieval_heat_summary option;
  (** [None] means the aggregate inputs were incomplete. *)
  body : memory_diff_body;
}

type memory_act_answer =
  | Memory_act_done of writer_state
  | Memory_act_refused of { code : string; detail : string option }
  | Memory_act_invalid of string
  | Memory_act_no_writer

val decode_world_memory : Yojson.Safe.t -> (world_memory, string) result
val decode_memory_diff : Yojson.Safe.t -> (memory_diff, string) result
val encode_memory_act_request : memory_recovery_act -> Yojson.Safe.t
val decode_memory_act_answer :
  status_code:int -> Yojson.Safe.t -> (memory_act_answer, string) result

(** {1 Per-Keeper Memory OS Internals ([/api/v1/keepers/:name/memory-os-internals])} *)

val keeper_memory_os_internals_path : keeper:string -> string
val keeper_memory_facts_path : keeper:string -> string
val keeper_memory_activity_path : keeper:string -> ?limit:int -> unit -> string
val keeper_memory_health_path : ?keeper:string -> unit -> string
val workspace_memory_ledger_path : string
val workspace_memory_context_path : string
val keeper_memory_journal_path :
  keeper:string -> ?limit:int -> ?activity:bool -> unit -> string

type compaction_internals = {
  present : bool;
  epoch_count : int;
  archived_turns_count : int;
  anchor_bytes : int;
  latest_epoch_id : int option;
  covers_through_turn : string option;
  archived_epochs_through : int option;
  observations_count : int option;
  read_error : string option;
}

type canonical_turns_internals = {
  present : bool;
  turn_count : int;
  latest_turn_id : string option;
  latest_runtime_kind : string option;
  latest_runtime_id : string option;
  compaction_watermark_seq : int option;
  compaction_watermark_epoch : int option;
  history_resets_count : int;
  latest_reset_at_unix : float option;
  read_error : string option;
}

type memory_digest_internals = {
  present : bool;
  revision : int option;
  digest_sha256 : string option;
  bytes : int;
  fact_count : int;
  derived_count : int;
}

type librarian_molt_internals = {
  writer_kind : string;
  writer_state : string option;
  pending_molt_kind : string option;
  pending_molt_categories : string list;
  available_act_tokens : string list;
}

type memory_os_internals = {
  keeper : string;
  compaction : compaction_internals;
  canonical_turns : canonical_turns_internals;
  memory_digest : memory_digest_internals;
  librarian_molt : librarian_molt_internals;
}

val decode_memory_os_internals :
  Yojson.Safe.t -> (memory_os_internals, string) result

(** {1 Per-Keeper Memory Facts ([/api/v1/keepers/:name/memory-facts])} *)

type memory_fact_category =
  | Cat_code_change
  | Cat_fact
  | Cat_preference
  | Cat_blocker
  | Cat_goal
  | Cat_constraint
  | Cat_validated_approach
  | Cat_lesson
  | Cat_custom of string

type memory_fact_origin =
  | Origin_authored
  | Origin_injected

type memory_board_ref = {
  post_id : string;
  comment_id : string option;
}

type memory_derivation_ref = {
  rule_id : string;
  premise_ids : string list;
}

type memory_fact_basis =
  | Basis_observed
  | Basis_observed_board of memory_board_ref
  | Basis_derived of memory_derivation_ref list

type memory_retrieval_state =
  | Never_retrieved
  | Retrieved of {
      count : int;
      distinct_days : int;
      last_at_unix : float;
    }

type memory_search_turn = {
  search_turn_ref : Ids.Turn_ref.t;
  search_recorded_at : float;
  search_count : int;
}

type memory_search_history = Search_available | Search_partial | Search_absent | Search_unavailable

type memory_fact_events = {
  search_turns : memory_search_turn list;
  retrieval : memory_retrieval_state;
  retracted_count : int;
  revised_from : string list;
}

type keeper_ordinary_fact = {
  memory_id : string;
  claim : string;
  category : memory_fact_category;
  origin : memory_fact_origin;
  basis : memory_fact_basis;
  first_seen_unix : float;
  last_seen_unix : float;
  merged_from : string list;
  events : memory_fact_events;
}

type keeper_support_invalidation = {
  memory_id : string;
  claim : string;
  basis : memory_fact_basis;
  missing_premise_ids : string list;
}

type keeper_ordinary_memory = {
  revision : int;
  snapshot_sha256 : string;
  updated_at_unix : float;
  facts : keeper_ordinary_fact list;
  support_invalidations : keeper_support_invalidation list;
}

type keeper_source_fact = {
  claim : string;
  first_seen_unix : float;
  path : string;
  sha256 : string;
}

type source_invalidation_reason =
  | Source_changed
  | Source_unavailable

type keeper_source_invalidation = {
  source_path : string;
  invalidated_at_unix : float;
  reason : source_invalidation_reason;
}

type keeper_source_memory = {
  revision : int;
  updated_at_unix : float;
  facts : keeper_source_fact list;
  invalidations : keeper_source_invalidation list;
}

type 'a memory_store_state =
  | Memory_store_read_error of string
  | Memory_store_absent
  | Memory_store_present of 'a

type keeper_memory_facts = {
  keeper : string;
  ordinary : keeper_ordinary_memory memory_store_state;
  source_bound : keeper_source_memory memory_store_state;
  search_history : memory_search_history option;
  events_unreadable_lines : int;
  events_read_error : string option;
}

val memory_fact_category_to_string : memory_fact_category -> string
val memory_fact_origin_to_string : memory_fact_origin -> string
val source_invalidation_reason_to_string : source_invalidation_reason -> string

val decode_keeper_memory_facts :
  Yojson.Safe.t -> (keeper_memory_facts, string) result

(** {1 Per-Keeper Memory Evolution / Activity ([/api/v1/keepers/:name/memory-journal?activity=1&limit=50])} *)

type memory_activity_kind =
  | Activity_created
  | Activity_reobserved
  | Activity_revised
  | Activity_absorbed
  | Activity_retracted
  | Activity_removed
  | Activity_invalidated
  | Activity_relation_unavailable

type memory_activity_fact = {
  memory_id : string;
  claim : string option;
}

type memory_activity_event = {
  identity : string;
  recorded_at_unix : float;
  revision : int;
  kind : memory_activity_kind;
  before : memory_activity_fact list;
  after : memory_activity_fact list;
  reason : string option;
}

type keeper_memory_activity = {
  keeper : string;
  limit : int;
  journal_lines : int;
  undecodable_lines : int;
  events : memory_activity_event list;
  notes : string list;
}

val equal_memory_activity_kind :
  memory_activity_kind -> memory_activity_kind -> bool
val memory_activity_kind_to_string : memory_activity_kind -> string

val decode_keeper_memory_activity :
  Yojson.Safe.t -> (keeper_memory_activity, string) result

(** {1 Fleet Keeper Memory Health ([/api/v1/dashboard/keeper-memory-health])} *)

type memory_health_alert_severity =
  | Alert_warn
  | Alert_error

type memory_health_alert = {
  code : string;
  severity : memory_health_alert_severity;
  target : string;
  label : string;
  message : string;
}

type keeper_memory_health_row = {
  keeper_id : string;
  revision : int;
  updated_at_unix : float option;
  facts : int;
  observed_facts : int;
  derived_facts : int;
  support_invalidations : int;
  snapshot_bytes : int;
  added : int;
  removed : int;
  snapshot_present : bool;
  age_bins : int array option;
  facts_by_hour : (float * int) list;
  librarian_failures : int;
  vision_ingest_errors : int;
  read_error : string option;
  source_revision : int;
  source_facts : int;
  source_invalidations : int;
  source_snapshot_bytes : int;
  source_snapshot_present : bool;
  source_read_error : string option;
  alerts : memory_health_alert list;
}

type keeper_memory_health_fleet = {
  schema : string;
  generated_at_unix : float;
  keepers : keeper_memory_health_row list;
}

val memory_health_alert_severity_to_string :
  memory_health_alert_severity -> string

val memory_health_fleet_totals :
  keeper_memory_health_fleet -> int * int * int * int * int
(** Returns [(total_facts, total_invalidations, total_alerts, warn_alerts, error_alerts)]. *)

val decode_keeper_memory_health_fleet :
  Yojson.Safe.t -> (keeper_memory_health_fleet, string) result

val decode_keeper_memory_health_single :
  Yojson.Safe.t -> (keeper_memory_health_row option, string) result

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

type memory_journal_entry = {
  structural_id : string;
  ok : bool;
  outcome : string option;
  recorded_at : float option;
  revision : int option;
  source_kind : string option;
  added : int;
  removed : int;
  retained : int;
  invalidated : int;
  error : string option;
}

type journal_activity_event = {
  identity : string;
  recorded_at : float;
  revision : int;
  kind : string;
  before_claims : string list;
  after_claims : string list;
  reason : string option;
}

type keeper_memory_journal = {
  keeper : string;
  returned : int;
  undecodable_lines : int;
  entries : memory_journal_entry list;
  activity_events : journal_activity_event list;
  activity_notes : string list;
}

val decode_workspace_memory_ledger :
  Yojson.Safe.t -> (workspace_memory_ledger, string) result
val decode_workspace_memory_context :
  Yojson.Safe.t -> (workspace_memory_context, string) result
val decode_keeper_memory_journal :
  Yojson.Safe.t -> (keeper_memory_journal, string) result

type board_sort =
  | Sort_recent
  | Sort_hot
  | Sort_trending
  | Sort_updated
  | Sort_discussed

val all_board_sorts : board_sort list
val board_sort_of_string : string -> board_sort option
val board_sort_to_string : board_sort -> string
val equal_board_sort : board_sort -> board_sort -> bool
val next_board_sort : board_sort -> board_sort
