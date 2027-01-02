open Masc_tui_core
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)

type tool_result_fetch_params = {
  offset : int;
  max_bytes : int;
  source_id : string option;
}

type tool_result_page_error =
  | Page_continuation_failed of { reason : string; retryable : bool }
  | Page_source_changed of string

let tool_result_page_size = 16384
let max_tool_result_cache = 32

let is_binary_encoding enc =
  String.equal (String.lowercase_ascii (String.trim enc)) "base64"

type trace_section =
  | Trace_context
  | Trace_tool_calls
  | Trace_metrics_logs
  | Trace_runtime
  | Trace_causal

type context_subtab =
  | Ctx_composition
  | Ctx_flow
  | Ctx_exact_input
  | Ctx_input_map
  | Ctx_response
  | Ctx_prompt_blocks

type prompt_blocks_mode =
  | Prompt_mode_block_text
  | Prompt_mode_block_diff
  | Prompt_mode_system_prompt
  | Prompt_mode_assembled

type prompt_diff_line_tone =
  | Diff_tone_header
  | Diff_tone_hunk
  | Diff_tone_added
  | Diff_tone_removed
  | Diff_tone_context
  | Diff_tone_meta

type logs_subview =
  | Logs_metrics
  | Logs_sandbox

type github_login_session = {
  running : bool;
  device_url : External_url.t option;
  device_code : string option;
  output_lines : string list;
  error : string option;
}

let empty_github_login =
  {
    running = false;
    device_url = None;
    device_code = None;
    output_lines = [];
    error = None;
  }

type operator_note_writes =
  | No_note_writes
  | One_note_write
  | Overlapping_note_writes of int

type note_write_settlement = Isolated_note_write | Await_note_writes | Reread_note

type oauth_reads = {
  window_end_ns : int64 option;
  retry_at_ns : int64 option;
  failed_reads : int;
}

type oauth_pending_login = {
  login : Wire_keeper_oauth.oauth_login_result;
  reads : oauth_reads;
}

(** A row of the identity tab, by what it names. Rows come and go as
    accounts are attached and detached, so a selection kept by position would
    slide onto another row. *)
type identity_row =
  | Identity_row_service of string
  | Identity_row_account of { provider : string; account : string }
  | Identity_row_github

type prompt_read =
  | Prompt_index
  | Prompt_detail of string
  | Prompt_comparison of string * string

type keeper_state = {
  trace_section : trace_section;
  runtime_trace_scroll_offset : int;
  causal_waterfall : (string * Wire_causal_waterfall.waterfall) Observed.t;
  causal_waterfall_generation : int;
  causal_waterfall_auth_denied : bool;
  causal_waterfall_scroll_offset : int;
  pinned_causal_turn_ref : string option;
  turn_records : Wire_turn_records.turn_records_page Observed.t;
  selected_turn_idx : int;
  subtab : context_subtab;
  provider_input : (string * Wire_turn_records.provider_input_manifest) Observed.t;
  provider_input_auth_denied : bool;
  absent_provider_input_ref : string option;
  selected_part_idx : int;
  part_content :
    (string * int * Wire_turn_records.provider_input_part_content) Observed.t;
  cache_outcome : (string * Keeper_cache_outcome_reading.reading) Observed.t;
  absent_cache_outcome_ref : string option;
  next_request : Wire_turn_forecast.next_request_forecast Observed.t;
  next_request_absent : bool;
  prompt_index_generation : int;
  prompt_detail_generation : int;
  prompt_diff_generation : int;
  prompt_captures : Wire_prompt_capture.prompt_capture_index Observed.t;
  prompt_captures_absent : bool;
  prompt_capture_auth_denied : bool;
  prompt_capture : (string * Wire_prompt_capture.prompt_capture) Observed.t;
  absent_prompt_capture_ref : string option;
  compare_turn_ref : string option;
  prompt_diff :
    (string * string * Wire_prompt_capture.prompt_diff) Observed.t;
  absent_prompt_diff_pair : (string * string) option;
  prompt_blocks_mode : prompt_blocks_mode;
  selected_block_idx : int;
  turn_transcript : (string * Wire_turn_records.turn_transcript) Observed.t;
  absent_transcript_ref : string option;
  call_evidence : (string * Wire_keeper_tool_calls.tool_call_entry list) Observed.t;
  call_evidence_auth_denied : bool;
  absent_call_evidence_ref : string option;
  turn_flow : (string * Wire_turn_records.turn_flow) Observed.t;
  absent_turn_flow_ref : string option;
  flow_generation : int;
  flow_cursor : string option;
  newer_flow_pages : (string option * (string * Wire_turn_records.turn_flow) Observed.t) list;
  checkpoints : Wire_keeper_checkpoints.keeper_checkpoints_inventory Observed.t;
  checkpoints_auth_denied : bool;
  checkpoints_absent : bool;
  last_purge_preview : Wire_keeper_checkpoints.checkpoint_purge_result option;
  operator_note : Wire_keeper_control.keeper_operator_note Observed.t;
  operator_note_absent : bool;
  operator_note_read_after : Clock.Mono.t;
  operator_note_writes : operator_note_writes;
  scroll_offset : int;
  tool_stats : Wire_keeper_tool_calls.keeper_tool_stats Observed.t;
  tool_stats_absent : bool;
  tool_calls : Wire_keeper_tool_calls.keeper_tool_calls_page Observed.t;
  tool_calls_auth_denied : bool;
  tool_calls_absent : bool;
  selected_call_idx : int;
  call_scroll_offset : int;
  call_detail_scroll_offset : int;
  tool_result : (string * Wire_keeper_tool_calls.tool_result_response) Observed.t;
  tool_results : Wire_keeper_tool_calls.tool_result_response Observed.t String_map.t;
  tool_result_cache_order : string list;
  tool_result_inflight : String_set.t;
  tool_result_page_errors : tool_result_page_error String_map.t;
  tool_result_auth_denied : bool;
  metrics : Wire_keeper_metrics.keeper_metrics_snapshot Observed.t;
  sandbox_logs : Wire_keeper_metrics.keeper_sandbox_logs Observed.t;
  logs_subview : logs_subview;
  logs_scroll_offset : int;
  oauth_attached : Wire_keeper_oauth.oauth_attached_tools_snapshot Observed.t;
  oauth_auth_denied : bool;
  oauth_pending_login : oauth_pending_login option;
  oauth_attempt_status : Wire_keeper_oauth.oauth_attempt_status option;
  github_identity : Wire_keeper_oauth.github_identity_observation Observed.t;
  github_auth_denied : bool;
  github_login : github_login_session;
  identity_selected : identity_row option;  (** [None]: the first row. *)
  identity_scroll_offset : int;
}

type t = {
  by_keeper : keeper_state String_map.t;
  oauth_providers : Wire_keeper_oauth.oauth_providers_snapshot Observed.t;
}

let empty_keeper_state =
  {
    trace_section = Trace_context;
    runtime_trace_scroll_offset = 0;
    causal_waterfall = Observed.unreported;
    causal_waterfall_generation = 0;
    causal_waterfall_auth_denied = false;
    causal_waterfall_scroll_offset = 0;
    pinned_causal_turn_ref = None;
    turn_records = Observed.unreported;
    selected_turn_idx = 0;
    subtab = Ctx_composition;
    provider_input = Observed.unreported;
    provider_input_auth_denied = false;
    absent_provider_input_ref = None;
    selected_part_idx = 0;
    part_content = Observed.unreported;
    cache_outcome = Observed.unreported;
    absent_cache_outcome_ref = None;
    next_request = Observed.unreported;
    next_request_absent = false;
    prompt_index_generation = 0;
    prompt_detail_generation = 0;
    prompt_diff_generation = 0;
    prompt_captures = Observed.unreported;
    prompt_captures_absent = false;
    prompt_capture_auth_denied = false;
    prompt_capture = Observed.unreported;
    absent_prompt_capture_ref = None;
    compare_turn_ref = None;
    prompt_diff = Observed.unreported;
    absent_prompt_diff_pair = None;
    prompt_blocks_mode = Prompt_mode_block_text;
    selected_block_idx = 0;
    turn_transcript = Observed.unreported;
    absent_transcript_ref = None;
    call_evidence = Observed.unreported;
    call_evidence_auth_denied = false;
    absent_call_evidence_ref = None;
    turn_flow = Observed.unreported;
    flow_generation = 0;
    flow_cursor = None;
    newer_flow_pages = [];
    absent_turn_flow_ref = None;
    checkpoints = Observed.unreported;
    checkpoints_auth_denied = false;
    checkpoints_absent = false;
    last_purge_preview = None;
    operator_note = Observed.unreported;
    operator_note_absent = false;
    operator_note_read_after = Clock.Mono.zero;
    operator_note_writes = No_note_writes;
    scroll_offset = 0;
    tool_stats = Observed.unreported;
    tool_stats_absent = false;
    tool_calls = Observed.unreported;
    tool_calls_auth_denied = false;
    tool_calls_absent = false;
    selected_call_idx = 0;
    call_scroll_offset = 0;
    call_detail_scroll_offset = 0;
    tool_result = Observed.unreported;
    tool_results = String_map.empty;
    tool_result_cache_order = [];
    tool_result_inflight = String_set.empty;
    tool_result_page_errors = String_map.empty;
    tool_result_auth_denied = false;
    metrics = Observed.unreported;
    sandbox_logs = Observed.unreported;
    logs_subview = Logs_metrics;
    logs_scroll_offset = 0;
    oauth_attached = Observed.unreported;
    oauth_auth_denied = false;
    oauth_pending_login = None;
    oauth_attempt_status = None;
    github_identity = Observed.unreported;
    github_auth_denied = false;
    github_login = empty_github_login;
    identity_selected = None;
    identity_scroll_offset = 0;
  }

let empty =
  { by_keeper = String_map.empty; oauth_providers = Observed.unreported }

let get_keeper ~keeper t =
  match String_map.find_opt keeper t.by_keeper with
  | Some ks -> ks
  | None -> empty_keeper_state

let update_keeper ~keeper f t =
  let cur = get_keeper ~keeper t in
  { t with by_keeper = String_map.add keeper (f cur) t.by_keeper }

(* A failure answer. It replaces a value as before (see
   [Observed.without_value]); a notice during the read makes it retryable.
   The [mark_*_denied] verdicts that set an [*_auth_denied] flag stay direct
   writes: the flag stops the planner whatever the slot says. A denied
   provider input part sets no flag, so it settles. *)
let settle_failed ~reason ~retryable ~at slot =
  Observed.settle
    (Observed.answer_failed (Observed.failure ~reason ~retryable ~at))
    (Observed.without_value slot)

let trace_section_rank = function
  | Trace_context -> 0
  | Trace_tool_calls -> 1
  | Trace_metrics_logs -> 2
  | Trace_runtime -> 3
  | Trace_causal -> 4

let equal_trace_section a b =
  Int.equal (trace_section_rank a) (trace_section_rank b)

let all_trace_sections =
  [
    Trace_context;
    Trace_tool_calls;
    Trace_metrics_logs;
    Trace_runtime;
    Trace_causal;
  ]

let trace_section_label = function
  | Trace_context -> Say.make ~ko:"컨텍스트 · 턴" ~en:"Context"
  | Trace_tool_calls -> Say.make ~ko:"도구 호출" ~en:"Tools"
  | Trace_metrics_logs -> Say.make ~ko:"로그 · 지표" ~en:"Logs"
  | Trace_runtime -> Say.make ~ko:"런타임" ~en:"Runtime"
  | Trace_causal -> Say.make ~ko:"인과 트리" ~en:"Causal Tree"

let next_trace_section = function
  | Trace_context -> Trace_tool_calls
  | Trace_tool_calls -> Trace_metrics_logs
  | Trace_metrics_logs -> Trace_runtime
  | Trace_runtime -> Trace_causal
  | Trace_causal -> Trace_context

let prev_trace_section = function
  | Trace_context -> Trace_causal
  | Trace_tool_calls -> Trace_context
  | Trace_metrics_logs -> Trace_tool_calls
  | Trace_runtime -> Trace_metrics_logs
  | Trace_causal -> Trace_runtime

let reset_flow_pages ks =
  { ks with flow_generation = ks.flow_generation + 1; flow_cursor = None;
            newer_flow_pages = []; turn_flow = Observed.unreported; absent_turn_flow_ref = None }

let set_trace_section ~keeper trace_section t =
  update_keeper ~keeper
    (fun ks ->
      if equal_trace_section ks.trace_section trace_section then ks
      else
        {
          (reset_flow_pages ks) with
          trace_section;
          runtime_trace_scroll_offset = 0;
          causal_waterfall_scroll_offset = 0;
        })
    t

let cycle_trace_section ~keeper ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let trace_section =
        if delta < 0 then prev_trace_section ks.trace_section
        else next_trace_section ks.trace_section
      in
      {
        (reset_flow_pages ks) with
        trace_section;
        runtime_trace_scroll_offset = 0;
        causal_waterfall_scroll_offset = 0;
      })
    t

let move_runtime_trace_scroll ~keeper ?(max_scroll = 0) ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let runtime_trace_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
          (ks.runtime_trace_scroll_offset + delta)
      in
      { ks with runtime_trace_scroll_offset })
    t

let move_causal_waterfall_scroll ~keeper ?(max_scroll = 0) ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let causal_waterfall_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
          (ks.causal_waterfall_scroll_offset + delta)
      in
      { ks with causal_waterfall_scroll_offset })
    t

let subtab_rank = function
  | Ctx_composition -> 0
  | Ctx_flow -> 1
  | Ctx_exact_input -> 2
  | Ctx_input_map -> 3
  | Ctx_response -> 4
  | Ctx_prompt_blocks -> 5

let equal_context_subtab a b = Int.equal (subtab_rank a) (subtab_rank b)

let all_context_subtabs =
  [
    Ctx_composition;
    Ctx_flow;
    Ctx_exact_input;
    Ctx_input_map;
    Ctx_response;
    Ctx_prompt_blocks;
  ]

let context_subtab_label = function
  | Ctx_composition -> Say.make ~ko:"구성 · 예측" ~en:"Composition"
  | Ctx_flow -> Say.make ~ko:"흐름 · 제어" ~en:"Flow & Control"
  | Ctx_exact_input -> Say.make ~ko:"원문 입력 · 캐시" ~en:"Exact Input"
  | Ctx_input_map -> Say.make ~ko:"입력 증명표" ~en:"Input Map"
  | Ctx_response -> Say.make ~ko:"응답 · 도구" ~en:"Response"
  | Ctx_prompt_blocks -> Say.make ~ko:"프롬프트 블록" ~en:"Prompt Blocks"

let next_context_subtab = function
  | Ctx_composition -> Ctx_flow
  | Ctx_flow -> Ctx_exact_input
  | Ctx_exact_input -> Ctx_input_map
  | Ctx_input_map -> Ctx_response
  | Ctx_response -> Ctx_prompt_blocks
  | Ctx_prompt_blocks -> Ctx_composition

let prompt_blocks_mode_rank = function
  | Prompt_mode_block_text -> 0
  | Prompt_mode_block_diff -> 1
  | Prompt_mode_system_prompt -> 2
  | Prompt_mode_assembled -> 3

let equal_prompt_blocks_mode a b =
  Int.equal (prompt_blocks_mode_rank a) (prompt_blocks_mode_rank b)

let prompt_blocks_mode_label = function
  | Prompt_mode_block_text -> Say.make ~ko:"본문" ~en:"Block Text"
  | Prompt_mode_block_diff -> Say.make ~ko:"턴 비교 Diff" ~en:"Turn Diff"
  | Prompt_mode_system_prompt -> Say.make ~ko:"System" ~en:"System"
  | Prompt_mode_assembled -> Say.make ~ko:"추가 맥락" ~en:"Extra Ctx"

let next_prompt_blocks_mode = function
  | Prompt_mode_block_text -> Prompt_mode_block_diff
  | Prompt_mode_block_diff -> Prompt_mode_system_prompt
  | Prompt_mode_system_prompt -> Prompt_mode_assembled
  | Prompt_mode_assembled -> Prompt_mode_block_text

let selected_turn_entry ks =
  match Observed.to_option ks.turn_records with
  | None -> None
  | Some page ->
      let idx =
        Text_util.clamp_index (List.length page.entries) ks.selected_turn_idx
      in
      List.nth_opt page.entries idx

let selected_turn_ref ks =
  Option.map
    (fun (e : Wire_turn_records.turn_record_entry) ->
      Ids.Turn_ref.to_string e.record.turn_ref)
    (selected_turn_entry ks)

let active_causal_turn_ref ks =
  match ks.pinned_causal_turn_ref with
  | Some _ as pinned -> pinned
  | None -> selected_turn_ref ks

let index_of_turn_ref target (entries : Wire_turn_records.turn_record_entry list) =
  let rec go i = function
    | [] -> None
    | (e : Wire_turn_records.turn_record_entry) :: rest ->
        if String.equal (Ids.Turn_ref.to_string e.record.turn_ref) target then
          Some i
        else go (i + 1) rest
  in
  go 0 entries

let indexed_capture ks turn_ref =
  match Observed.to_option ks.prompt_captures with
  | None -> None
  | Some idx ->
      List.find_opt (fun (e : Wire_prompt_capture.prompt_index_entry) ->
          String.equal e.pie_turn_ref turn_ref) idx.pci_entries

let selected_turn_capture_indexed ks =
  Option.bind (selected_turn_ref ks) (indexed_capture ks)

let prompt_capture_for_selected_turn ks =
  match (selected_turn_ref ks, Observed.to_option ks.prompt_capture) with
  | Some tr, Some (stored_tr, capture) when String.equal tr stored_tr ->
      Some capture
  | Some _, Some _ | Some _, None | None, (Some _ | None) -> None

let compare_turn_candidates ks =
  match (selected_turn_ref ks, Observed.to_option ks.prompt_captures) with
  | Some target, Some idx ->
      let rec after_target = function
        | [] -> []
        | (e : Wire_prompt_capture.prompt_index_entry) :: rest ->
            if String.equal e.pie_turn_ref target then
              List.map
                (fun (older : Wire_prompt_capture.prompt_index_entry) ->
                  older.pie_turn_ref)
                rest
            else after_target rest
      in
      after_target idx.pci_entries
  | Some _, None | None, (Some _ | None) -> []

let effective_compare_turn_ref ks =
  let candidates = compare_turn_candidates ks in
  match ks.compare_turn_ref with
  | Some explicit when List.exists (String.equal explicit) candidates ->
      Some explicit
  | Some _ | None -> List.nth_opt candidates 0

let prompt_generation ks = function
  | Prompt_index -> ks.prompt_index_generation
  | Prompt_detail _ -> ks.prompt_detail_generation
  | Prompt_comparison _ -> ks.prompt_diff_generation

let next_prompt_generation ks request = prompt_generation ks request + 1

let selected_prompt_read ks = function
  | Prompt_index -> true
  | Prompt_detail turn_ref ->
      Option.equal String.equal (Some turn_ref) (selected_turn_ref ks)
  | Prompt_comparison (from_ref, to_ref) ->
      Option.equal String.equal (Some to_ref) (selected_turn_ref ks)
      && Option.equal String.equal (Some from_ref) (effective_compare_turn_ref ks)

let reserve_prompt_read ~keeper ~generation ~read request t =
  let ks = get_keeper ~keeper t in
  if generation <= prompt_generation ks request || not (selected_prompt_read ks request)
  then t
  else
    update_keeper ~keeper
      (fun ks ->
        match request with
        | Prompt_index ->
            { ks with prompt_index_generation = generation;
                      prompt_captures = Observed.supersede read ks.prompt_captures }
        | Prompt_detail _ ->
            { ks with prompt_detail_generation = generation;
                      prompt_capture = Observed.supersede read ks.prompt_capture }
        | Prompt_comparison _ ->
            { ks with prompt_diff_generation = generation;
                      prompt_diff = Observed.supersede read ks.prompt_diff })
      t

let pending_prompt_read = function
  | Observed.Loading read | Observed.Value { reading = Observed.Reading read; _ } ->
      not read.invalidated
  | Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ }
  | Observed.Failed _ | Observed.Absent | Observed.Unreported -> false

let prompt_read_current ~keeper ~generation request t =
  let ks = get_keeper ~keeper t in
  Int.equal generation (prompt_generation ks request)
  && selected_prompt_read ks request
  && match request with
     | Prompt_index -> pending_prompt_read ks.prompt_captures
     | Prompt_detail _ -> pending_prompt_read ks.prompt_capture
     | Prompt_comparison _ -> pending_prompt_read ks.prompt_diff

let prompt_diff_for_selected_turn ks =
  match
    ( effective_compare_turn_ref ks,
      selected_turn_ref ks,
      Observed.to_option ks.prompt_diff )
  with
  | Some from_ref, Some to_ref, Some (sf, st, diff)
    when String.equal sf from_ref && String.equal st to_ref ->
      Some diff
  | Some _, Some _, (Some _ | None)
  | Some _, None, (Some _ | None)
  | None, (Some _ | None), (Some _ | None) ->
      None

let provider_input_for_selected_turn ks =
  match selected_turn_ref ks, Observed.to_option ks.provider_input with
  | Some tr, Some (stored_tr, mf) when String.equal tr stored_tr -> Some mf
  | Some _, Some _ | Some _, None | None, (Some _ | None) -> None

let selected_provider_part ks =
  match provider_input_for_selected_turn ks with
  | None -> None
  | Some mf ->
      let idx =
        Text_util.clamp_index (List.length mf.parts) ks.selected_part_idx
      in
      List.nth_opt mf.parts idx

let selected_prompt_block ks =
  match selected_turn_entry ks with
  | None -> None
  | Some entry ->
      let blocks = entry.record.blocks in
      List.nth_opt blocks
        (Text_util.clamp_index (List.length blocks) ks.selected_block_idx)

let same_block_bytes (block : Turn_record.prompt_block) ~bytes ~sha256 =
  Int.equal bytes block.bytes && String.equal (Agent_core_sha256.to_hex sha256) block.digest

let captures_turn (capture : Wire_prompt_capture.prompt_capture) (record : Turn_record.t) =
  String.equal capture.pc_keeper record.keeper
  && String.equal capture.pc_turn_ref (Ids.Turn_ref.to_string record.turn_ref)

let block_destination_for_selected ks (block : Turn_record.prompt_block) =
  let placement id bytes sha256 destination =
    if not (Prompt_block_id.equal id block.block) then None
    else if same_block_bytes block ~bytes ~sha256 then Some destination
    else Some Wire_prompt_capture.Dest_unverified
  in
  match selected_turn_entry ks, prompt_capture_for_selected_turn ks with
  | Some { record; _ }, Some capture when captures_turn capture record ->
      List.find_map (fun (b : Wire_prompt_capture.prompt_captured_block) ->
          placement b.pcb_id b.pcb_bytes b.pcb_sha256 b.pcb_destination) capture.pc_blocks
  | Some { record; _ }, None ->
      (match Observed.to_option ks.prompt_captures, selected_turn_capture_indexed ks with
       | Some page, Some idx when String.equal page.pci_keeper record.keeper ->
           List.find_map (fun (b : Wire_prompt_capture.prompt_index_block) ->
               placement b.pib_id b.pib_bytes b.pib_sha256 b.pib_destination) idx.pie_blocks
       | Some _, Some _ | Some _, None | None, _ -> None)
  | Some _, Some _ | None, _ -> None

type block_text =
  | Block_text of string
  | Block_text_capture_only of string
  | Block_capture_unrelated
  | Block_text_not_captured

(* The first preparation and the recorded request may be different. A
   digest discrepancy alone says nothing about the reason for the change. *)
let block_text_in_capture (capture : Wire_prompt_capture.prompt_capture)
    (record : Turn_record.t) (block : Turn_record.prompt_block) =
  if not (captures_turn capture record) then Block_capture_unrelated
  else
    match List.find_opt
        (fun (c : Wire_prompt_capture.prompt_captured_block) ->
           Prompt_block_id.equal c.pcb_id block.block) capture.pc_blocks with
    | None -> Block_text_not_captured
    | Some c when same_block_bytes block ~bytes:c.pcb_bytes ~sha256:c.pcb_sha256 ->
        Block_text c.pcb_text
    | Some c -> Block_text_capture_only c.pcb_text

let format_bytes_short n =
  Format_val.format_value Format_val.Bytes (float_of_int (Int.max 0 n))

let format_signed_bytes delta =
  if delta > 0 then "+" ^ format_bytes_short delta
  else if delta < 0 then "-" ^ format_bytes_short (-delta)
  else "0 B"

let destination_short = function
  | Wire_prompt_capture.Dest_system_prompt -> "sys"
  | Wire_prompt_capture.Dest_extra_context -> "ctx"
  | Wire_prompt_capture.Dest_unverified -> "?"

let append_hunk_rows acc (hunks : Wire_prompt_capture.prompt_diff_hunk list) =
  List.fold_left
    (fun acc (h : Wire_prompt_capture.prompt_diff_hunk) ->
      let hdr =
        Printf.sprintf "@@ -%d,%d +%d,%d @@" h.pdh_old_start h.pdh_old_count
          h.pdh_new_start h.pdh_new_count
      in
      let acc = (Diff_tone_hunk, "", hdr) :: acc in
      List.fold_left
        (fun acc -> function
          | Wire_prompt_capture.Diff_context { old_line; new_line; text } ->
              ( Diff_tone_context
              , Printf.sprintf "%4d %4d   " old_line new_line, text )
              :: acc
          | Wire_prompt_capture.Diff_removed { old_line; text } ->
              (Diff_tone_removed, Printf.sprintf "%4d      - " old_line, text)
              :: acc
          | Wire_prompt_capture.Diff_added { new_line; text } ->
              (Diff_tone_added, Printf.sprintf "     %4d + " new_line, text)
              :: acc)
        acc h.pdh_lines)
    acc hunks

let carrier_status_summary ~lang ~name = function
  | Wire_prompt_capture.Carrier_both_absent ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "%s: 양쪽 턴 모두 없음" name)
           ~en:(Printf.sprintf "%s: absent in both turns" name))
  | Wire_prompt_capture.Carrier_same { bytes; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "%s: 동일 (%s)" name (format_bytes_short bytes))
           ~en:(Printf.sprintf "%s: unchanged (%s)" name (format_bytes_short bytes)))
  | Wire_prompt_capture.Carrier_added { to_bytes; added_lines; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "%s: 추가 (+%s, +%d줄)" name
                (format_bytes_short to_bytes) added_lines)
           ~en:
             (Printf.sprintf "%s: added (+%s, +%d lines)" name
                (format_bytes_short to_bytes) added_lines))
  | Wire_prompt_capture.Carrier_removed { from_bytes; removed_lines; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "%s: 삭제 (-%s, -%d줄)" name
                (format_bytes_short from_bytes) removed_lines)
           ~en:
             (Printf.sprintf "%s: removed (-%s, -%d lines)" name
                (format_bytes_short from_bytes) removed_lines))
  | Wire_prompt_capture.Carrier_changed
      { delta_bytes; added_lines; removed_lines; _ } ->
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "%s: 변경 (%s, +%d/-%d줄)" name
                (format_signed_bytes delta_bytes) added_lines removed_lines)
           ~en:
             (Printf.sprintf "%s: changed (%s, +%d/-%d lines)" name
                (format_signed_bytes delta_bytes) added_lines removed_lines))

let block_diff_id = function
  | Wire_prompt_capture.Block_diff_added { id; _ }
  | Wire_prompt_capture.Block_diff_removed { id; _ }
  | Wire_prompt_capture.Block_diff_changed { id; _ }
  | Wire_prompt_capture.Block_diff_unchanged { id; _ } ->
      id

let prompt_diff_lines ~lang ~selected_block
    (diff : Wire_prompt_capture.prompt_diff) =
  let s = diff.pd_summary in
  let acc =
    [
      ( Diff_tone_header
      , "", Printf.sprintf "%s -> %s · %s (+%d -%d ~%d =%d)" diff.pd_from_turn_ref
          diff.pd_to_turn_ref
          (format_signed_bytes s.pds_delta_bytes)
          s.pds_blocks_added s.pds_blocks_removed s.pds_blocks_changed
          s.pds_blocks_unchanged );
    ]
  in
  let acc =
    match selected_block with
    | None -> acc
    | Some bid -> (
        let found =
          List.find_opt
            (fun bd -> Prompt_block_id.equal (block_diff_id bd) bid)
            diff.pd_blocks
        in
        match found with
        | None ->
            ( Diff_tone_meta
            , "", Say.resolve lang
                (Say.make ~ko:"선택한 블록은 이 비교 결과에 없습니다."
                   ~en:"Selected block is not present in this diff.") )
            :: acc
        | Some (Wire_prompt_capture.Block_diff_unchanged { bytes; destination; _ })
          ->
            ( Diff_tone_meta
            , "", Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf "변경 없음 · %s · %s (SHA-256 동일)"
                        (format_bytes_short bytes)
                        (destination_short destination))
                   ~en:
                     (Printf.sprintf "Unchanged · %s · %s (SHA-256 identical)"
                        (format_bytes_short bytes)
                        (destination_short destination))) )
            :: acc
        | Some
            (Wire_prompt_capture.Block_diff_added
               { to_bytes; to_destination; added_lines; hunks; _ }) ->
            let acc =
              ( Diff_tone_added
              , "", Say.resolve lang
                  (Say.make
                     ~ko:
                       (Printf.sprintf "추가됨 · +%s · %s · +%d줄"
                          (format_bytes_short to_bytes)
                          (destination_short to_destination) added_lines)
                     ~en:
                       (Printf.sprintf "Added · +%s · %s · +%d lines"
                          (format_bytes_short to_bytes)
                          (destination_short to_destination) added_lines)) )
              :: acc
            in
            append_hunk_rows acc hunks
        | Some
            (Wire_prompt_capture.Block_diff_removed
               { from_bytes; from_destination; removed_lines; hunks; _ }) ->
            let acc =
              ( Diff_tone_removed
              , "", Say.resolve lang
                  (Say.make
                     ~ko:
                       (Printf.sprintf "삭제됨 · -%s · %s · -%d줄"
                          (format_bytes_short from_bytes)
                          (destination_short from_destination) removed_lines)
                     ~en:
                       (Printf.sprintf "Removed · -%s · %s · -%d lines"
                          (format_bytes_short from_bytes)
                          (destination_short from_destination) removed_lines)) )
              :: acc
            in
            append_hunk_rows acc hunks
        | Some
            (Wire_prompt_capture.Block_diff_changed
               {
                 from_bytes;
                 to_bytes;
                 delta_bytes;
                 from_destination;
                 to_destination;
                 added_lines;
                 removed_lines;
                 hunks;
                 _;
               }) ->
            let verified =
              from_destination <> Wire_prompt_capture.Dest_unverified
              && to_destination <> Wire_prompt_capture.Dest_unverified
            in
            let dest_note =
              if not verified then destination_short Wire_prompt_capture.Dest_unverified
              else if Wire_prompt_capture.equal_prompt_block_destination from_destination to_destination
              then destination_short to_destination
              else
                Printf.sprintf "%s->%s"
                  (destination_short from_destination)
                  (destination_short to_destination)
            in
            let acc =
              ( Diff_tone_meta
              , "", Say.resolve lang
                  (Say.make
                     ~ko:
                       (Printf.sprintf "변경됨 · %s -> %s (%s) · %s · +%d/-%d줄"
                          (format_bytes_short from_bytes)
                          (format_bytes_short to_bytes)
                          (format_signed_bytes delta_bytes)
                          dest_note added_lines removed_lines)
                     ~en:
                       (Printf.sprintf
                          "Changed · %s -> %s (%s) · %s · +%d/-%d lines"
                          (format_bytes_short from_bytes)
                          (format_bytes_short to_bytes)
                          (format_signed_bytes delta_bytes)
                          dest_note added_lines removed_lines)) )
              :: acc
            in
            if hunks = [] && verified && from_destination <> to_destination then
              ( Diff_tone_meta
              , "", Say.resolve lang
                  (Say.make ~ko:"본문은 동일하며 배치 위치만 바뀌었습니다."
                     ~en:"Text identical; only destination partition changed.") )
              :: acc
            else append_hunk_rows acc hunks)
  in
  let other_changes =
    List.filter
      (fun bd ->
        let is_selected =
          match selected_block with
          | Some bid -> Prompt_block_id.equal (block_diff_id bd) bid
          | None -> false
        in
        (not is_selected)
        &&
        match bd with
        | Wire_prompt_capture.Block_diff_unchanged _ -> false
        | Wire_prompt_capture.Block_diff_added _
        | Wire_prompt_capture.Block_diff_removed _
        | Wire_prompt_capture.Block_diff_changed _ ->
            true)
      diff.pd_blocks
  in
  let acc =
    if other_changes = [] then acc
    else
      let acc =
        ( Diff_tone_header
        , "", Say.resolve lang
            (Say.make ~ko:"── 이 턴 비교의 다른 변경 블록 ──"
               ~en:"── Other changed blocks in this diff ──") )
        :: (Diff_tone_meta, "", "") :: acc
      in
      List.fold_left
        (fun acc -> function
          | Wire_prompt_capture.Block_diff_added { id; to_bytes; added_lines; _ }
            ->
              ( Diff_tone_added
              , "", Printf.sprintf "+ %s (+%s, +%d)"
                  (Prompt_block_id.to_string id)
                  (format_bytes_short to_bytes)
                  added_lines )
              :: acc
          | Wire_prompt_capture.Block_diff_removed
              { id; from_bytes; removed_lines; _ } ->
              ( Diff_tone_removed
              , "", Printf.sprintf "- %s (-%s, -%d)"
                  (Prompt_block_id.to_string id)
                  (format_bytes_short from_bytes)
                  removed_lines )
              :: acc
          | Wire_prompt_capture.Block_diff_changed
              { id; delta_bytes; added_lines; removed_lines; _ } ->
              ( Diff_tone_meta
              , "", Printf.sprintf "~ %s (%s, +%d/-%d)"
                  (Prompt_block_id.to_string id)
                  (format_signed_bytes delta_bytes)
                  added_lines removed_lines )
              :: acc
          | Wire_prompt_capture.Block_diff_unchanged _ -> acc)
        acc other_changes
  in
  let acc =
    ( Diff_tone_meta
    , "", carrier_status_summary ~lang ~name:"extra_context" diff.pd_assembled )
    :: ( Diff_tone_meta
       , "", carrier_status_summary ~lang ~name:"system_prompt"
           diff.pd_system_prompt )
    :: (Diff_tone_meta, "", "") :: acc
  in
  List.rev acc

type prompt_blocks_layout = {
  pb_header : Rect.t;
  pb_blocks : Rect.t;
  pb_text : Rect.t;
}

(* The summary line and the hairline above the block list. *)
let prompt_blocks_header_rows = 2

(* The view draws with this layout and the scroll keys bound the text with it,
   so the last line the keys reach is the last line the view can show. *)
let prompt_blocks_layout (content : Rect.t) =
  let header_h = Int.min prompt_blocks_header_rows (Int.max 0 content.h) in
  let header = Rect.make ~x:content.x ~y:content.y ~w:content.w ~h:header_h in
  let area =
    Rect.make ~x:content.x ~y:(content.y + header_h) ~w:content.w
      ~h:(Int.max 0 (content.h - header_h))
  in
  let blocks, text =
    if area.w >= 72 then
      match
        Masc_tui_ui.Layout.split_h ~gap:2 area
          [ Masc_tui_ui.Layout.Ratio 0.44; Masc_tui_ui.Layout.Flex 1 ]
      with
      | [ l; r ] -> (l, r)
      | _ -> (area, Rect.empty)
    else
      match
        Masc_tui_ui.Layout.split_v ~gap:1 area
          [ Masc_tui_ui.Layout.Ratio 0.48; Masc_tui_ui.Layout.Flex 1 ]
      with
      | [ t; b ] -> (t, b)
      | _ -> (area, Rect.empty)
  in
  { pb_header = header; pb_blocks = blocks; pb_text = text }

(* The text pane's first row is its title; a differing capture spends one more
   row saying so. *)
let prompt_block_text_rect (pane : Rect.t) block_text =
  let skip =
    match block_text with
    | Block_text_capture_only _ -> 2
    | Block_text _ | Block_capture_unrelated | Block_text_not_captured -> 1
  in
  let skip = Int.min skip (Int.max 0 pane.h) in
  Rect.make ~x:pane.x ~y:(pane.y + skip) ~w:pane.w ~h:(pane.h - skip)

let part_content_for_selected ks =
  match
    selected_turn_ref ks,
    selected_provider_part ks,
    Observed.to_option ks.part_content
  with
  | Some tr, Some part, Some (stored_tr, stored_idx, content)
    when String.equal tr stored_tr && Int.equal part.part_index stored_idx
         && String.equal tr content.turn_ref
         && Wire_turn_records.equal_provider_input_part part content.part ->
      Some content
  | _ -> None

let cache_outcome_for_selected_turn ks =
  match selected_turn_ref ks, Observed.to_option ks.cache_outcome with
  | Some tr, Some (stored_tr, reading) when String.equal tr stored_tr ->
      Some reading
  | _ -> None

let transcript_for_selected_turn ks =
  match selected_turn_ref ks, Observed.to_option ks.turn_transcript with
  | Some tr, Some (stored_tr, trs) when String.equal tr stored_tr -> Some trs
  | _ -> None

let call_evidence_for_selected_turn ks =
  match selected_turn_ref ks, Observed.to_option ks.call_evidence with
  | Some tr, Some (stored_tr, rows) when String.equal tr stored_tr -> Some rows
  | _ -> None

let turn_flow_for_selected_turn ks =
  match selected_turn_ref ks, Observed.to_option ks.turn_flow with
  | Some tr, Some (stored_tr, flow) when String.equal tr stored_tr -> Some flow
  | _ -> None

let selected_tool_call ks =
  match Observed.to_option ks.tool_calls with
  | None -> None
  | Some page ->
      let idx =
        Text_util.clamp_index (List.length page.entries) ks.selected_call_idx
      in
      List.nth_opt page.entries idx

let is_tool_result_inflight ~execution_id ks =
  String_set.mem execution_id ks.tool_result_inflight

let tool_result_page_error ~execution_id ks =
  String_map.find_opt execution_id ks.tool_result_page_errors

let tool_result_for_execution ~execution_id ks =
  match String_map.find_opt execution_id ks.tool_results with
  | Some obs -> obs
  | None -> (
      if String_set.mem execution_id ks.tool_result_inflight then
        Observed.unreported
      else
        match ks.tool_result with
        | Observed.Value { data = stored_eid, _; observed_at = _; freshness = _; reading = _ }
          when String.equal stored_eid execution_id ->
            Observed.map snd ks.tool_result
        | Observed.Value _
        | Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            Observed.unreported)

let tool_result_for_selected_call ks =
  match selected_tool_call ks with
  | Some { execution_id = Some eid; _ } ->
      Observed.to_option (tool_result_for_execution ~execution_id:eid ks)
  | Some { execution_id = None; _ } | None -> None

let next_tool_result_params ?(allow_non_retryable = false) ~allow_next_page
    ~refetch_when_eof ~execution_id ks =
  if is_tool_result_inflight ~execution_id ks then None
  else
    let page0 =
      Some { offset = 0; max_bytes = tool_result_page_size; source_id = None }
    in
    let page_err = tool_result_page_error ~execution_id ks in
    match page_err with
    | Some (Page_source_changed _) -> page0
    | Some (Page_continuation_failed _) | None -> (
        let cached_opt =
          match String_map.find_opt execution_id ks.tool_results with
          | Some obs -> Some obs
          | None -> (
              match ks.tool_result with
              | Observed.Value { data = stored_eid, _; observed_at = _; freshness = _; reading = _ }
                when String.equal stored_eid execution_id ->
                  Some (Observed.map snd ks.tool_result)
              | Observed.Value _
              | Observed.Loading _
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed _ ->
                  None)
        in
        let can_retry_page_err =
          match page_err with
          | None -> true
          | Some (Page_continuation_failed { retryable; _ }) ->
              retryable || allow_non_retryable
          | Some (Page_source_changed _) -> true
        in
        match cached_opt with
        | Some
            (Observed.Value
               {
                 data = Wire_keeper_tool_calls.Tool_result_page p;
                 freshness = Observed.Fresh;
                 _;
               }) ->
            if is_binary_encoding p.encoding then None
            else if not p.eof then
              if allow_next_page && can_retry_page_err then
                Some
                  {
                    offset = p.next_offset;
                    max_bytes = tool_result_page_size;
                    source_id = Some p.source_id;
                  }
              else None
            else if refetch_when_eof && can_retry_page_err then page0
            else None
        | Some
            (Observed.Value
               {
                 data = Wire_keeper_tool_calls.Tool_result_unavailable _;
                 freshness = Observed.Fresh;
                 _;
               })
        | Some Observed.Absent ->
            if refetch_when_eof then page0 else None
        | Some (Observed.Failed { retryable = false; _ }) ->
            if refetch_when_eof || allow_non_retryable then page0 else None
        | Some
            (Observed.Value
               {
                 data =
                   ( Wire_keeper_tool_calls.Tool_result_page _
                   | Wire_keeper_tool_calls.Tool_result_pending
                   | Wire_keeper_tool_calls.Tool_result_unavailable _ );
                 freshness = Observed.Stale;
                 _;
               }) ->
            if can_retry_page_err then page0 else None
        | None
        | Some Observed.Unreported
        | Some (Observed.Loading _)
        | Some
            (Observed.Value
               {
                 data = Wire_keeper_tool_calls.Tool_result_pending;
                 freshness = Observed.Fresh;
                 _;
               })
        | Some (Observed.Failed { retryable = true; _ }) ->
            page0)

let cycle_subtab ~keeper t =
  update_keeper ~keeper
    (fun ks -> { (reset_flow_pages ks) with subtab = next_context_subtab ks.subtab; scroll_offset = 0 })
    t

let set_subtab ~keeper subtab t =
  update_keeper ~keeper (fun ks ->
    let ks = if equal_context_subtab ks.subtab subtab then ks else reset_flow_pages ks in
    { ks with subtab; scroll_offset = 0 }) t

let cycle_prompt_blocks_mode ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        prompt_blocks_mode = next_prompt_blocks_mode ks.prompt_blocks_mode;
        scroll_offset = 0;
      })
    t

let set_prompt_blocks_mode ~keeper prompt_blocks_mode t =
  update_keeper ~keeper
    (fun ks -> { ks with prompt_blocks_mode; scroll_offset = 0 })
    t

let slot_matches_turn_ref target_ref slot =
  match target_ref, Observed.to_option slot with
  | Some tr, Some (stored_tr, _) -> String.equal tr stored_tr
  | Some _, None | None, (Some _ | None) -> false

let part_slot_matches_turn_ref target_ref slot =
  match target_ref, Observed.to_option slot with
  | Some tr, Some (stored_tr, _, _) -> String.equal tr stored_tr
  | Some _, None | None, (Some _ | None) -> false

let diff_slot_matches_pair from_ref to_ref slot =
  match (from_ref, to_ref, Observed.to_option slot) with
  | Some f, Some t, Some (sf, st, _) -> String.equal f sf && String.equal t st
  | Some _, Some _, None
  | Some _, None, (Some _ | None)
  | None, (Some _ | None), (Some _ | None) ->
      false

let sync_prompt_diff_slot ks =
  let from_ref = effective_compare_turn_ref ks in
  let to_ref = selected_turn_ref ks in
  let prompt_diff =
    if diff_slot_matches_pair from_ref to_ref ks.prompt_diff then ks.prompt_diff
    else Observed.unreported
  in
  let absent_prompt_diff_pair =
    match (from_ref, to_ref, ks.absent_prompt_diff_pair) with
    | Some f, Some t, Some (af, at)
      when String.equal f af && String.equal t at ->
        Some (af, at)
    | Some _, Some _, (Some _ | None)
    | Some _, None, (Some _ | None)
    | None, (Some _ | None), (Some _ | None) ->
        None
  in
  { ks with prompt_diff; absent_prompt_diff_pair }

let cycle_compare_turn ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      let cands = compare_turn_candidates ks in
      match cands with
      | [] -> ks
      | first :: _ ->
          let cur = effective_compare_turn_ref ks in
          let next_ref =
            let rec find_next = function
              | [] -> first
              | [ _ ] -> first
              | a :: b :: rest ->
                  if Option.equal String.equal cur (Some a) then b
                  else find_next (b :: rest)
            in
            find_next cands
          in
          sync_prompt_diff_slot
            { ks with compare_turn_ref = Some next_ref; scroll_offset = 0 })
    t

let reset_turn_scoped_slots ~prev_causal_ref ks =
  let ks = reset_flow_pages ks in
  let target_ref = selected_turn_ref ks in
  let reset_if_mismatch pred slot =
    if pred target_ref slot then slot else Observed.unreported
  in
  let reset_absent_ref = function
    | Some r when Option.equal String.equal target_ref (Some r) -> Some r
    | Some _ | None -> None
  in
  let causal_target_ref = active_causal_turn_ref ks in
  let causal_waterfall_matches =
    (Option.is_some causal_target_ref
     && Option.equal String.equal prev_causal_ref causal_target_ref)
    || slot_matches_turn_ref causal_target_ref ks.causal_waterfall
  in
  sync_prompt_diff_slot
    {
      ks with
      causal_waterfall =
        (if causal_waterfall_matches then ks.causal_waterfall
         else Observed.unreported);
      causal_waterfall_generation =
        (if causal_waterfall_matches then ks.causal_waterfall_generation
         else ks.causal_waterfall_generation + 1);
      causal_waterfall_scroll_offset =
        (if causal_waterfall_matches then ks.causal_waterfall_scroll_offset
         else 0);
      provider_input = reset_if_mismatch slot_matches_turn_ref ks.provider_input;
      absent_provider_input_ref = reset_absent_ref ks.absent_provider_input_ref;
      part_content = reset_if_mismatch part_slot_matches_turn_ref ks.part_content;
      cache_outcome = reset_if_mismatch slot_matches_turn_ref ks.cache_outcome;
      absent_cache_outcome_ref = reset_absent_ref ks.absent_cache_outcome_ref;
      prompt_capture = reset_if_mismatch slot_matches_turn_ref ks.prompt_capture;
      absent_prompt_capture_ref = reset_absent_ref ks.absent_prompt_capture_ref;
      compare_turn_ref = None;
      turn_transcript = reset_if_mismatch slot_matches_turn_ref ks.turn_transcript;
      absent_transcript_ref = reset_absent_ref ks.absent_transcript_ref;
      call_evidence = reset_if_mismatch slot_matches_turn_ref ks.call_evidence;
      absent_call_evidence_ref = reset_absent_ref ks.absent_call_evidence_ref;
    }

let step_turn ~keeper ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let total =
        match Observed.to_option ks.turn_records with
        | Some page -> List.length page.entries
        | None -> 0
      in
      let next_idx = Text_util.clamp_index total (ks.selected_turn_idx + delta) in
      if
        Int.equal next_idx ks.selected_turn_idx
        && Option.is_none ks.pinned_causal_turn_ref
      then ks
      else
        let prev_causal_ref = active_causal_turn_ref ks in
        reset_turn_scoped_slots ~prev_causal_ref
          {
            ks with
            pinned_causal_turn_ref = None;
            selected_turn_idx = next_idx;
            selected_part_idx = 0;
            selected_block_idx = 0;
            scroll_offset = 0;
          })
    t

let move_scroll ~keeper ?max_scroll ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let next = max 0 (ks.scroll_offset + delta) in
      let clamped =
        match max_scroll with Some m -> min (max 0 m) next | None -> next
      in
      { ks with scroll_offset = clamped })
    t

let move_part_selection ~keeper ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let total =
        match provider_input_for_selected_turn ks with
        | Some mf -> List.length mf.parts
        | None -> 0
      in
      let next_idx = Text_util.clamp_index total (ks.selected_part_idx + delta) in
      if Int.equal next_idx ks.selected_part_idx then ks
      else
        let next_ks = { ks with selected_part_idx = next_idx; scroll_offset = 0 } in
        match part_content_for_selected next_ks with
        | Some _ -> next_ks
        | None -> { next_ks with part_content = Observed.unreported })
    t

let move_block_selection ~keeper ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let total =
        match selected_turn_entry ks with
        | Some entry -> List.length entry.record.blocks
        | None -> 0
      in
      let next_idx =
        Text_util.clamp_index total (ks.selected_block_idx + delta)
      in
      if Int.equal next_idx ks.selected_block_idx then ks
      else { ks with selected_block_idx = next_idx; scroll_offset = 0 })
    t

let move_call_selection ~keeper ?(viewport_rows = 12) ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let total =
        match Observed.to_option ks.tool_calls with
        | Some p -> List.length p.entries
        | None -> 0
      in
      let selected_call_idx =
        Text_util.clamp_index total (ks.selected_call_idx + delta)
      in
      let call_scroll_offset =
        Store_scroll.adjust_scroll ~viewport_rows ~scroll:ks.call_scroll_offset
          selected_call_idx
      in
      let call_detail_scroll_offset =
        if Int.equal selected_call_idx ks.selected_call_idx then
          ks.call_detail_scroll_offset
        else 0
      in
      { ks with selected_call_idx; call_scroll_offset; call_detail_scroll_offset })
    t

let move_call_detail_scroll ~keeper ?max_scroll ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let next = max 0 (ks.call_detail_scroll_offset + delta) in
      let clamped =
        match max_scroll with Some m -> min (max 0 m) next | None -> next
      in
      { ks with call_detail_scroll_offset = clamped })
    t

let apply_turn_records ~observed_at ~keeper
    (page : Wire_turn_records.turn_records_page) t =
  update_keeper ~keeper
    (fun ks ->
      let prev_ref = selected_turn_ref ks in
      let prev_causal_ref = active_causal_turn_ref ks in
      let selected_turn_idx =
        match
          Option.bind ks.pinned_causal_turn_ref (fun pinned ->
              index_of_turn_ref pinned page.Wire_turn_records.entries)
        with
        | Some idx -> idx
        | None ->
            Text_util.clamp_index
              (List.length page.Wire_turn_records.entries)
              ks.selected_turn_idx
      in
      let next_ks =
        {
          ks with
          turn_records =
            Observed.settle (Observed.answer ~observed_at page) ks.turn_records;
          selected_turn_idx;
        }
      in
      let next_ref = selected_turn_ref next_ks in
      if Option.equal String.equal prev_ref next_ref then next_ks
      else
        reset_turn_scoped_slots ~prev_causal_ref
          {
            next_ks with
            selected_part_idx = 0;
            selected_block_idx = 0;
            scroll_offset = 0;
          })
    t

let apply_provider_input ~observed_at ~keeper ~turn_ref
    (mf : Wire_turn_records.provider_input_manifest) t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not (matches && String.equal keeper mf.keeper && String.equal turn_ref mf.turn_ref)
      then ks
      else
        let selected_part_idx =
          Text_util.clamp_index (List.length mf.parts) ks.selected_part_idx
        in
        let next =
          { ks with
            provider_input =
              Observed.settle
                (Observed.answer ~observed_at (turn_ref, mf))
                ks.provider_input;
            provider_input_auth_denied = false;
            absent_provider_input_ref = None;
            selected_part_idx;
          }
        in
        (* Repeated preparations reuse the turn and part number. Keep the
           previous part observation only if the selection is unchanged. *)
        match selected_provider_part ks, selected_provider_part next with
        | Some before, Some after when Wire_turn_records.equal_provider_input_part before after -> next
        | Some _, Some _ | Some _, None | None, _ -> { next with part_content = Observed.unreported })
    t

let mark_provider_input_denied ~at ~keeper ?turn_ref ~reason t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match (turn_ref, selected_turn_ref ks) with
        | Some tr, Some cur -> String.equal cur tr
        | None, _ | Some _, None -> true
      in
      if not matches then ks
      else
        {
          ks with
          provider_input = Observed.failed ~reason ~retryable:false ~at;
          provider_input_auth_denied = true;
        })
    t

let mark_provider_input_part_denied ~at ~keeper ~turn_ref ~index ~reason t =
  update_keeper ~keeper
    (fun ks ->
      let ref_matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      let idx_matches =
        match selected_provider_part ks with
        | Some part -> Int.equal part.part_index index
        | None -> true
      in
      if not (ref_matches && idx_matches) then ks
      else
        {
          ks with
          part_content =
            settle_failed ~reason ~retryable:false ~at ks.part_content;
        })
    t

let mark_turn_records_failed ~at ~keeper ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      { ks with turn_records = settle_failed ~reason ~retryable ~at ks.turn_records })
    t

let mark_provider_input_absent ~keeper ~turn_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          provider_input = Observed.absent;
          absent_provider_input_ref = Some turn_ref;
        })
    t

let mark_cache_outcome_absent ~keeper ~turn_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          cache_outcome = Observed.absent;
          absent_cache_outcome_ref = Some turn_ref;
        })
    t

let mark_turn_transcript_absent ~keeper ~turn_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          turn_transcript = Observed.absent;
          absent_transcript_ref = Some turn_ref;
        })
    t

let mark_call_evidence_absent ~keeper ~turn_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          call_evidence = Observed.absent;
          absent_call_evidence_ref = Some turn_ref;
        })
    t

let mark_next_request_absent ~keeper t =
  update_keeper ~keeper
    (fun ks -> { ks with next_request = Observed.absent; next_request_absent = true })
    t

let mark_prompt_captures_absent ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      sync_prompt_diff_slot
        {
          ks with
          prompt_captures = Observed.absent;
          prompt_captures_absent = true;
        })
    t

(* All three reads share the same admin gate. A current denial must
   revoke the related reads too, or a pending success will reopen it. *)
let mark_prompt_capture_denied ~at ~keeper ~reason t =
  let denied () = Observed.failed ~reason ~retryable:false ~at in
  update_keeper ~keeper
    (fun ks ->
      { ks with
        prompt_capture_auth_denied = true;
        prompt_captures = denied ();
        prompt_captures_absent = false;
        prompt_capture = denied ();
        absent_prompt_capture_ref = None;
        prompt_diff = denied ();
        absent_prompt_diff_pair = None })
    t

let mark_prompt_capture_absent ~keeper ~turn_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          prompt_capture = Observed.absent;
          absent_prompt_capture_ref = Some turn_ref;
        })
    t

let mark_prompt_capture_failed ~at ~keeper ~turn_ref ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          prompt_capture =
            settle_failed ~reason ~retryable ~at ks.prompt_capture;
        })
    t

let mark_prompt_diff_absent ~keeper ~from_ref ~to_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match (effective_compare_turn_ref ks, selected_turn_ref ks) with
        | Some cf, Some ct -> String.equal cf from_ref && String.equal ct to_ref
        | Some _, None | None, (Some _ | None) -> false
      in
      if not matches then ks
      else
        {
          ks with
          prompt_diff = Observed.absent;
          absent_prompt_diff_pair = Some (from_ref, to_ref);
        })
    t

let mark_prompt_diff_failed ~at ~keeper ~from_ref ~to_ref ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match (effective_compare_turn_ref ks, selected_turn_ref ks) with
        | Some cf, Some ct -> String.equal cf from_ref && String.equal ct to_ref
        | Some _, None | None, (Some _ | None) -> false
      in
      if not matches then ks
      else
        {
          ks with
          prompt_diff = settle_failed ~reason ~retryable ~at ks.prompt_diff;
        })
    t

let mark_tool_calls_absent ~keeper t =
  update_keeper ~keeper
    (fun ks -> { ks with tool_calls = Observed.absent; tool_calls_absent = true })
    t

let mark_tool_stats_absent ~keeper t =
  update_keeper ~keeper
    (fun ks -> { ks with tool_stats = Observed.absent; tool_stats_absent = true })
    t

let put_tool_result_cache ~execution_id obs ks =
  let order =
    execution_id
    :: List.filter (fun id -> not (String.equal id execution_id))
         ks.tool_result_cache_order
  in
  let rec split n kept dropped = function
    | [] -> (List.rev kept, dropped)
    | x :: xs when n > 0 -> split (n - 1) (x :: kept) dropped xs
    | x :: xs -> split 0 kept (x :: dropped) xs
  in
  let kept_order, evicted = split max_tool_result_cache [] [] order in
  let map0 = String_map.add execution_id obs ks.tool_results in
  let tool_results =
    List.fold_left (fun acc eid -> String_map.remove eid acc) map0 evicted
  in
  let tool_result_page_errors =
    let err0 = String_map.remove execution_id ks.tool_result_page_errors in
    List.fold_left (fun acc eid -> String_map.remove eid acc) err0 evicted
  in
  {
    ks with
    tool_results;
    tool_result_cache_order = kept_order;
    tool_result_inflight = String_set.remove execution_id ks.tool_result_inflight;
    tool_result_page_errors;
  }

(* A 401/403 on [/tool-result] refuses the caller for the whole Keeper, not
   for one execution: the route is gated by the caller's right to read this
   Keeper's private records. Marking [tool_result_auth_denied = true] on any
   execution prevents doomed repeat 403s across the keeper's hydration
   batch. *)
let mark_tool_result_denied ~at ~keeper ?execution_id ~reason t =
  update_keeper ~keeper
    (fun ks ->
      let ks =
        match execution_id with
        | Some eid ->
            put_tool_result_cache ~execution_id:eid
              (Observed.failed ~reason ~retryable:false ~at) ks
        | None -> ks
      in
      let matches =
        match (execution_id, selected_tool_call ks) with
        | Some eid, Some { execution_id = Some cur; _ } -> String.equal cur eid
        | _ -> true
      in
      if not matches then { ks with tool_result_auth_denied = true }
      else
        {
          ks with
          tool_result = Observed.failed ~reason ~retryable:false ~at;
          tool_result_auth_denied = true;
        })
    t

let apply_provider_input_part ~observed_at ~keeper ~turn_ref ~part
    (content : Wire_turn_records.provider_input_part_content) t =
  update_keeper ~keeper
    (fun ks ->
      match selected_turn_ref ks, selected_provider_part ks with
      | Some current, Some selected
        when String.equal current turn_ref && String.equal keeper content.keeper
             && String.equal turn_ref content.turn_ref
             && Wire_turn_records.equal_provider_input_part selected part
             && Wire_turn_records.equal_provider_input_part part content.part ->
          { ks with
            part_content =
              Observed.settle
                (Observed.answer ~observed_at (turn_ref, part.part_index, content))
                ks.part_content;
          }
      | Some _, Some _ | Some _, None | None, _ -> ks)
    t

let apply_cache_outcome ~observed_at ~keeper ~turn_ref reading t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          cache_outcome =
            Observed.settle
              (Observed.answer ~observed_at (turn_ref, reading))
              ks.cache_outcome;
          absent_cache_outcome_ref = None;
        })
    t

let apply_next_request ~observed_at ~keeper forecast t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        next_request =
          Observed.settle (Observed.answer ~observed_at forecast) ks.next_request;
        next_request_absent = false;
      })
    t

(* A preparation can be replaced without changing its turn reference.
   The index is bounded, so an exact detail read can stand on its own when
   the turn is outside it. Comparisons always select two indexed turns. *)
let compatible_detail ks (capture : Wire_prompt_capture.prompt_capture) =
  let carrier ~present ~bytes text =
    match text with
    | None -> not present && Int.equal bytes 0
    | Some s -> present && Int.equal bytes (String.length s)
  in
  match indexed_capture ks capture.pc_turn_ref with
  | None -> true
  | Some entry ->
      (* Older servers sent an id in the GraphQL index before they sent
         one in the detail. Keep such a body visibly turn-scoped. *)
      Option.for_all
        (fun id -> Option.exists (Agent_core_sha256.equal id) entry.pie_capture_id)
        capture.pc_capture_id
      && Float.equal entry.pie_captured_at_unix capture.pc_captured_at_unix
      && carrier ~present:entry.pie_has_assembled ~bytes:entry.pie_assembled_bytes
           capture.pc_assembled
      && carrier ~present:entry.pie_has_system_prompt ~bytes:entry.pie_system_prompt_bytes
           capture.pc_system_prompt
      && Int.equal (List.compare_lengths entry.pie_blocks capture.pc_blocks) 0
      && List.for_all2
           (fun (b : Wire_prompt_capture.prompt_index_block)
                (c : Wire_prompt_capture.prompt_captured_block) ->
             Prompt_block_id.equal b.pib_id c.pcb_id && Int.equal b.pib_bytes c.pcb_bytes
             && Agent_core_sha256.equal b.pib_sha256 c.pcb_sha256
             && (Wire_prompt_capture.equal_prompt_block_destination b.pib_destination Dest_unverified
                 || Wire_prompt_capture.equal_prompt_block_destination b.pib_destination c.pcb_destination))
           entry.pie_blocks capture.pc_blocks

let same_preparations ks (diff : Wire_prompt_capture.prompt_diff) =
  let matches turn_ref at capture_id =
    match capture_id, indexed_capture ks turn_ref with
    | Some id, Some entry ->
        Float.equal entry.pie_captured_at_unix at
        && Option.exists (Agent_core_sha256.equal id) entry.pie_capture_id
    | _ -> false
  in
  matches diff.pd_from_turn_ref diff.pd_from_captured_at_unix diff.pd_from_capture_id
  && matches diff.pd_to_turn_ref diff.pd_to_captured_at_unix diff.pd_to_capture_id

let apply_prompt_captures ~observed_at ~keeper index t =
  update_keeper ~keeper
    (fun ks ->
      let previous = ks in
      let ks =
        { ks with
          prompt_captures =
            Observed.settle (Observed.answer ~observed_at index) ks.prompt_captures;
          prompt_captures_absent = false;
          prompt_capture_auth_denied = false;
        } in
      (* Cancelling a reservation is necessary even when its body has
         not arrived. A legacy reply has no id to check and an error
         has no body at all. Unchanged index refreshes preserve reads. *)
      let same_entry (a : Wire_prompt_capture.prompt_index_entry)
          (b : Wire_prompt_capture.prompt_index_entry) =
        Option.equal Agent_core_sha256.equal a.pie_capture_id b.pie_capture_id
        && Float.equal a.pie_captured_at_unix b.pie_captured_at_unix
        && Bool.equal a.pie_has_assembled b.pie_has_assembled
        && Int.equal a.pie_assembled_bytes b.pie_assembled_bytes
        && Bool.equal a.pie_has_system_prompt b.pie_has_system_prompt
        && Int.equal a.pie_system_prompt_bytes b.pie_system_prompt_bytes
        && List.equal
             (fun (x : Wire_prompt_capture.prompt_index_block)
                  (y : Wire_prompt_capture.prompt_index_block) ->
               Prompt_block_id.equal x.pib_id y.pib_id
               && Int.equal x.pib_bytes y.pib_bytes
               && Agent_core_sha256.equal x.pib_sha256 y.pib_sha256
               && Wire_prompt_capture.equal_prompt_block_destination
                    x.pib_destination y.pib_destination)
             a.pie_blocks b.pie_blocks
      in
      let replaced turn_ref =
        not (Option.equal same_entry (indexed_capture previous turn_ref)
               (indexed_capture ks turn_ref))
      in
      let changed = Option.exists replaced (selected_turn_ref ks) in
      let prompt_capture =
        match Observed.to_option ks.prompt_capture with
        | Some (_, c) when not (compatible_detail ks c)
                          || (changed && Option.is_none c.pc_capture_id) ->
            Observed.unreported
        | None when changed -> Observed.unreported
        | Some _ when changed && pending_prompt_read ks.prompt_capture ->
            Observed.settle Observed.answer_not_ready ks.prompt_capture
        | Some _ | None -> ks.prompt_capture
      in
      let from_ref = effective_compare_turn_ref ks in
      let comparison_changed =
        changed || Option.exists replaced from_ref
        || not (Option.equal String.equal from_ref (effective_compare_turn_ref previous))
      in
      let prompt_diff =
        if comparison_changed then Observed.unreported
        else match Observed.to_option ks.prompt_diff with
          | Some (_, _, d) when not (same_preparations ks d) -> Observed.unreported
          | Some _ | None -> ks.prompt_diff
      in
      let present turn_ref = Option.is_some (indexed_capture ks turn_ref) in
      let absent_prompt_capture_ref = match ks.absent_prompt_capture_ref with
        | Some tr when changed || present tr -> None
        | Some _ | None -> ks.absent_prompt_capture_ref in
      let absent_prompt_diff_pair = match ks.absent_prompt_diff_pair with
        | Some (a,b) when comparison_changed || (present a && present b) -> None
        | Some _ | None -> ks.absent_prompt_diff_pair in
      { ks with prompt_capture; prompt_diff; absent_prompt_capture_ref; absent_prompt_diff_pair })
    t

let apply_prompt_capture ~observed_at ~keeper ~turn_ref
    (capture : Wire_prompt_capture.prompt_capture) t =
  update_keeper ~keeper
    (fun ks ->
      let loses_identity =
        match capture.pc_capture_id, prompt_capture_for_selected_turn ks with
        | None, Some previous -> Option.is_some previous.pc_capture_id
        | Some _, _ | None, None -> false
      in
      if loses_identity
         || not (String.equal keeper capture.pc_keeper && String.equal turn_ref capture.pc_turn_ref
                 && Option.equal String.equal (Some turn_ref) (selected_turn_ref ks)
                 && compatible_detail ks capture)
      then
        if pending_prompt_read ks.prompt_capture then
          { ks with prompt_capture = Observed.settle Observed.answer_not_ready ks.prompt_capture }
        else ks
      else
        {
          ks with
          prompt_capture =
            Observed.settle
              (Observed.answer ~observed_at (turn_ref, capture))
              ks.prompt_capture;
          prompt_capture_auth_denied = false;
          absent_prompt_capture_ref = None;
        })
    t

let apply_prompt_diff ~observed_at ~keeper ~from_ref ~to_ref (diff : Wire_prompt_capture.prompt_diff) t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match (effective_compare_turn_ref ks, selected_turn_ref ks) with
        | Some cf, Some ct -> String.equal cf from_ref && String.equal ct to_ref
        | Some _, None | None, (Some _ | None) -> false
      in
      if not (matches && String.equal keeper diff.pd_keeper
              && String.equal from_ref diff.pd_from_turn_ref && String.equal to_ref diff.pd_to_turn_ref
              && same_preparations ks diff)
      then
        if pending_prompt_read ks.prompt_diff then
          { ks with prompt_diff = Observed.settle Observed.answer_not_ready ks.prompt_diff }
        else ks
      else
        {
          ks with
          prompt_diff =
            Observed.settle
              (Observed.answer ~observed_at (from_ref, to_ref, diff))
              ks.prompt_diff;
          prompt_capture_auth_denied = false;
          absent_prompt_diff_pair = None;
        })
    t

let apply_turn_transcript ~observed_at ~keeper ~turn_ref trs t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          turn_transcript =
            Observed.settle
              (Observed.answer ~observed_at (turn_ref, trs))
              ks.turn_transcript;
          absent_transcript_ref = None;
        })
    t

let apply_call_evidence ~observed_at ~keeper ~turn_ref rows t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          call_evidence =
            Observed.settle
              (Observed.answer ~observed_at (turn_ref, rows))
              ks.call_evidence;
          call_evidence_auth_denied = false;
          absent_call_evidence_ref = None;
        })
    t

let mark_call_evidence_denied ~at ~keeper ?turn_ref ~reason t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match (turn_ref, selected_turn_ref ks) with
        | Some tr, Some cur -> String.equal cur tr
        | None, _ | Some _, None -> true
      in
      if not matches then ks
      else
        {
          ks with
          call_evidence = Observed.failed ~reason ~retryable:false ~at;
          call_evidence_auth_denied = true;
        })
    t

let apply_tool_stats ~observed_at ~keeper stats t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        tool_stats = Observed.settle (Observed.answer ~observed_at stats) ks.tool_stats;
        tool_stats_absent = false;
      })
    t

let apply_tool_calls ~observed_at ~keeper page t =
  update_keeper ~keeper
    (fun ks ->
      let selected_call_idx =
        Text_util.clamp_index
          (List.length page.Wire_keeper_tool_calls.entries)
          ks.selected_call_idx
      in
      {
        ks with
        tool_calls = Observed.settle (Observed.answer ~observed_at page) ks.tool_calls;
        tool_calls_auth_denied = false;
        tool_calls_absent = false;
        selected_call_idx;
      })
    t

let mark_tool_calls_denied ~at ~keeper ~reason t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        tool_calls = Observed.failed ~reason ~retryable:false ~at;
        tool_calls_auth_denied = true;
      })
    t

let mark_tool_result_inflight ~keeper ~execution_id t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        tool_result_inflight =
          String_set.add execution_id ks.tool_result_inflight;
      })
    t

let binary_page_marker ~recorded_bytes ~total_bytes =
  let bytes = Int.max recorded_bytes total_bytes in
  Printf.sprintf "[binary/base64 · %dB]" bytes

let has_loaded_tool_result_page ~execution_id ks =
  match String_map.find_opt execution_id ks.tool_results with
  | Some
      (Observed.Value { data = Wire_keeper_tool_calls.Tool_result_page _; _ }) ->
      true
  | Some
      ( Observed.Value
          {
            data =
              ( Wire_keeper_tool_calls.Tool_result_pending
              | Wire_keeper_tool_calls.Tool_result_unavailable _ );
            _;
          }
      | Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) ->
      false
  | None -> (
      match ks.tool_result with
      | Observed.Value { data = stored_eid, res; _ } -> (
          match res with
          | Wire_keeper_tool_calls.Tool_result_page _ ->
              String.equal stored_eid execution_id
          | Wire_keeper_tool_calls.Tool_result_pending
          | Wire_keeper_tool_calls.Tool_result_unavailable _ ->
              false)
      | Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ->
          false)

let mark_tool_result_absent ~keeper ~execution_id t =
  update_keeper ~keeper
    (fun ks ->
      if has_loaded_tool_result_page ~execution_id ks then
        {
          ks with
          tool_result_inflight =
            String_set.remove execution_id ks.tool_result_inflight;
          tool_result_page_errors =
            String_map.add execution_id
              (Page_continuation_failed
                 { reason = "404 Not Found"; retryable = false })
              ks.tool_result_page_errors;
        }
      else
        let ks = put_tool_result_cache ~execution_id Observed.absent ks in
        let clear_legacy =
          match ks.tool_result with
          | Observed.Value { data = stored_eid, _; _ } ->
              String.equal stored_eid execution_id
          | Observed.Loading _ | Observed.Absent | Observed.Unreported
          | Observed.Failed _ -> (
              match selected_tool_call ks with
              | Some { execution_id = Some cur; _ } ->
                  String.equal cur execution_id
              | Some { execution_id = None; _ } | None -> false)
        in
        if clear_legacy then { ks with tool_result = Observed.absent } else ks)
    t

let store_initial_tool_result_failure ~at ~execution_id ~reason ~retryable ks =
  let ks =
    put_tool_result_cache ~execution_id
      (settle_failed ~reason ~retryable ~at
         (Option.value ~default:Observed.unreported
            (String_map.find_opt execution_id ks.tool_results)))
      ks
  in
  let matches =
    (match ks.tool_result with
    | Observed.Value { data = stored_eid, _; _ } ->
        String.equal stored_eid execution_id
    | Observed.Loading _ | Observed.Absent | Observed.Unreported
    | Observed.Failed _ ->
        false)
    ||
    match selected_tool_call ks with
    | Some { execution_id = Some cur; _ } -> String.equal cur execution_id
    | Some { execution_id = None; _ } | None -> true
  in
  if matches then
    { ks with tool_result = settle_failed ~reason ~retryable ~at ks.tool_result }
  else ks

let mark_tool_result_failed ~at ~keeper ~execution_id ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      if has_loaded_tool_result_page ~execution_id ks then
        {
          ks with
          tool_result_inflight =
            String_set.remove execution_id ks.tool_result_inflight;
          tool_result_page_errors =
            String_map.add execution_id
              (Page_continuation_failed { reason; retryable })
              ks.tool_result_page_errors;
        }
      else
        store_initial_tool_result_failure ~at ~execution_id ~reason ~retryable
          ks)
    t

let mark_tool_result_conflict ~at ~keeper ~execution_id ~reason t =
  update_keeper ~keeper
    (fun ks ->
      if has_loaded_tool_result_page ~execution_id ks then
        {
          ks with
          tool_result_inflight =
            String_set.remove execution_id ks.tool_result_inflight;
          tool_result_page_errors =
            String_map.add execution_id (Page_source_changed reason)
              ks.tool_result_page_errors;
        }
      else
        store_initial_tool_result_failure ~at ~execution_id ~reason
          ~retryable:true ks)
    t

let apply_tool_result ~observed_at ~keeper ~execution_id resp t =
  update_keeper ~keeper
    (fun ks ->
      let prev_opt =
        match String_map.find_opt execution_id ks.tool_results with
        | Some obs -> Observed.to_option obs
        | None -> (
            match Observed.to_option ks.tool_result with
            | Some (eid, prev) when String.equal eid execution_id -> Some prev
            | Some _ | None -> None)
      in
      let merged_opt =
        match (resp, prev_opt) with
        (* The source names one recording, so what was read past this page still
           stands. *)
        | ( Wire_keeper_tool_calls.Tool_result_page page
          , Some (Wire_keeper_tool_calls.Tool_result_page prev) )
          when page.offset = 0
               && String.equal page.source_id prev.source_id
               && page.next_offset < prev.next_offset ->
            Some (Wire_keeper_tool_calls.Tool_result_page prev)
        | ( Wire_keeper_tool_calls.Tool_result_page page
          , ( Some (Wire_keeper_tool_calls.Tool_result_page _)
            | Some Wire_keeper_tool_calls.Tool_result_pending
            | Some (Wire_keeper_tool_calls.Tool_result_unavailable _)
            | None ) )
          when page.offset = 0 ->
            if is_binary_encoding page.encoding then
              Some
                (Wire_keeper_tool_calls.Tool_result_page
                   {
                     page with
                     content =
                       binary_page_marker ~recorded_bytes:page.recorded_bytes
                         ~total_bytes:page.total_bytes;
                     eof = page.eof;
                     next_offset = page.next_offset;
                     encoding = "base64";
                   })
            else
              Some
                (Wire_keeper_tool_calls.Tool_result_page
                   {
                     page with
                     eof = page.eof || page.next_offset <= page.offset;
                   })
        | ( Wire_keeper_tool_calls.Tool_result_page page
          , Some (Wire_keeper_tool_calls.Tool_result_page prev) )
          when page.offset > 0
               && Int.equal page.offset prev.next_offset
               && String.equal page.source_id prev.source_id ->
            if is_binary_encoding page.encoding then
              if is_binary_encoding prev.encoding then
                Some (Wire_keeper_tool_calls.Tool_result_page prev)
              else
                Some
                  (Wire_keeper_tool_calls.Tool_result_page
                     {
                       page with
                       offset = prev.offset;
                       content =
                         prev.content ^ "\n\n"
                         ^ binary_page_marker ~recorded_bytes:page.recorded_bytes
                             ~total_bytes:page.total_bytes;
                       next_offset = Int.max prev.next_offset page.next_offset;
                       total_bytes = Int.max prev.total_bytes page.total_bytes;
                       recorded_bytes =
                         Int.max prev.recorded_bytes page.recorded_bytes;
                       eof = page.eof;
                       encoding = "base64";
                       is_error = prev.is_error || page.is_error;
                     })
            else if page.next_offset > prev.next_offset then
              Some
                (Wire_keeper_tool_calls.Tool_result_page
                   {
                     page with
                     offset = prev.offset;
                     content = prev.content ^ page.content;
                     next_offset = page.next_offset;
                     total_bytes = Int.max prev.total_bytes page.total_bytes;
                     recorded_bytes =
                       Int.max prev.recorded_bytes page.recorded_bytes;
                     eof = page.eof;
                     is_error = prev.is_error || page.is_error;
                   })
            else if page.eof && Int.equal page.next_offset prev.next_offset then
              Some
                (Wire_keeper_tool_calls.Tool_result_page
                   {
                     prev with
                     total_bytes = Int.max prev.total_bytes page.total_bytes;
                     recorded_bytes =
                       Int.max prev.recorded_bytes page.recorded_bytes;
                     eof = true;
                     is_error = prev.is_error || page.is_error;
                   })
            else
              (* Zero-progress or regressed next_offset: keep accumulated page without duplicating. *)
              Some (Wire_keeper_tool_calls.Tool_result_page prev)
        | ( Wire_keeper_tool_calls.Tool_result_page _
          , ( Some (Wire_keeper_tool_calls.Tool_result_page _)
            | Some Wire_keeper_tool_calls.Tool_result_pending
            | Some (Wire_keeper_tool_calls.Tool_result_unavailable _)
            | None ) ) ->
            (* Orphan or mismatched offset > 0 slice: never store headless bytes. *)
            None
        | ( ( Wire_keeper_tool_calls.Tool_result_pending
            | Wire_keeper_tool_calls.Tool_result_unavailable _ )
          , ( Some (Wire_keeper_tool_calls.Tool_result_page _)
            | Some Wire_keeper_tool_calls.Tool_result_pending
            | Some (Wire_keeper_tool_calls.Tool_result_unavailable _)
            | None ) ) ->
            Some resp
      in
      match merged_opt with
      | None ->
          {
            ks with
            tool_result_inflight =
              String_set.remove execution_id ks.tool_result_inflight;
          }
      | Some merged_resp ->
          let ks =
            put_tool_result_cache ~execution_id
              (Observed.settle
                 (Observed.answer ~observed_at merged_resp)
                 (Option.value ~default:Observed.unreported
                    (String_map.find_opt execution_id ks.tool_results)))
              ks
          in
          let matches =
            match selected_tool_call ks with
            | Some { execution_id = Some cur; _ } -> String.equal cur execution_id
            | Some { execution_id = None; _ } | None -> true
          in
          if not matches then { ks with tool_result_auth_denied = false }
          else
            {
              ks with
              tool_result =
                Observed.settle
                  (Observed.answer ~observed_at (execution_id, merged_resp))
                  ks.tool_result;
              tool_result_auth_denied = false;
            })
    t

(* A newer page the reader stepped back from is read again on the way back. *)
let mark_flow_pages_stale ks =
  {
    ks with
    flow_generation = ks.flow_generation + 1;
    turn_flow = Observed.invalidate ks.turn_flow;
    newer_flow_pages =
      List.map
        (fun (cursor, page) -> (cursor, Observed.invalidate page))
        ks.newer_flow_pages;
    absent_turn_flow_ref = None;
  }

let mark_stale_all t =
  {
    by_keeper =
      String_map.map
        (fun ks ->
          {
            (mark_flow_pages_stale ks) with
            causal_waterfall = Observed.invalidate ks.causal_waterfall;
            causal_waterfall_auth_denied = false;
            turn_records = Observed.invalidate ks.turn_records;
            provider_input = Observed.invalidate ks.provider_input;
            provider_input_auth_denied = false;
            part_content = Observed.invalidate ks.part_content;
            cache_outcome = Observed.invalidate ks.cache_outcome;
            next_request = Observed.invalidate ks.next_request;
            prompt_captures = Observed.invalidate ks.prompt_captures;
            prompt_captures_absent = false;
            prompt_capture_auth_denied = false;
            prompt_capture = Observed.invalidate ks.prompt_capture;
            absent_prompt_capture_ref = None;
            prompt_diff = Observed.invalidate ks.prompt_diff;
            absent_prompt_diff_pair = None;
            turn_transcript = Observed.invalidate ks.turn_transcript;
            call_evidence = Observed.invalidate ks.call_evidence;
            call_evidence_auth_denied = false;
            checkpoints = Observed.invalidate ks.checkpoints;
            checkpoints_auth_denied = false;
            checkpoints_absent = false;
            operator_note = Observed.invalidate ks.operator_note;
            operator_note_absent = false;
            tool_stats = Observed.invalidate ks.tool_stats;
            tool_calls = Observed.invalidate ks.tool_calls;
            tool_calls_auth_denied = false;
            tool_result = Observed.invalidate ks.tool_result;
            tool_results = String_map.map Observed.invalidate ks.tool_results;
            tool_result_inflight = String_set.empty;
            tool_result_page_errors = String_map.empty;
            tool_result_auth_denied = false;
            metrics = Observed.invalidate ks.metrics;
            sandbox_logs = Observed.invalidate ks.sandbox_logs;
            oauth_attached = Observed.invalidate ks.oauth_attached;
            oauth_auth_denied = false;
            github_identity = Observed.invalidate ks.github_identity;
            github_auth_denied = false;
          })
        t.by_keeper;
    oauth_providers = Observed.invalidate t.oauth_providers;
  }

let close_opened t = { t with by_keeper = String_map.map reset_flow_pages t.by_keeper }

let mark_keeper_context_stale ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      {
        (mark_flow_pages_stale ks) with
        causal_waterfall =
          (if ks.causal_waterfall_auth_denied then ks.causal_waterfall
           else Observed.invalidate ks.causal_waterfall);
        turn_records = Observed.invalidate ks.turn_records;
        next_request = Observed.invalidate ks.next_request;
        next_request_absent = false;
        prompt_captures =
          (if ks.prompt_capture_auth_denied then ks.prompt_captures
           else Observed.invalidate ks.prompt_captures);
        prompt_captures_absent = false;
        prompt_capture =
          (if ks.prompt_capture_auth_denied then ks.prompt_capture
           else Observed.invalidate ks.prompt_capture);
        absent_prompt_capture_ref = None;
        prompt_diff =
          (if ks.prompt_capture_auth_denied then ks.prompt_diff
           else Observed.invalidate ks.prompt_diff);
        absent_prompt_diff_pair = None;
        checkpoints =
          (if ks.checkpoints_auth_denied then ks.checkpoints
           else Observed.invalidate ks.checkpoints);
        checkpoints_absent = false;
        operator_note = Observed.invalidate ks.operator_note;
        operator_note_absent = false;
        tool_stats = Observed.invalidate ks.tool_stats;
        tool_calls = Observed.invalidate ks.tool_calls;
      })
    t

let mark_keeper_tool_calls_stale ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        tool_stats = Observed.invalidate ks.tool_stats;
        tool_calls = Observed.invalidate ks.tool_calls;
        call_evidence = Observed.invalidate ks.call_evidence;
      })
    t

(* Turns the metrics stale for the named Keeper, or for every Keeper when none
   is named. A Keeper without an entry stays without one. *)
let mark_metrics_stale ?keeper t =
  let stale ks = { ks with metrics = Observed.invalidate ks.metrics } in
  let by_keeper =
    match keeper with
    | None -> String_map.map stale t.by_keeper
    | Some name -> String_map.update name (Option.map stale) t.by_keeper
  in
  { t with by_keeper }

let flow_request_current ~keeper ~turn_ref ~generation t =
  let ks = get_keeper ~keeper t in
  Int.equal ks.flow_generation generation && equal_context_subtab ks.subtab Ctx_flow
  && Option.equal String.equal (selected_turn_ref ks) (Some turn_ref)

let restart_turn_flow ~keeper t = update_keeper ~keeper reset_flow_pages t

let move_flow_page ~keeper ~older t =
  update_keeper ~keeper (fun ks ->
    if older then
      match turn_flow_for_selected_turn ks with
      | Some { older_cursor = Some cursor; _ } when Some cursor <> ks.flow_cursor ->
        { ks with flow_cursor = Some cursor; newer_flow_pages = (ks.flow_cursor, ks.turn_flow) :: ks.newer_flow_pages;
                  flow_generation = ks.flow_generation + 1; turn_flow = Observed.unreported;
                  absent_turn_flow_ref = None; scroll_offset = 0 }
      | Some _ | None -> ks
    else
      match ks.newer_flow_pages with
      | [] -> ks
      | (cursor, page) :: rest ->
        { ks with flow_cursor = cursor; newer_flow_pages = rest; flow_generation = ks.flow_generation + 1;
                  turn_flow = page; absent_turn_flow_ref = None; scroll_offset = 0 }) t

let apply_turn_flow ~observed_at ~keeper ~turn_ref flow t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          turn_flow =
            Observed.settle (Observed.answer ~observed_at (turn_ref, flow)) ks.turn_flow;
          absent_turn_flow_ref = None;
        })
    t

let mark_turn_flow_absent ~keeper ~turn_ref t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          turn_flow = Observed.absent;
          absent_turn_flow_ref = Some turn_ref;
        })
    t

let mark_turn_flow_failed ~at ~keeper ~turn_ref ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        match selected_turn_ref ks with
        | Some cur -> String.equal cur turn_ref
        | None -> true
      in
      if not matches then ks
      else
        {
          ks with
          turn_flow = settle_failed ~reason ~retryable ~at ks.turn_flow;
        })
    t

let apply_checkpoints ~observed_at ~keeper inv t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        checkpoints = Observed.settle (Observed.answer ~observed_at inv) ks.checkpoints;
        checkpoints_auth_denied = false;
        checkpoints_absent = false;
      })
    t

let mark_checkpoints_denied ~at ~keeper ~reason t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        checkpoints = Observed.failed ~reason ~retryable:false ~at;
        checkpoints_auth_denied = true;
        checkpoints_absent = false;
      })
    t

let mark_checkpoints_absent ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        checkpoints = Observed.absent;
        checkpoints_absent = true;
      })
    t

let mark_checkpoints_failed ~at ~keeper ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      { ks with checkpoints = settle_failed ~reason ~retryable ~at ks.checkpoints })
    t

let flow_estimated_rows ks =
  let turn_rows =
    match selected_turn_entry ks with
    | None -> 1
    | Some entry ->
        let r = entry.record in
        let base_rows = 4 in
        let flow_rows =
          match turn_flow_for_selected_turn ks with
          | None -> if ks.newer_flow_pages = [] then 1 else 2
          | Some flow ->
              let intake_n =
                match flow.intake with
                | Wire_turn_records.Intake_observed { sources; _ } ->
                    let shown = Int.min 8 (List.length sources) in
                    1 + shown + if List.length sources > 8 then 1 else 0
                | Wire_turn_records.Intake_not_recorded _
                | Wire_turn_records.Intake_unavailable _
                | Wire_turn_records.Intake_ambiguous _ ->
                    1
              in
              let outcomes_n =
                match flow.outcomes with
                | Wire_turn_records.Outcomes_observed { sources; _ } ->
                    let shown = Int.min 6 (List.length sources) in
                    1 + shown + if List.length sources > 6 then 1 else 0
                | Wire_turn_records.Outcomes_unavailable _ -> 1
              in
              let ev_n =
                if flow.events = [] then 0
                else 1 + List.length flow.events
              in
              let pager = if Option.is_some flow.older_cursor || ks.newer_flow_pages <> [] then 1 else 0 in
              intake_n + outcomes_n + ev_n + pager
        in
        let obs_rows =
          if r.request_observations = [] then 0
          else 1 + List.length r.request_observations
        in
        let call_rows =
          match call_evidence_for_selected_turn ks with
          | Some calls when calls <> [] ->
              let shown = Int.min 16 (List.length calls) in
              1 + shown + if List.length calls > 16 then 1 else 0
          | Some _ | None -> 0
        in
        let diff_rows =
          match entry.diff_vs_prev with
          | Some d
            when d.added <> [] || d.removed <> [] || d.changed <> [] ->
              1 + List.length d.added + List.length d.removed
              + List.length d.changed
          | Some _ | None -> 0
        in
        base_rows + flow_rows + obs_rows + call_rows + diff_rows
  in
  let mos_rows =
    match Observed.to_option ks.turn_records with
    | Some { memory_os = Some mo; _ } ->
        let shown = Int.min 5 (List.length mo.facts) in
        2 + List.length mo.read_errors + shown
        + if List.length mo.facts > 5 then 1 else 0
    | Some { memory_os = None; _ } | None -> 0
  in
  let ckpt_rows =
    let inv_n =
      match ks.checkpoints with
      | Observed.Value { data = inv; _ } ->
          let shown_h = Int.min 4 (List.length inv.history) in
          let shown_e = Int.min 3 (List.length inv.history_errors) in
          1 + shown_h
          + (if List.length inv.history > 4 then 1 else 0)
          + shown_e
          + if List.length inv.history_errors > 3 then 1 else 0
      | Observed.Loading _ | Observed.Failed _ | Observed.Absent
      | Observed.Unreported ->
          1
    in
    let purge_n = match ks.last_purge_preview with Some _ -> 1 | None -> 0 in
    let note_n = 1 in
    let ctl_strip_n = 1 in
    1 + inv_n + purge_n + note_n + ctl_strip_n
  in
  turn_rows + mos_rows + ckpt_rows

let apply_purge_result ~observed_at ~keeper (res : Wire_keeper_checkpoints.checkpoint_purge_result) t =
  update_keeper ~keeper
    (fun ks ->
      let checkpoints =
        match res.inventory with
        | Some inv -> Observed.settle (Observed.answer ~observed_at inv) ks.checkpoints
        | None -> ks.checkpoints
      in
      { ks with checkpoints; last_purge_preview = Some res })
    t

let last_operator_note = function
  | Observed.Value _ as note -> Observed.invalidate note
  | Observed.Absent | Observed.Unreported | Observed.Failed _ | Observed.Loading _ ->
      Observed.unreported

let start_operator_note_write ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      let operator_note_writes =
        match ks.operator_note_writes with
        | No_note_writes -> One_note_write
        | One_note_write -> Overlapping_note_writes 2
        | Overlapping_note_writes pending -> Overlapping_note_writes (pending + 1)
      in
      let operator_note = last_operator_note ks.operator_note in
      { ks with operator_note_writes; operator_note; operator_note_absent = false })
    t

(* With overlapping writes, the order of HTTP receipts does not establish which
   note the server stored last. The last receipt releases one fresh read. *)
let settle_operator_note_write ~now ~reread ~keeper t =
  let ks = get_keeper ~keeper t in
  let operator_note_writes, settlement =
    match ks.operator_note_writes with
    | One_note_write -> No_note_writes, Isolated_note_write
    | No_note_writes | Overlapping_note_writes 1 -> No_note_writes, Reread_note
    | Overlapping_note_writes pending -> Overlapping_note_writes (pending - 1), Await_note_writes
  in
  let operator_note =
    match settlement, ks.operator_note with
    | (Isolated_note_write | Await_note_writes), note -> note
    | Reread_note, note ->
        (* Our write changed the note, and [reread] overtakes any read already
           out: [operator_note_read_after] drops that read's answer. *)
        Observed.supersede reread (Observed.invalidate note)
  in
  let operator_note_read_after = Clock.Mono.max ks.operator_note_read_after now in
  let t =
    update_keeper ~keeper
      (fun ks ->
        { ks with operator_note_writes; operator_note_read_after; operator_note;
                  operator_note_absent = ks.operator_note_absent && settlement = Isolated_note_write })
      t
  in
  t, settlement

let apply_operator_note ~observed_at ~requested_at ~keeper note t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        operator_note =
          Observed.settle (Observed.answer ~observed_at note) ks.operator_note;
        operator_note_absent = false;
        operator_note_read_after = Clock.Mono.max ks.operator_note_read_after requested_at;
      })
    t

let mark_operator_note_absent ~requested_at ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        operator_note = Observed.absent;
        operator_note_absent = true;
        operator_note_read_after = Clock.Mono.max ks.operator_note_read_after requested_at;
      })
    t

let mark_operator_note_failed ~at ~requested_at ~keeper ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      { ks with operator_note =
                  Observed.settle (Observed.answer_failed (Observed.failure ~reason ~retryable ~at)) ks.operator_note;
                operator_note_absent = false;
                operator_note_read_after = Clock.Mono.max ks.operator_note_read_after requested_at })
    t

let equal_logs_subview a b =
  match a, b with
  | Logs_metrics, Logs_metrics | Logs_sandbox, Logs_sandbox -> true
  | Logs_metrics, Logs_sandbox | Logs_sandbox, Logs_metrics -> false

let toggle_logs_subview ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      let logs_subview =
        match ks.logs_subview with
        | Logs_metrics -> Logs_sandbox
        | Logs_sandbox -> Logs_metrics
      in
      { ks with logs_subview; logs_scroll_offset = 0 })
    t

let move_logs_scroll ~keeper ?(max_scroll = 0) ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let logs_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
          (ks.logs_scroll_offset + delta)
      in
      { ks with logs_scroll_offset })
    t

let apply_metrics ~observed_at ~keeper snap t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        metrics = Observed.settle (Observed.answer ~observed_at snap) ks.metrics;
      })
    t

let mark_metrics_failed ~at ~keeper ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks -> { ks with metrics = settle_failed ~reason ~retryable ~at ks.metrics })
    t

let apply_sandbox_logs ~observed_at ~keeper logs t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        sandbox_logs =
          Observed.settle (Observed.answer ~observed_at logs) ks.sandbox_logs;
      })
    t

let mark_sandbox_logs_failed ~at ~keeper ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      { ks with sandbox_logs = settle_failed ~reason ~retryable ~at ks.sandbox_logs })
    t

let apply_oauth_providers ~observed_at snap t =
  {
    t with
    oauth_providers =
      Observed.settle (Observed.answer ~observed_at snap) t.oauth_providers;
  }

let apply_oauth_attached_tools ~observed_at ~keeper snap t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        oauth_attached =
          Observed.settle (Observed.answer ~observed_at snap) ks.oauth_attached;
        oauth_auth_denied = false;
      })
    t

let mark_oauth_denied ~at ~keeper ~reason t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        oauth_attached = Observed.failed ~reason ~retryable:false ~at;
        oauth_auth_denied = true;
      })
    t

let no_oauth_reads = { window_end_ns = None; retry_at_ns = None; failed_reads = 0 }

let set_oauth_pending_login ~keeper res t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        oauth_pending_login =
          Option.map (fun login -> { login; reads = no_oauth_reads }) res;
        oauth_attempt_status =
          (match res with Some _ -> None | None -> ks.oauth_attempt_status);
      })
    t

let update_oauth_reads ~keeper f t =
  update_keeper ~keeper
    (fun ks ->
      match ks.oauth_pending_login with
      | Some pending ->
          { ks with oauth_pending_login = Some { pending with reads = f pending.reads } }
      | None -> ks)
    t

(* A read that answers ends the failure run and its retry. *)
let set_oauth_attempt_status ~keeper status t =
  update_keeper ~keeper (fun ks -> { ks with oauth_attempt_status = status }) t
  |> update_oauth_reads ~keeper (fun reads ->
         { reads with retry_at_ns = None; failed_reads = 0 })

let is_oauth_attempt_settled kind =
  match Wire_keeper_oauth.classify_oauth_attempt_kind kind with
  | Wire_keeper_oauth.Oauth_completed
  | Wire_keeper_oauth.Oauth_settled_other ->
      true
  | Wire_keeper_oauth.Oauth_active | Wire_keeper_oauth.Oauth_other _ ->
      false

(* The server announces every change of a Keeper's login attempts except
   the end of the consent window, so the attempt is read on that
   announcement, after a reconnect that may have dropped one, at the window's
   end, and again after a failed read. *)
let oauth_status_retry_s = 2.0
let oauth_status_retry_max_s = 30.0

let mono_ns_after ~now after_s = Clock.Mono.to_ns (Clock.Mono.after_s now (Float.max 0.0 after_s))

let arm_oauth_window_end ~now ~keeper ~after_s t =
  update_oauth_reads ~keeper
    (fun reads -> { reads with window_end_ns = Some (mono_ns_after ~now after_s) })
    t

(* 2, 4, 8, 16, then 30 seconds. Every failure owes a read, so a login is
   never left without one while it is pending: a read at the window's end
   that fails is retried like any other. *)
let oauth_retry_delay_s failed_reads =
  Float.min oauth_status_retry_max_s (Float.ldexp oauth_status_retry_s (failed_reads - 1))

let record_oauth_read_error ~now ~keeper t =
  update_oauth_reads ~keeper
    (fun reads ->
      let failed_reads = reads.failed_reads + 1 in
      { reads with
        failed_reads;
        retry_at_ns = Some (mono_ns_after ~now (oauth_retry_delay_s failed_reads)) })
    t

(* The earlier of the window's end and the retry; either may be absent. *)
let next_oauth_read_ns (reads : oauth_reads) =
  match reads.window_end_ns, reads.retry_at_ns with
  | Some window_end, Some retry_at -> Some (Int64.min window_end retry_at)
  | (Some _ as only), None | None, (Some _ as only) -> only
  | None, None -> None

let pending_oauth_reads ?keeper t =
  String_map.fold
    (fun name (ks : keeper_state) acc ->
      let named = Option.fold ~none:true ~some:(String.equal name) keeper in
      match ks.oauth_pending_login with
      | Some { login = Wire_keeper_oauth.Oauth_login_exchange ex; _ } when named ->
          (name, ex.provider, ex.attempt_id) :: acc
      | Some { login = Wire_keeper_oauth.Oauth_login_exchange _ | Oauth_login_direct _; _ }
      | None -> acc)
    t.by_keeper []
  |> List.rev

let take_due_oauth_reads ~now t =
  let now_ns = Clock.Mono.to_ns now in
  let due =
    String_map.fold
      (fun name (ks : keeper_state) acc ->
        match ks.oauth_pending_login with
        | Some { login = Wire_keeper_oauth.Oauth_login_exchange ex; reads } -> (
            match next_oauth_read_ns reads with
            | Some deadline when Int64.compare now_ns deadline >= 0 ->
                (name, ex.provider, ex.attempt_id) :: acc
            | Some _ | None -> acc)
        | Some { login = Wire_keeper_oauth.Oauth_login_direct _; _ } | None -> acc)
      t.by_keeper []
    |> List.rev
  in
  let passed = function
    | Some deadline when Int64.compare now_ns deadline >= 0 -> None
    | (Some _ | None) as deadline -> deadline
  in
  let spend t (keeper, _, _) =
    update_oauth_reads ~keeper
      (fun reads ->
        { reads with
          window_end_ns = passed reads.window_end_ns;
          retry_at_ns = passed reads.retry_at_ns })
      t
  in
  (List.fold_left spend t due, due)

let next_oauth_read_deadline_ns t =
  String_map.fold
    (fun _keeper (ks : keeper_state) acc ->
      match ks.oauth_pending_login with
      | Some { login = Wire_keeper_oauth.Oauth_login_exchange _; reads } -> (
          match next_oauth_read_ns reads, acc with
          | Some deadline, Some cur -> Some (Int64.min deadline cur)
          | (Some _ as only), None | None, (Some _ as only) -> only
          | None, None -> None)
      | Some { login = Wire_keeper_oauth.Oauth_login_direct _; _ } | None -> acc)
    t.by_keeper None

let apply_github_identity ~observed_at ~keeper obs t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        github_identity =
          Observed.settle (Observed.answer ~observed_at obs) ks.github_identity;
        github_auth_denied = false;
      })
    t

let mark_github_denied ~at ~keeper ~reason t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        github_identity = Observed.failed ~reason ~retryable:false ~at;
        github_auth_denied = true;
      })
    t

(* The address ends where its line does. The next line can come in the same
   piece. *)
let extract_device_url text =
  String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c) text
  |> String.split_on_char ' '
  |> List.find_map External_url.of_string

let is_device_code_token tok =
  let s =
    String.trim (String.map (function '\r' | '\n' | '.' | ',' -> ' ' | c -> c) tok)
  in
  String.length s = 9 && Char.equal s.[4] '-'
  &&
  let is_alnum c = (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') in
  is_alnum s.[0] && is_alnum s.[1] && is_alnum s.[2] && is_alnum s.[3]
  && is_alnum s.[5] && is_alnum s.[6] && is_alnum s.[7] && is_alnum s.[8]

let extract_device_code text =
  let normalized =
    String.map (function '\n' | '\r' | '\t' | ':' -> ' ' | c -> c) text
  in
  let tokens = String.split_on_char ' ' normalized in
  List.find_opt is_device_code_token tokens |> Option.map String.trim

let start_github_login ~keeper t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        github_login = { empty_github_login with running = true };
      })
    t

let append_github_login_output ~keeper ~line t =
  update_keeper ~keeper
    (fun ks ->
      let gl = ks.github_login in
      let device_url =
        match gl.device_url with
        | Some _ as u -> u
        | None -> extract_device_url line
      in
      let device_code =
        match gl.device_code with
        | Some _ as c -> c
        | None -> extract_device_code line
      in
      let trimmed = String.trim line in
      let lines =
        if String.equal trimmed "" then gl.output_lines
        else
          let next = gl.output_lines @ [ trimmed ] in
          if List.length next > 20 then List.tl next else next
      in
      {
        ks with
        github_login =
          { gl with device_url; device_code; output_lines = lines };
      })
    t

let finish_github_login ~keeper ~error t =
  update_keeper ~keeper
    (fun ks ->
      {
        ks with
        github_login = { ks.github_login with running = false; error };
      })
    t

let pin_causal_turn_ref ~keeper turn_ref_opt t =
  let normalized =
    match turn_ref_opt with
    | Some tr ->
        let trimmed = String.trim tr in
        if String.equal trimmed "" then None else Some trimmed
    | None -> None
  in
  update_keeper ~keeper
    (fun ks ->
      let prev_causal_ref = active_causal_turn_ref ks in
      let prev_turn_ref = selected_turn_ref ks in
      let synced_idx =
        match (normalized, Observed.to_option ks.turn_records) with
        | Some tr, Some page -> (
            match index_of_turn_ref tr page.entries with
            | Some idx -> idx
            | None -> ks.selected_turn_idx)
        | (Some _ | None), (Some _ | None) -> ks.selected_turn_idx
      in
      let ks1 =
        {
          ks with
          pinned_causal_turn_ref = normalized;
          selected_turn_idx = synced_idx;
        }
      in
      let next_causal_ref = active_causal_turn_ref ks1 in
      let next_turn_ref = selected_turn_ref ks1 in
      let ks2 =
        if Option.equal String.equal prev_turn_ref next_turn_ref then ks1
        else
          reset_turn_scoped_slots ~prev_causal_ref
            {
              ks1 with
              selected_part_idx = 0;
              selected_block_idx = 0;
              scroll_offset = 0;
            }
      in
      if Option.equal String.equal prev_causal_ref next_causal_ref then ks2
      else
        let matches_slot =
          slot_matches_turn_ref next_causal_ref ks2.causal_waterfall
        in
        {
          ks2 with
          causal_waterfall =
            (if matches_slot then ks2.causal_waterfall
             else Observed.unreported);
          causal_waterfall_generation =
            (if matches_slot then ks2.causal_waterfall_generation
             else ks2.causal_waterfall_generation + 1);
          causal_waterfall_auth_denied = false;
          causal_waterfall_scroll_offset =
            (if matches_slot then ks2.causal_waterfall_scroll_offset else 0);
        })
    t

let clear_pinned_causal_turn_refs ?except_keeper t =
  {
    t with
    by_keeper =
      String_map.mapi
        (fun keeper ks ->
          let skip =
            Option.is_none ks.pinned_causal_turn_ref
            || Option.equal String.equal except_keeper (Some keeper)
          in
          if skip then ks
          else
            let prev_causal_ref = active_causal_turn_ref ks in
            let ks1 = { ks with pinned_causal_turn_ref = None } in
            let next_causal_ref = active_causal_turn_ref ks1 in
            if Option.equal String.equal prev_causal_ref next_causal_ref then
              ks1
            else
              let matches_slot =
                slot_matches_turn_ref next_causal_ref ks1.causal_waterfall
              in
              {
                ks1 with
                causal_waterfall =
                  (if matches_slot then ks1.causal_waterfall
                   else Observed.unreported);
                causal_waterfall_generation =
                  (if matches_slot then ks1.causal_waterfall_generation
                   else ks1.causal_waterfall_generation + 1);
                causal_waterfall_auth_denied = false;
                causal_waterfall_scroll_offset =
                  (if matches_slot then ks1.causal_waterfall_scroll_offset
                   else 0);
              })
        t.by_keeper;
  }

let causal_waterfall_for_selected_turn ks =
  match (active_causal_turn_ref ks, Observed.to_option ks.causal_waterfall) with
  | Some tr, Some (stored_tr, wf) when String.equal tr stored_tr -> Some wf
  | Some _, Some _ | Some _, None | None, (Some _ | None) -> None

let next_causal_waterfall_generation ks = ks.causal_waterfall_generation + 1

let reserve_causal_waterfall ~keeper ~turn_ref ~generation ~read t =
  let ks = get_keeper ~keeper t in
  if
    generation <= ks.causal_waterfall_generation
    || not (Option.equal String.equal (Some turn_ref) (active_causal_turn_ref ks))
  then t
  else
    update_keeper ~keeper
      (fun ks ->
        let base =
          if slot_matches_turn_ref (Some turn_ref) ks.causal_waterfall then
            ks.causal_waterfall
          else Observed.unreported
        in
        {
          ks with
          causal_waterfall_generation = generation;
          causal_waterfall = Observed.supersede read base;
        })
      t

let has_outstanding_causal_read = function
  | Observed.Loading _ | Observed.Value { reading = Observed.Reading _; _ } ->
      true
  | Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ }
  | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
      false

let causal_waterfall_request_current ~keeper ~turn_ref ~generation t =
  let ks = get_keeper ~keeper t in
  Int.equal generation ks.causal_waterfall_generation
  && Option.equal String.equal (Some turn_ref) (active_causal_turn_ref ks)
  && has_outstanding_causal_read ks.causal_waterfall

let apply_causal_waterfall ~observed_at ~keeper ~turn_ref
    (wf : Wire_causal_waterfall.waterfall) t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        Option.equal String.equal (active_causal_turn_ref ks) (Some turn_ref)
      in
      if not matches then ks
      else
        let same_turn =
          slot_matches_turn_ref (Some turn_ref) ks.causal_waterfall
        in
        {
          ks with
          causal_waterfall =
            Observed.settle
              (Observed.answer ~observed_at (turn_ref, wf))
              ks.causal_waterfall;
          causal_waterfall_auth_denied = false;
          causal_waterfall_scroll_offset =
            (if same_turn then ks.causal_waterfall_scroll_offset else 0);
        })
    t

let mark_causal_waterfall_denied ~at ~keeper ~turn_ref ~reason t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        Option.equal String.equal (active_causal_turn_ref ks) (Some turn_ref)
      in
      if not matches then ks
      else
        {
          ks with
          causal_waterfall = Observed.failed ~reason ~retryable:false ~at;
          causal_waterfall_auth_denied = true;
          causal_waterfall_scroll_offset = 0;
        })
    t

let mark_causal_waterfall_failed ~at ~keeper ~turn_ref ~reason ~retryable t =
  update_keeper ~keeper
    (fun ks ->
      let matches =
        Option.equal String.equal (active_causal_turn_ref ks) (Some turn_ref)
      in
      if not matches then ks
      else
        {
          ks with
          causal_waterfall =
            settle_failed ~reason ~retryable ~at ks.causal_waterfall;
        })
    t

let clear_causal_waterfalls t =
  {
    t with
    by_keeper =
      String_map.map
        (fun ks ->
          {
            ks with
            causal_waterfall = Observed.unreported;
            causal_waterfall_generation = ks.causal_waterfall_generation + 1;
            causal_waterfall_auth_denied = false;
            causal_waterfall_scroll_offset = 0;
            pinned_causal_turn_ref = None;
          })
        t.by_keeper;
  }

let clear_epoch_logins t =
  {
    t with
    by_keeper =
      String_map.map
        (fun ks ->
          { ks with
            causal_waterfall = Observed.unreported;
            causal_waterfall_generation = ks.causal_waterfall_generation + 1;
            causal_waterfall_auth_denied = false;
            causal_waterfall_scroll_offset = 0;
            pinned_causal_turn_ref = None;
            oauth_pending_login = None;
            oauth_attempt_status = None;
            github_login = { ks.github_login with running = false };
            tool_result_inflight = String_set.empty;
            operator_note = last_operator_note ks.operator_note;
            operator_note_absent = false;
            operator_note_writes = No_note_writes;
            operator_note_read_after = Clock.Mono.zero })
        t.by_keeper;
  }

let equal_identity_row a b =
  match (a, b) with
  | Identity_row_service x, Identity_row_service y -> String.equal x y
  | Identity_row_account x, Identity_row_account y ->
      String.equal x.provider y.provider && String.equal x.account y.account
  | Identity_row_github, Identity_row_github -> true
  | Identity_row_service _, (Identity_row_account _ | Identity_row_github)
  | Identity_row_account _, (Identity_row_service _ | Identity_row_github)
  | Identity_row_github, (Identity_row_service _ | Identity_row_account _) ->
      false

let identity_row_index ~rows selected =
  match selected with
  | None -> ( match rows with [] -> None | _ :: _ -> Some 0)
  | Some row ->
      let rec go i = function
        | [] -> None
        | r :: rest -> if equal_identity_row r row then Some i else go (i + 1) rest
      in
      go 0 rows

let move_identity_selection ~keeper ~rows ?(max_scroll = 0) ~delta t =
  update_keeper ~keeper
    (fun ks ->
      match identity_row_index ~rows ks.identity_selected with
      | Some current ->
          let next = Text_util.clamp_index (List.length rows) (current + delta) in
          {
            ks with
            identity_selected = List.nth_opt rows next;
            identity_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
                (ks.identity_scroll_offset + delta);
          }
      (* The selected row went: a key lands on the first row, and the view
         goes back to the top where that row is. *)
      | None -> { ks with identity_selected = List.nth_opt rows 0; identity_scroll_offset = 0 })
    t

let select_identity_row ~keeper row t =
  update_keeper ~keeper (fun ks -> { ks with identity_selected = Some row }) t

let move_identity_scroll ~keeper ?(max_scroll = 0) ~delta t =
  update_keeper ~keeper
    (fun ks ->
      let identity_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
          (ks.identity_scroll_offset + delta)
      in
      { ks with identity_scroll_offset })
    t
