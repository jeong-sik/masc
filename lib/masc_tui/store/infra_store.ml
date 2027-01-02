open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_ui

module String_map = Map.Make (String)

let max_logs = 512
let max_activity = 256

type activity_kind =
  | Activity_tool_call
  | Activity_turn_complete
  | Activity_agent_core
  | Activity_other
  | Activity_stream_gap

type activity_row = {
  at_unix : float;
  kind : activity_kind;
  keeper : string option;
  summary : string;
  detail : string option;
}

type repo_activity = {
  repo_id : string;
  activity : Wire_infra.repository_activity Observed.t;
}

type activity_source_filter =
  | Source_all
  | Source_logs
  | Source_events

type timeline_entry =
  | Entry_log of Wire_infra.system_log_entry
  | Entry_event of activity_row
module String_set = Set.Make (String)

type level_logs = {
  level : Wire_infra.log_level;
  lines : Wire_infra.system_log_entry list;
}

type code_right_mode =
  | Code_file
  | Code_search_results
  | Code_lsp_results
  | Code_git_status
  | Code_git_branches
  | Code_git_worktrees
  | Code_git_blame
  | Code_git_log
  | Code_review

(* A name on the file cursor's line and which start of it the language
   server is to be asked about. *)
type name_pick = { name : string; occurrence : int }

type name_picker = {
  line : int;  (** From 1: the cursor's line when the list opened. *)
  revision : string;
  names : name_pick list;
  selected : int;
}

type code_state = {
  scope : Wire_infra.workspace_scope;
  expanded_dirs : String_set.t;
  children_by_dir : Wire_infra.workspace_tree_node list String_map.t;
  tree_loaded : bool;
  tree_selected_index : int;
  tree_scroll_offset : int;
  right_mode : code_right_mode;
  active_file_path : string option;
  open_file :
    (Wire_infra.workspace_scope * string * Wire_infra.workspace_file_content)
    Observed.t;
  file_scroll_offset : int;
  file_cursor_line : int;
  pending_jump_line : (string * int) option;
  files_catalog :
    (Wire_infra.workspace_scope * Wire_infra.workspace_files_catalog) Observed.t;
  search_result :
    (Wire_infra.workspace_scope * Wire_infra.workspace_search_result) Observed.t;
  search_selected_index : int;
  active_search_query : string option;
  lsp_asked : Wire_infra.lsp_ask option;
  lsp_answer : Wire_infra.lsp_answer Observed.t;
  lsp_selected_index : int;
  name_picker : name_picker option;
  git_status :
    (Wire_infra.workspace_scope * Wire_infra.git_status_snapshot) Observed.t;
  git_branches :
    (Wire_infra.workspace_scope * Wire_infra.git_branch_entry list) Observed.t;
  git_worktrees :
    (Wire_infra.workspace_scope * Wire_infra.git_worktree_entry list) Observed.t;
  git_blame :
    (Wire_infra.workspace_scope * string * Wire_infra.git_blame_entry list)
    Observed.t;
  git_log :
    (Wire_infra.workspace_scope * string * Wire_infra.git_log_commit list)
    Observed.t;
  git_diff :
    (Wire_infra.workspace_scope * string * Wire_infra.git_diff_snapshot)
    Observed.t;
  git_scroll_offset : int;
}

let empty_code_state =
  {
    scope = Wire_infra.Ws_project;
    expanded_dirs = String_set.singleton "";
    children_by_dir = String_map.empty;
    tree_loaded = false;
    tree_selected_index = 0;
    tree_scroll_offset = 0;
    right_mode = Code_file;
    active_file_path = None;
    open_file = Observed.absent;
    file_scroll_offset = 0;
    file_cursor_line = 0;
    pending_jump_line = None;
    files_catalog = Observed.unreported;
    search_result = Observed.absent;
    search_selected_index = 0;
    active_search_query = None;
    lsp_asked = None;
    lsp_answer = Observed.absent;
    lsp_selected_index = 0;
    name_picker = None;
    git_status = Observed.unreported;
    git_branches = Observed.unreported;
    git_worktrees = Observed.unreported;
    git_blame = Observed.absent;
    git_log = Observed.absent;
    git_diff = Observed.absent;
    git_scroll_offset = 0;
  }

type probe_mark = { measured : float; previous : bool }

type sandbox_request = {
  sent_at : Clock.Mono.t;
  dataset_changed : bool;
  check_binding : bool;
  discarded : probe_mark option;
}

type keeper_sandbox_read = {
  observation : Wire_infra.keeper_sandbox_response Observed.t;
  retained : (Wire_infra.keeper_sandbox_response * Clock.Mono.t) option;
  pending : sandbox_request option;
}

let sandbox_requested_at read = Option.map (fun req -> req.sent_at) read.pending
let sandbox_read_changed read =
  Option.exists (fun req -> req.dataset_changed || req.check_binding) read.pending

(** The File inspector's read. Loading and failure belong to this file, so
    one file's state never shows under another file's title. *)
type file_peek_read = {
  peek_keeper : string;
  peek_path : string;
  peek_content : Wire_infra.workspace_file_content Observed.t;
}

type sandbox_target = Browse_sandboxes | Target_keeper of string

type sandbox_entry = Wire_infra.keeper_sandbox_detail

type sandbox_row =
  | Reported of sandbox_entry
  | Retained of sandbox_entry
  | Declared of { keeper : string; profile : Wire_keepers_roster.keeper_sandbox_profile }

type sandbox_fallback_source = Fleet_snapshot | Keeper_roster

type sandbox_inventory = {
  snapshot : Wire_infra.sandboxes_snapshot;
  rows : sandbox_row list;
  by_keeper : (string, int * sandbox_entry) Hashtbl.t;
}

type sandbox_view = {
  entries : sandbox_row list;
  selected : (int * sandbox_row) option;
  filtered_out : bool;
}

type t = {
  active_tab : Nav.infra_tab;
  sandboxes : sandbox_inventory Observed.t;
  keeper_sandboxes : keeper_sandbox_read String_map.t;
  repositories : Wire_infra.repository_list Observed.t;
  repository_details : Wire_infra.repository_observation Observed.t String_map.t;
  repo_activity : repo_activity option;
  logs : Wire_infra.system_log_entry list;
  logs_loaded : bool;
  activity_events_loaded : bool;
  activity_seen_seqs : String_set.t;
  activity_seen_entries : (string * float) list;
  last_log_seq : int option;
  stream_gap_count : int;
  log_level_filter : level_logs option;
  log_keeper_filter : string option;
  source_filter : activity_source_filter;
  activity_events : activity_row list;
  acting_rail_open : bool;
  acting_selected_index : int;
  runtime_trace : (string * Wire_infra.runtime_trace_snapshot) Observed.t;
  runtime_trace_keeper : string option;
  code : code_state;
  lsp_generation : int;
  search_generation : int;
  file_peek : file_peek_read option;
      (** The File inspector's read. [None] until one opens. *)
  show_raw_json : bool;
  sandbox_target : sandbox_target;
  selected_index : int;
  scroll_offset : int;
  diff_scroll_offset : int;
  change_selected_index : int;
  change_scroll_offset : int;
  detail_scroll_offset : int;
  filter_query : string;
}

let empty =
  {
    active_tab = Nav.Infra_sandboxes;
    sandboxes = Observed.unreported;
    keeper_sandboxes = String_map.empty;
    repositories = Observed.unreported;
    repository_details = String_map.empty;
    repo_activity = None;
    logs = [];
    logs_loaded = false;
    activity_events_loaded = false;
    activity_seen_seqs = String_set.empty;
    activity_seen_entries = [];
    last_log_seq = None;
    stream_gap_count = 0;
    log_level_filter = None;
    log_keeper_filter = None;
    source_filter = Source_all;
    activity_events = [];
    acting_rail_open = false;
    acting_selected_index = 0;
    runtime_trace = Observed.absent;
    runtime_trace_keeper = None;
    code = empty_code_state;
    lsp_generation = 0;
    search_generation = 0;
    file_peek = None;
    show_raw_json = false;
    sandbox_target = Browse_sandboxes;
    selected_index = 0;
    scroll_offset = 0;
    diff_scroll_offset = 0;
    change_selected_index = 0;
    change_scroll_offset = 0;
    detail_scroll_offset = 0;
    filter_query = "";
  }

let parse_log_keeper_query raw =
  let len = String.length raw in
  let is_ws = function ' ' | '\t' | '\r' | '\n' -> true | _ -> false in
  let rec collect_tokens i acc =
    if i >= len then List.rev acc
    else if is_ws raw.[i] then collect_tokens (i + 1) acc
    else
      let j = ref (i + 1) in
      while !j < len && not (is_ws raw.[!j]) do
        incr j
      done;
      collect_tokens !j (String.sub raw i (!j - i) :: acc)
  in
  let rec go keeper rev_rest = function
    | [] -> (keeper, String.concat " " (List.rev rev_rest))
    | tok :: tl ->
        let tlen = String.length tok in
        if Option.is_none keeper && Char.equal tok.[0] '@' then
          if tlen > 1 then go (Some (String.sub tok 1 (tlen - 1))) rev_rest tl
          else go keeper rev_rest tl
        else go keeper (tok :: rev_rest) tl
  in
  go None [] (collect_tokens 0 [])

let log_filter_text t = snd (parse_log_keeper_query t.filter_query)

let keeper_matches ~want k =
  String.equal (String.lowercase_ascii k) (String.lowercase_ascii want)

let set_tab active_tab t =
  let log_keeper_filter =
    if Nav.equal_infra_tab active_tab Nav.Infra_activity_logs then
      match fst (parse_log_keeper_query t.filter_query) with
      | Some _ as k -> k
      | None -> t.log_keeper_filter
    else t.log_keeper_filter
  in
  {
    t with
    active_tab;
    log_keeper_filter;
    sandbox_target = Browse_sandboxes;
    selected_index = 0;
    scroll_offset = 0;
    diff_scroll_offset = 0;
    change_selected_index = 0;
    change_scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let cycle_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_infra_tab t.active_tab
    | Keymap.Prev -> Nav.prev_infra_tab t.active_tab
  in
  set_tab next_tab t

let inventory (snapshot : Wire_infra.sandboxes_snapshot) =
  let open Wire_infra in
  let bound =
    List.concat_map
      (fun (pool : ssh_pool) ->
        List.map (fun session -> Sandbox_ssh_keeper { pool; session }) pool.keeper_sessions)
      snapshot.ssh_pools
  in
  let rows =
    List.map (fun g -> Sandbox_microvm g) snapshot.microvm_guests
    @ bound
    @ List.map (fun u -> Sandbox_ssh_unbound u) snapshot.ssh_unbound_keepers
    @ List.map (fun d -> Sandbox_docker d) snapshot.docker_keepers
  in
  (* Same precedence as Sandbox_fleet.find_keeper_sandbox. *)
  let by_keeper = Hashtbl.create (List.length rows) in
  List.iteri
    (fun index row ->
      let keeper = sandbox_keeper row in
      if not (Hashtbl.mem by_keeper keeper) then
        Hashtbl.add by_keeper keeper (index, row))
    rows;
  { snapshot; rows = List.map (fun row -> Reported row) rows; by_keeper }

let sandbox_row_keeper = function
  | Reported entry | Retained entry -> Wire_infra.sandbox_keeper entry
  | Declared { keeper; _ } -> keeper

let sandbox_observation t = Observed.map (fun inventory -> inventory.snapshot) t.sandboxes

let sandbox_snapshot t =
  Option.map (fun inventory -> inventory.snapshot) (Observed.to_option t.sandboxes)

let indexed_sandbox ~keeper t =
  match t.sandboxes with
  | Observed.Value { data; _ } -> Hashtbl.find_opt data.by_keeper keeper
  | Observed.Unreported | Observed.Absent | Observed.Failed _ | Observed.Loading _ -> None

let fleet_sandbox_for ~keeper t = Option.map snd (indexed_sandbox ~keeper t)

let ssh_binding_ko_search_term = function
  | Sandboxes_graphql_t.Sb_unbound -> "미연결"
  | Sandboxes_graphql_t.Sb_endpoint_unknown -> "엔드포인트 모름"
  | Sandboxes_graphql_t.Sb_catalog_unavailable -> "목록 조회 불가"

let reported_search_haystack = function
  | Wire_infra.Sandbox_microvm g -> g.keeper ^ " " ^ g.guest_name ^ " " ^ g.backend
  | Wire_infra.Sandbox_ssh_keeper { pool = p; session = ks } ->
      String.concat " " [ks.keeper; p.pool_name; p.host; p.unix_user;
                         Wire_keepers_roster.sandbox_profile_label Profile_remote_ssh]
  | Wire_infra.Sandbox_ssh_unbound u ->
      String.concat " " [u.keeper; u.backend; "ssh"; Wire_infra.ssh_binding_name u.binding_state;
                         ssh_binding_ko_search_term u.binding_state;
                         Option.value ~default:"" u.remote_endpoint]
  | Wire_infra.Sandbox_docker d -> d.keeper ^ " " ^ d.backend ^ " docker"

let entry_search_haystack = function
  | Reported entry | Retained entry -> reported_search_haystack entry
  | Declared { keeper; profile } -> keeper ^ " " ^ Wire_keepers_roster.sandbox_profile_label profile

let keeper_sandbox_detail read =
  match read.observation with
  | Observed.Value { data; observed_at; _ } -> Some (data, observed_at)
  | Observed.Absent | Observed.Unreported | Observed.Loading _ | Observed.Failed _ ->
      read.retained

let measured_at = function
  | Wire_infra.Probe_fresh ts | Probe_warming ts | Probe_stale ts -> ts
  | Probe_error { measured_at_unix; _ } -> measured_at_unix

let keeper_sandbox_read_for ~keeper t =
  match String_map.find_opt keeper t.keeper_sandboxes with
  | Some read -> read
  | None ->
      { observation = Observed.unreported; retained = None; pending = None }

let keeper_sandbox_for ~keeper t = (keeper_sandbox_read_for ~keeper t).observation

let previous_probe = function
  | Wire_infra.Probe_error _ | Probe_stale _ -> true
  | Probe_fresh _ | Probe_warming _ -> false

let inventory_is_previous t =
  match t.sandboxes with
  | Observed.Value { data; freshness; _ } ->
      freshness = Observed.Stale || previous_probe data.snapshot.probe_state
  | Observed.Failed _ | Observed.Unreported | Observed.Absent | Observed.Loading _ -> false

type probe_order = Earlier | Same_failed | Same_current | Later | Undated

let probe_mark inventory =
  let probe = inventory.snapshot.probe_state in
  { measured = measured_at probe; previous = previous_probe probe }

let named_probe_order probe mark =
  match probe with
  | None -> Undated
  | Some named ->
      (* A failed refresh retains the last successful timestamp. *)
      let order = Float.compare (measured_at named) mark.measured in
      if order < 0 then Earlier
      else if order > 0 then Later
      else if mark.previous then Same_failed
      else Same_current

let superseded mark (reply : Wire_infra.keeper_sandbox_response) =
  match named_probe_order reply.probe_state mark with
  | Earlier | Same_failed -> true
  | Same_current | Later | Undated -> false

(* Only the measured timestamp can give a list row priority over an
   independent named observation. Pending and failed reads can retain
   evidence, but must not mark it as current. *)
let named_observation ~keeper t =
  match String_map.find_opt keeper t.keeper_sandboxes with
  | None -> None
  | Some read ->
      match keeper_sandbox_detail read with
      | None -> None
      | Some (reply, _) ->
          let order =
            Option.fold ~none:Undated
              ~some:(fun inventory -> named_probe_order reply.probe_state (probe_mark inventory))
              (Observed.to_option t.sandboxes)
          in
          match order with
          | Earlier -> None
          | Same_failed | Same_current | Later | Undated ->
              let current =
                match read.pending, read.observation with
                | None, Observed.Value { freshness = Observed.Fresh; _ } ->
                    order <> Same_failed && not (Option.exists previous_probe reply.probe_state)
                | Some _, _ | None, (Observed.Absent | Observed.Unreported | Observed.Loading _
                  | Observed.Failed _ | Observed.Value { freshness = Observed.Stale; _ }) -> false
              in
              Some (reply.sandbox, current)

let resolve_sandbox ~keeper t =
  match named_observation ~keeper t with
  | Some (entry, _) -> Some (entry, None)
  | None -> Option.map (fun row -> row, Some Fleet_snapshot) (fleet_sandbox_for ~keeper t)

let observed_sandbox_row ~keeper t =
  match named_observation ~keeper t with
  | Some (entry, true) -> Some (Reported entry)
  | Some (entry, false) -> Some (Retained entry)
  | None ->
      Option.map (fun entry ->
        if inventory_is_previous t then Retained entry else Reported entry)
        (fleet_sandbox_for ~keeper t)

let displayed_row ~previous t row =
  match named_observation ~keeper:(sandbox_row_keeper row) t with
  | Some (entry, true) -> Reported entry
  | Some (entry, false) -> Retained entry
  | None ->
      match row with
      | Reported entry when previous -> Retained entry
      | Declared _ | Reported _ | Retained _ -> row

let select_rows ?index all_entries t =
  let query = String.trim t.filter_query in
  let previous = inventory_is_previous t in
  let display = displayed_row ~previous t in
  let entries =
    if String.equal query "" then
      if not previous && String_map.is_empty t.keeper_sandboxes then all_entries
      else List.map display all_entries
    else
      List.filter_map
        (fun row ->
          let entry = display row in
          if Text_util.contains_ci ~needle:query (entry_search_haystack entry) then Some entry else None)
        all_entries
  in
  let selected =
    match t.sandbox_target with
    | Browse_sandboxes ->
        let index = Text_util.clamp_index (List.length entries) t.selected_index in
        Option.map (fun entry -> index, entry) (List.nth_opt entries index)
    | Target_keeper keeper -> (
        match index with
        | Some table when String.equal query "" ->
            Option.map (fun (i, row) -> i, display (Reported row)) (Hashtbl.find_opt table keeper)
        | None | Some _ ->
            List.find_mapi
              (fun i row ->
                if String.equal keeper (sandbox_row_keeper row) then Some (i, row)
                else None)
              entries)
  in
  { entries; selected; filtered_out = entries = [] && all_entries <> [] }

let inventory_view inventory = select_rows ~index:inventory.by_keeper inventory.rows

let sandbox_view ~(fleet : Fleet_state.t) t =
  match t.sandboxes with
  | Observed.Value { data; _ } -> inventory_view data t
  | Observed.Absent ->
      let rows =
        match fleet.keepers with
        | Observed.Value { data; freshness = Observed.Fresh; _ } ->
            List.filter_map
              (fun (k : Wire_keepers_roster.keeper_summary) ->
                match Fleet_roster.sandbox_profile_of ~keeper:k.name fleet with
                | Some (Wire_keepers_roster.Profile_microvm | Profile_docker | Profile_remote_ssh as profile) ->
                    Some (Declared { keeper = k.name; profile })
                | None | Some (Profile_other _) -> None)
              data
        | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _
        | Observed.Absent | Observed.Failed _ | Observed.Unreported -> []
      in
      select_rows rows t
  | Observed.Unreported | Observed.Loading _ | Observed.Failed _ -> select_rows [] t

let selected_sandbox_keeper ~fleet t =
  match t.sandboxes, t.sandbox_target with
  | Observed.Value { data; _ }, Target_keeper keeper when String.trim t.filter_query = "" ->
      if Hashtbl.mem data.by_keeper keeper then Some keeper else None
  | (Observed.Value _ | Observed.Unreported | Observed.Absent | Observed.Loading _
    | Observed.Failed _), (Target_keeper _ | Browse_sandboxes) ->
      Option.map (fun (_, row) -> sandbox_row_keeper row) (sandbox_view ~fleet t).selected

let align_sandbox_target ~view t =
  match t.sandbox_target with
  | Browse_sandboxes -> t
  | Target_keeper _ ->
      (match (view t).selected with
      | None -> t
      | Some (selected_index, _) ->
          let scroll_offset = Store_scroll.adjust_scroll ~scroll:t.scroll_offset selected_index in
          { t with selected_index; scroll_offset })

(* Compare the assignment, excluding live counters, reachability and the
   pool's other sessions. The caller has already matched the Keeper. *)
let same_binding a b =
  let open Wire_infra in
  match a, b with
  | Sandbox_microvm x, Sandbox_microvm y ->
      String.equal x.backend y.backend && String.equal x.guest_name y.guest_name
      && x.network_mode = y.network_mode
  | Sandbox_ssh_keeper { pool = x; _ }, Sandbox_ssh_keeper { pool = y; _ } ->
      String.equal x.pool_name y.pool_name && String.equal x.host y.host
      && Int.equal x.port y.port && String.equal x.unix_user y.unix_user
      && String.equal x.remote_root y.remote_root && Bool.equal x.private_home y.private_home
  | Sandbox_ssh_unbound x, Sandbox_ssh_unbound y ->
      String.equal x.backend y.backend && x.binding_state = y.binding_state
      && Option.equal String.equal x.remote_endpoint y.remote_endpoint
  | Sandbox_docker x, Sandbox_docker y ->
      String.equal x.backend y.backend && x.network_mode = y.network_mode
  | (Sandbox_microvm _ | Sandbox_ssh_keeper _ | Sandbox_ssh_unbound _ | Sandbox_docker _), _ ->
      false

let matches_inventory inventory (response : Wire_infra.keeper_sandbox_response) =
  named_probe_order response.probe_state (probe_mark inventory) = Later
  || Option.exists
       (fun (_, row) -> same_binding response.sandbox row)
       (Hashtbl.find_opt inventory.by_keeper response.keeper)

let apply_sandboxes ~observed_at sandboxes t =
  let inventory = inventory sandboxes in
  let previous = Observed.to_option t.sandboxes in
  (* The named and list routes project the same measured snapshot. A
     Keeper can move away and back between two identical assignments. *)
  let advanced =
    Option.fold ~none:true
      ~some:(fun before ->
        measured_at before.snapshot.probe_state < measured_at inventory.snapshot.probe_state)
      previous
  in
  let reconcile keeper read =
    let prior = Option.bind previous (fun p -> Option.map snd (Hashtbl.find_opt p.by_keeper keeper)) in
    let current = Option.map snd (Hashtbl.find_opt inventory.by_keeper keeper) in
    let changed = not (Option.equal same_binding prior current) in
    let replaced =
      Option.exists
        (fun ((reply : Wire_infra.keeper_sandbox_response), _) ->
          (changed || Option.is_some current || Option.is_some reply.probe_state)
          && not (matches_inventory inventory reply))
        (keeper_sandbox_detail read)
    in
    let observation =
      match read.observation with
      | Observed.Absent when (advanced || changed) && Option.is_some current -> Observed.unreported
      | Observed.Value _ when replaced -> Observed.unreported
      | (Observed.Value _ | Observed.Absent | Observed.Failed _ | Observed.Unreported
        | Observed.Loading _) as held -> held
    in
    let pending =
      if advanced || changed || replaced then Option.map (fun r -> { r with check_binding = true }) read.pending
      else read.pending
    in
    { observation; pending; retained = if replaced then None else read.retained }
  in
  let keeper_sandboxes = String_map.mapi reconcile t.keeper_sandboxes in
  let sandboxes = Observed.settle (Observed.answer ~observed_at inventory) t.sandboxes in
  align_sandbox_target ~view:(inventory_view inventory) { t with sandboxes; keeper_sandboxes }

let update_keeper_sandbox_read ~keeper read t =
  { t with keeper_sandboxes = String_map.add keeper read t.keeper_sandboxes }

let invalidate_sandbox_observation = function
  | Observed.Absent -> Observed.unreported
  | Observed.Value _ as observation -> Observed.invalidate observation
  | (Observed.Unreported | Observed.Loading _ | Observed.Failed _) as observation ->
      observation

let invalidate_read read =
  { read with
    observation = invalidate_sandbox_observation read.observation;
    pending = Option.map (fun r -> { r with dataset_changed = true }) read.pending }

let discard_sandbox_inventory t =
  let keeper_sandboxes =
    match Observed.to_option t.sandboxes with
    | None -> t.keeper_sandboxes
    | Some inventory ->
        let mark = probe_mark inventory in
        (* A reply already in flight can still belong to this measurement.
           Preserve the ordering evidence without retaining fleet data. *)
        let remember request =
          match request.discarded with
          | Some prev when prev.measured > mark.measured
                      || (Float.equal prev.measured mark.measured && prev.previous) -> request
          | None | Some _ -> { request with discarded = Some mark }
        in
        String_map.map
          (fun read ->
            let observation =
              match keeper_sandbox_detail read with
              | Some (reply, _) when superseded mark reply ->
                  invalidate_sandbox_observation read.observation
              | None | Some _ -> read.observation
            in
            { read with observation; pending = Option.map remember read.pending })
          t.keeper_sandboxes
  in
  { t with sandboxes = Observed.unreported; keeper_sandboxes }

let apply_missing_sandbox_route ~fleet t =
  let t = discard_sandbox_inventory t in
  align_sandbox_target ~view:(sandbox_view ~fleet) { t with sandboxes = Observed.absent }

let sync_sandbox_roster ~previous ~fleet t =
  match t.sandboxes with
  | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Failed _ -> t, false
  | Observed.Absent ->
      let changed keeper =
        Fleet_roster.sandbox_profile_of ~keeper previous <> Fleet_roster.sandbox_profile_of ~keeper fleet
      in
      (* A changed declaration is a reason to re-read. Only the new
         observation can establish the actual backend. *)
      let keeper_sandboxes =
        String_map.mapi (fun keeper read ->
          if changed keeper then invalidate_read read else read) t.keeper_sandboxes
      in
      let next = align_sandbox_target ~view:(sandbox_view ~fleet) { t with keeper_sandboxes } in
      let selected = selected_sandbox_keeper ~fleet next in
      let refresh =
        Option.exists changed selected
        || not (Option.equal String.equal selected (selected_sandbox_keeper ~fleet:previous t))
      in
      next, refresh

let invalidate_sandboxes ?keeper t =
  let keeper_sandboxes =
    match keeper with
    | None -> String_map.map invalidate_read t.keeper_sandboxes
    | Some keeper ->
        String_map.update keeper (Option.map invalidate_read) t.keeper_sandboxes
  in
  { t with sandboxes = invalidate_sandbox_observation t.sandboxes; keeper_sandboxes }

let invalidate_keeper_sandbox ~keeper ~measured_at:at t =
  let read = keeper_sandbox_read_for ~keeper t in
  let current =
    match read.observation with
    | Observed.Value { data; freshness = Observed.Fresh; _ } ->
        Option.exists (function
          | Wire_infra.Probe_fresh measured -> measured >= at
          | Probe_stale _ | Probe_warming _ | Probe_error _ -> false) data.probe_state
    | Observed.Value { freshness = Observed.Stale; _ }
    | Observed.Failed _ | Observed.Absent | Observed.Unreported | Observed.Loading _ -> false
  in
  if current then t
  else update_keeper_sandbox_read ~keeper (invalidate_read read) t

let invalidate_sandbox_list t =
  (* Host storage changes request the fleet directly. Preserve the current
     roster selection if the route was missing until that request settles. *)
  match t.sandboxes with
  | Observed.Value _ -> { t with sandboxes = Observed.invalidate t.sandboxes }
  | Observed.Absent | Observed.Unreported | Observed.Loading _ | Observed.Failed _ -> t

let set_keeper_sandbox ~keeper ?(retain_detail = false) observation t =
  let read = keeper_sandbox_read_for ~keeper t in
  let recheck = Option.exists (fun r -> r.check_binding) read.pending in
  let checked =
    match Observed.to_option t.sandboxes, observation with
      | Some inventory, Observed.Value { data = (response : Wire_infra.keeper_sandbox_response); _ }
        when (recheck || Option.is_some response.probe_state)
             && not (matches_inventory inventory response) -> Observed.unreported
      | Some inventory, Observed.Absent when recheck && Hashtbl.mem inventory.by_keeper keeper ->
          Observed.unreported
      | (Some _ | None), (Observed.Value _ | Observed.Absent | Observed.Unreported
        | Observed.Loading _ | Observed.Failed _) -> observation
  in
  let invalidate request =
    request.dataset_changed
    || (match request.discarded, Observed.to_option checked with
        | Some mark, Some reply -> superseded mark reply
        | None, _ | Some _, None -> false)
  in
  let observation =
    if Option.exists invalidate read.pending then invalidate_sandbox_observation checked
    else checked
  in
  let retained =
    if retain_detail && not (Observed.is_value observation) then keeper_sandbox_detail read
    else None
  in
  update_keeper_sandbox_read ~keeper { observation; retained; pending = None } t

let request_keeper_sandbox ~keeper ~now t =
  let read = keeper_sandbox_read_for ~keeper t in
  if Option.is_some read.pending then t
  else
    let pending = Some { sent_at = now; dataset_changed = false; check_binding = false; discarded = None } in
    update_keeper_sandbox_read ~keeper { read with pending } t

let detach_keeper_sandbox_reads t =
  let keeper_sandboxes =
    String_map.map (fun read -> { read with pending = None }) t.keeper_sandboxes
  in
  { t with keeper_sandboxes }

let clear_sandbox_observations t =
  {
    t with
    sandboxes = Observed.unreported;
    keeper_sandboxes = String_map.empty;
  }

let keeper_sandbox_needed ~force ~keeper t =
  let read = keeper_sandbox_read_for ~keeper t in
  Option.is_none read.pending
  &&
  match read.observation with
  | Observed.Loading _ -> false
  | Observed.Value { freshness = Observed.Fresh; _ } | Observed.Absent
  | Observed.Failed { retryable = false; _ } -> force
  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Unreported
  | Observed.Failed { retryable = true; _ } -> true

let apply_repositories ~observed_at repositories t =
  {
    t with
    repositories =
      Observed.settle (Observed.answer ~observed_at repositories) t.repositories;
  }

let max_seq_of entries =
  List.fold_left
    (fun acc (e : Wire_infra.system_log_entry) ->
      match acc with None -> Some e.seq | Some s -> Some (max s e.seq))
    None entries

let record_stream_gap dropped t =
  if dropped <= 0 then t
  else { t with stream_gap_count = t.stream_gap_count + dropped }

let log_level_rank = function
  | Wire_infra.Log_debug -> 0
  | Wire_infra.Log_info -> 1
  | Wire_infra.Log_warn -> 2
  | Wire_infra.Log_error -> 3

let at_least level (entry : Wire_infra.system_log_entry) =
  log_level_rank entry.level >= log_level_rank level

let visible_logs t =
  let parsed_k, q = parse_log_keeper_query t.filter_query in
  let eff_keeper =
    match parsed_k with Some _ -> parsed_k | None -> t.log_keeper_filter
  in
  let lines =
    match t.log_level_filter with None -> t.logs | Some { lines; _ } -> lines
  in
  if Option.is_none eff_keeper && String.equal q "" then lines
  else
    List.filter
      (fun (e : Wire_infra.system_log_entry) ->
        let keeper_ok =
          match eff_keeper with
          | None -> true
          | Some want -> (
              match e.keeper with
              | Some k -> keeper_matches ~want k
              | None -> false)
        in
        let query_ok =
          if String.equal q "" then true
          else
            Text_util.contains_ci ~needle:q e.message
            || Text_util.contains_ci ~needle:q e.module_name
            || Text_util.contains_ci ~needle:q e.source
            ||
            match e.keeper with
            | Some k -> Text_util.contains_ci ~needle:q k
            | None -> false
        in
        keeper_ok && query_ok)
      lines

let activity_kind_label = function
  | Activity_tool_call -> "TOOL"
  | Activity_turn_complete -> "TURN"
  | Activity_agent_core -> "CORE"
  | Activity_other -> "EVENT"
  | Activity_stream_gap -> "GAP"

let visible_activity_events t =
  let parsed_k, q = parse_log_keeper_query t.filter_query in
  let eff_keeper =
    match parsed_k with Some _ -> parsed_k | None -> t.log_keeper_filter
  in
  if Option.is_none eff_keeper && String.equal q "" then
    t.activity_events
  else
    List.filter
      (fun (ev : activity_row) ->
        let keeper_ok =
          match eff_keeper with
          | None -> true
          | Some want -> (
              match ev.keeper with
              | Some k -> keeper_matches ~want k
              | None -> false)
        in
        let query_ok =
          if String.equal q "" then true
          else
            Text_util.contains_ci ~needle:q ev.summary
            || Text_util.contains_ci ~needle:q (activity_kind_label ev.kind)
            || (match ev.keeper with Some k -> Text_util.contains_ci ~needle:q k | None -> false)
            ||
            match ev.detail with
            | Some d -> Text_util.contains_ci ~needle:q d
            | None -> false
        in
        keeper_ok && query_ok)
      t.activity_events

let entry_timestamp_unix = function
  | Entry_log e -> (
      match Wire_common.parse_rfc3339_unix e.ts with
      | Ok ts when Float.is_finite ts -> ts
      | Ok _ | Error _ -> 0.0)
  | Entry_event ev ->
      if Float.is_finite ev.at_unix then ev.at_unix else 0.0

let timeline vlogs vevents =
  if vevents = [] then List.map (fun e -> Entry_log e) vlogs
  else if vlogs = [] then List.map (fun ev -> Entry_event ev) vevents
  else
    let tagged =
      List.rev_append
        (List.rev_map
           (fun e ->
             let entry = Entry_log e in
             (entry_timestamp_unix entry, entry))
           vlogs)
        (List.map
           (fun ev ->
             let entry = Entry_event ev in
             (entry_timestamp_unix entry, entry))
           vevents)
    in
    tagged
    |> List.stable_sort (fun (ta, _) (tb, _) -> Float.compare tb ta)
    |> List.map snd

let timeline_of_source source ~logs ~events =
  match source with
  | Source_logs -> timeline logs []
  | Source_events -> timeline [] events
  | Source_all -> timeline logs events

let visible_timeline t =
  timeline_of_source t.source_filter ~logs:(visible_logs t)
    ~events:(visible_activity_events t)

let same_timeline_entry a b =
  match a, b with
  | Entry_log ea, Entry_log eb -> Int.equal ea.seq eb.seq
  | Entry_event eva, Entry_event evb ->
      Float.equal eva.at_unix evb.at_unix
      && String.equal eva.summary evb.summary
      && Option.equal String.equal eva.keeper evb.keeper
  | Entry_log _, Entry_event _ | Entry_event _, Entry_log _ -> false

(* Preserve the reader's selected entry when new items come in above it while
   scrolled off the newest row (selected_index > 0). Index 0 stays pinned to
   the live tail head. *)
let anchor_timeline_selection ~prev_t next_t =
  if
    not
      (Nav.equal_infra_tab prev_t.active_tab Nav.Infra_activity_logs
      && prev_t.selected_index > 0)
  then next_t
  else
    let prev_vis = visible_timeline prev_t in
    let prev_idx = Text_util.clamp_index (List.length prev_vis) prev_t.selected_index in
    match List.nth_opt prev_vis prev_idx with
    | None -> next_t
    | Some anchor ->
        let next_vis = visible_timeline next_t in
        let rec find i = function
          | [] -> None
          | x :: rest ->
              if same_timeline_entry anchor x then Some i else find (i + 1) rest
        in
        (match find 0 next_vis with
         | Some new_idx ->
             let shift = new_idx - prev_idx in
             let scroll_offset = max 0 (prev_t.scroll_offset + shift) in
             { next_t with selected_index = new_idx; scroll_offset }
         | None ->
             let clamped = Text_util.clamp_index (List.length next_vis) prev_idx in
             { next_t with selected_index = clamped })

let newest_first entries =
  entries
  |> List.stable_sort
       (fun (a : Wire_infra.system_log_entry) (b : Wire_infra.system_log_entry) ->
         Int.compare b.seq a.seq)
  |> List.take max_logs

let later_seq a b =
  match a, b with
  | Some a, Some b -> Some (max a b)
  | Some _, None -> a
  | None, b -> b

let apply_log_snapshot entries t =
  let logs = newest_first entries in
  anchor_timeline_selection ~prev_t:t
    { t with
      logs;
      logs_loaded = true;
      last_log_seq = later_seq (max_seq_of logs) t.last_log_seq;
    }

let apply_level_logs ~level entries t =
  match t.log_level_filter with
  | Some filter when Wire_infra.equal_log_level filter.level level ->
      anchor_timeline_selection ~prev_t:t
        { t with log_level_filter = Some { level; lines = newest_first entries } }
  | Some _ | None -> t

(* [entries] on top of [lines], without the ones already there. *)
let add_lines entries lines =
  let held = Hashtbl.create (List.length lines) in
  let is_new (e : Wire_infra.system_log_entry) =
    let is_new = not (Hashtbl.mem held e.seq) in
    Hashtbl.replace held e.seq ();
    is_new
  in
  List.iter (fun line -> ignore (is_new line)) lines;
  List.take max_logs (List.filter is_new entries @ lines)

(* A reset frame replaces the list and the cursor. After a server restart the
   ring numbers from zero again, so keeping the old entries would drop every
   new line whose seq an old one already had, and keeping the old maximum
   would hand the next stream a cursor from the previous run. It is one page of
   every level, so a level filter keeps its lines until it has read again. *)
let apply_log_frame ({ reset; entries } : Wire_infra.system_log_frame) t =
  if reset then
    let logs = newest_first entries in
    anchor_timeline_selection ~prev_t:t
      { t with logs; logs_loaded = true; last_log_seq = max_seq_of logs }
  else if List.is_empty entries then t
  else
    let let_through filter =
      { filter with
        lines = add_lines (List.filter (at_least filter.level) entries) filter.lines
      }
    in
    anchor_timeline_selection ~prev_t:t
      { t with
        logs = add_lines entries t.logs;
        log_level_filter = Option.map let_through t.log_level_filter;
        logs_loaded = true;
        last_log_seq = later_seq (max_seq_of entries) t.last_log_seq;
      }

let push_activity row t =
  let next =
    {
      t with
      activity_events = List.take max_activity (row :: t.activity_events);
    }
  in
  anchor_timeline_selection ~prev_t:t next

let set_source_filter source_filter t =
  {
    t with
    source_filter;
    selected_index = 0;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let cycle_source_filter t =
  let next =
    match t.source_filter with
    | Source_all -> Source_logs
    | Source_logs -> Source_events
    | Source_events -> Source_all
  in
  set_source_filter next t

let set_log_level_filter level t =
  let from_every_level level =
    { level; lines = List.filter (at_least level) t.logs }
  in
  {
    t with
    log_level_filter = Option.map from_every_level level;
    selected_index = 0;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let log_level t = Option.map (fun { level; _ } -> level) t.log_level_filter

let cycle_log_level_filter t =
  let next =
    match log_level t with
    | None -> Some Wire_infra.Log_debug
    | Some Wire_infra.Log_debug -> Some Wire_infra.Log_info
    | Some Wire_infra.Log_info -> Some Wire_infra.Log_warn
    | Some Wire_infra.Log_warn -> Some Wire_infra.Log_error
    | Some Wire_infra.Log_error -> None
  in
  set_log_level_filter next t

let set_log_keeper_filter log_keeper_filter t =
  {
    t with
    log_keeper_filter;
    selected_index = 0;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let toggle_raw_json t = { t with show_raw_json = not t.show_raw_json }

let repo_matches_metadata ~needle (r : Wire_infra.repository) =
  Text_util.contains_ci ~needle r.name
  || Text_util.contains_ci ~needle r.url
  || Option.exists (Text_util.contains_ci ~needle) r.default_branch

let change_matches ~needle (fc : Wire_infra.file_change) =
  Text_util.contains_ci ~needle fc.path
  || Text_util.contains_ci ~needle fc.keeper
  || Option.exists (Text_util.contains_ci ~needle) fc.turn_ref

let loaded_activity_matches ~needle ~repo_id t =
  match t.repo_activity with
  | Some slot when String.equal slot.repo_id repo_id -> (
      match Observed.to_option slot.activity with
      | Some activity -> List.exists (change_matches ~needle) activity.changes
      | None -> false)
  | Some _ | None -> false

let filtered_repositories t =
  let all =
    match Observed.to_option t.repositories with
    | Some { repositories; _ } -> repositories
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then all
  else
    let by_repo =
      List.filter
        (fun (r : Wire_infra.repository) ->
          repo_matches_metadata ~needle:q r
          || List.exists (fun kp -> Text_util.contains_ci ~needle:q kp) r.keepers)
        all
    in
    match by_repo with
    | _ :: _ -> by_repo
    | [] ->
        List.filter
          (fun (r : Wire_infra.repository) ->
            loaded_activity_matches ~needle:q ~repo_id:r.id t)
          all

let select_sandbox_by_keeper ~fleet keeper t =
  align_sandbox_target ~view:(sandbox_view ~fleet)
    { t with
      sandbox_target = Target_keeper keeper;
      filter_query = "";
      detail_scroll_offset = 0 }

let selected_repository t =
  let repos = filtered_repositories t in
  List.nth_opt repos (Text_util.clamp_index (List.length repos) t.selected_index)

(* The changes panel shows one repository's activity at a time: the slot
   names the repository it answers for. Any other repository has no read of
   its own, so it is unreported until its read goes out. *)
let activity_for ~repo_id t =
  match t.repo_activity with
  | Some slot when String.equal slot.repo_id repo_id -> slot.activity
  | Some _ | None -> Observed.unreported

let is_selected_repository ~repo_id t =
  match selected_repository t with
  | Some r -> String.equal r.id repo_id
  | None -> false

let reset_change_cursor t =
  { t with change_selected_index = 0; change_scroll_offset = 0; diff_scroll_offset = 0 }

let request_repo_activity ~repo_id t =
  match t.repo_activity with
  | Some slot when String.equal slot.repo_id repo_id -> t
  | Some _ | None ->
      reset_change_cursor
        { t with repo_activity = Some { repo_id; activity = Observed.unreported } }

let reserve_repo_activity ~(read : Observed.read) ~repo_id t =
  match t.repo_activity with
  | Some slot when String.equal slot.repo_id repo_id ->
      { t with repo_activity = Some { slot with activity = Observed.reserve read slot.activity } }
  | None ->
      { t with repo_activity = Some { repo_id; activity = Observed.reserve read Observed.unreported } }
  (* Another repository's answer stays until [repo_id]'s answer replaces it, so
     moving back to that repository shows it again without a read. *)
  | Some _ -> t

let apply_repo_activity ~repo_id ~observed_at activity t =
  if is_selected_repository ~repo_id t then
    reset_change_cursor
      {
        t with
        repo_activity =
          Some
            {
              repo_id;
              activity =
                Observed.settle
                  (Observed.answer ~observed_at activity)
                  (activity_for ~repo_id t);
            };
      }
  else t

let fail_repo_activity ~repo_id fail t =
  if is_selected_repository ~repo_id t then
    {
      t with
      repo_activity =
        Some { repo_id; activity = fail (activity_for ~repo_id t) };
    }
  else t

let selected_repo_activity t =
  Option.map
    (fun (r : Wire_infra.repository) -> (r, activity_for ~repo_id:r.id t))
    (selected_repository t)

let repo_changes t =
  match selected_repo_activity t with
  | None -> []
  | Some (repo, activity_obs) -> (
      match Observed.to_option activity_obs with
      | None -> []
      | Some (activity : Wire_infra.repository_activity) ->
          let q = String.trim t.filter_query in
          if String.equal q "" || repo_matches_metadata ~needle:q repo then
            activity.changes
          else List.filter (change_matches ~needle:q) activity.changes)

let selected_change t =
  let changes = repo_changes t in
  List.nth_opt changes
    (Text_util.clamp_index (List.length changes) t.change_selected_index)

let unnumbered rows =
  List.map (fun nrow -> { Diff.nrow; old_line = None; new_line = None }) rows

let change_preview_rows (fc : Wire_infra.file_change) =
  match fc.change with
  | Wire_infra.Change_edit { before; after; _ } -> (
      let rows = Diff.rows ~before ~after in
      match fc.line_evidence with
      | Some (Wire_infra.Edit_ranges (first :: _)) ->
          Diff.number ~old_start:first.old_range.start_line
            ~new_start:
              (Option.map
                 (fun (range : Wire_infra.line_range) -> range.start_line)
                 first.new_range)
            rows
      | Some
          ( Wire_infra.Edit_ranges []
          | Wire_infra.Edit_ranges_omitted
          | Wire_infra.Write_range _ )
      | None ->
          (* No recorded position: the rows carry no line numbers rather than
             numbers counted from an invented start. *)
          unnumbered rows)
  | Wire_infra.Change_write { content } ->
      Diff.number ~old_start:1 ~new_start:(Some 1)
        (Diff.rows ~before:"" ~after:content)
  | Wire_infra.Change_insert { line; text } ->
      Diff.number ~old_start:line ~new_start:(Some line)
        (Diff.rows ~before:"" ~after:text)
  | Wire_infra.Change_from_host | Wire_infra.Change_materialize _ -> []

let selected_timeline_entry t =
  let vis = visible_timeline t in
  List.nth_opt vis (Text_util.clamp_index (List.length vis) t.selected_index)

let sandbox_activity ~keeper t =
  let owns = Option.exists (String.equal keeper) in
  let logs = List.filter (fun (e : Wire_infra.system_log_entry) -> owns e.keeper) t.logs in
  let events = List.filter (fun (e : activity_row) -> owns e.keeper) t.activity_events in
  logs, events

let sandbox_inspector_events ~keeper t =
  let logs, events = sandbox_activity ~keeper t in
  timeline logs events

let sandbox_inspector_event_count ~keeper t =
  let logs, events = sandbox_activity ~keeper t in
  List.length logs + List.length events

let adjust_scroll = Store_scroll.adjust_scroll

let code_answer t reading =
  match Observed.to_option reading with
  | Some (scope, answer)
    when Wire_infra.equal_workspace_scope scope t.code.scope ->
      Some answer
  | Some _ | None -> None

let visible_code_tree_nodes t =
  let rec flatten_dir dir =
    match String_map.find_opt dir t.code.children_by_dir with
    | None -> []
    | Some nodes ->
        List.concat_map
          (fun (n : Wire_infra.workspace_tree_node) ->
            if n.has_children && String_set.mem n.path t.code.expanded_dirs then
              n :: flatten_dir n.path
            else [ n ])
          nodes
  in
  let all_nodes = flatten_dir "" in
  let q = String.trim t.filter_query in
  if String.equal q "" then all_nodes
  else
    List.filter
      (fun (n : Wire_infra.workspace_tree_node) ->
        Text_util.contains_ci ~needle:q n.path || Text_util.contains_ci ~needle:q n.label)
      all_nodes

let selected_code_tree_node t =
  let nodes = visible_code_tree_nodes t in
  List.nth_opt nodes (Text_util.clamp_index (List.length nodes) t.code.tree_selected_index)

let active_code_file_path t =
  match t.code.active_file_path with
  | Some p when not (String.equal (String.trim p) "") -> Some p
  | Some _ | None -> (
      match selected_code_tree_node t with
      | Some n when not n.has_children -> Some n.path
      | Some _ | None -> (
          match Observed.to_option t.code.open_file with
          | Some (sc, p, _) when Wire_infra.equal_workspace_scope sc t.code.scope
            ->
              Some p
          | Some _ | None -> None))

let path_matches_active_code ~path t =
  match active_code_file_path t with
  | Some exp -> String.equal exp path
  | None -> true

let code_file_answer t reading =
  match Observed.to_option reading with
  | Some (scope, path, answer)
    when Wire_infra.equal_workspace_scope scope t.code.scope
         && path_matches_active_code ~path t ->
      Some (path, answer)
  | Some _ | None -> None

let open_file_for_current t =
  Option.map snd (code_file_answer t t.code.open_file)

let review_changes t =
  match code_answer t t.code.git_status with
  | Some (status : Wire_infra.git_status_snapshot) -> status.changes
  | None -> []

let review_selected_index t =
  match t.code.active_file_path with
  | None -> None
  | Some path ->
      List.find_index
        (fun (c : Wire_infra.git_status_change) -> String.equal c.path path)
        (review_changes t)

let select_review_change ~delta t =
  let changes = review_changes t in
  let total = List.length changes in
  let target =
    match review_selected_index t with
    | Some i -> Text_util.clamp_index total (i + delta)
    | None -> if delta >= 0 then 0 else total - 1
  in
  match List.nth_opt changes target with
  | Some (c : Wire_infra.git_status_change)
    when not (Option.equal String.equal t.code.active_file_path (Some c.path)) ->
      {
        t with
        code =
          {
            t.code with
            active_file_path = Some c.path;
            pending_jump_line = None;
            git_scroll_offset = 0;
            (* The slot holds the last file's diff or failure. A
               non-retryable failure there would stop this file's fetch. *)
            git_diff = Observed.absent;
          };
      }
  | Some _ | None -> t

(* The review list always shows one selected change once there is one. Both
   ways of getting there need this: a status reply that arrives in Review, and
   switching to Review with a status already loaded, which reads nothing. *)
let keep_a_review_selection t =
  match t.code.right_mode, review_selected_index t with
  | Code_review, None -> select_review_change ~delta:0 t
  | Code_review, Some _
  | ( ( Code_file | Code_search_results | Code_lsp_results | Code_git_status
      | Code_git_branches | Code_git_worktrees | Code_git_blame | Code_git_log ),
      _ ) ->
      t

(* An outline's symbols in reading order, each with its depth: a parent
   before its children, so the pane reads like the file. *)
let rec flatten_symbols depth (symbols : Wire_infra.lsp_symbol list) =
  List.concat_map
    (fun (symbol : Wire_infra.lsp_symbol) ->
      (depth, symbol) :: flatten_symbols (depth + 1) symbol.children)
    symbols

let lsp_symbol_rows t =
  match Observed.to_option t.code.lsp_answer with
  | Some (Wire_infra.Lsp_symbols symbols) -> flatten_symbols 0 symbols
  | Some
      ( Wire_infra.Lsp_locations _
      | Wire_infra.Lsp_hover_text _
      | Wire_infra.Lsp_symbol_lookup_result _ )
  | None ->
      []

type symbol_lookup_row =
  | Lookup_definition of Wire_infra.symbol_lookup_definition
  | Lookup_other_place of { path : string; line : int }

let flatten_symbol_lookup (res : Wire_infra.symbol_lookup_result) :
    symbol_lookup_row list =
  let defs = List.map (fun d -> Lookup_definition d) res.definitions in
  let others =
    List.concat_map
      (fun (entry : Wire_infra.symbol_lookup_other_places) ->
        List.map
          (fun line -> Lookup_other_place { path = entry.path; line })
          entry.lines)
      res.other_places
  in
  defs @ others

let lsp_symbol_lookup_rows t =
  match Observed.to_option t.code.lsp_answer with
  | Some (Wire_infra.Lsp_symbol_lookup_result res) -> flatten_symbol_lookup res
  | Some
      ( Wire_infra.Lsp_locations _
      | Wire_infra.Lsp_hover_text _
      | Wire_infra.Lsp_symbols _ )
  | None ->
      []

let move_selection ~fleet ?(pane_index = 0) ?viewport_rows ~max_detail_scroll ~delta t =
  match t.active_tab with
  | Nav.Infra_sandboxes ->
      if pane_index = 1 then
        let max_scroll = Lazy.force max_detail_scroll in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else (
        let view = sandbox_view ~fleet t in
        match view.entries with
        | [] -> t
        | _ :: _ ->
            let next_index =
              match view.selected with
              | Some (index, _) -> index + delta
              | None -> max 1 delta - 1
            in
            let selected_index = Text_util.clamp_index (List.length view.entries) next_index in
            let scroll_offset =
              adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_index
            in
            let unchanged =
              Int.equal delta 0
              || Option.exists
                   (fun (index, _) -> Int.equal index selected_index)
                   view.selected
            in
            if unchanged then { t with selected_index; scroll_offset }
            else
              { t with
                sandbox_target = Browse_sandboxes;
                selected_index;
                scroll_offset;
                detail_scroll_offset = 0 })
  | Nav.Infra_repos_changes -> (
      let has_changes = repo_changes t <> [] in
      let is_changes_pane = has_changes && pane_index = 1 in
      let is_diff_pane =
        if has_changes then pane_index = 2 else pane_index = 1
      in
      if is_diff_pane then
        let max_scroll = Lazy.force max_detail_scroll in
        let diff_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.diff_scroll_offset + delta)
        in
        { t with diff_scroll_offset }
      else if is_changes_pane then
        let len = List.length (repo_changes t) in
        let change_selected_index =
          Text_util.clamp_index len (t.change_selected_index + delta)
        in
        let change_scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.change_scroll_offset
            change_selected_index
        in
        let diff_scroll_offset =
          if Int.equal change_selected_index t.change_selected_index then
            t.diff_scroll_offset
          else 0
        in
        {
          t with
          change_selected_index;
          change_scroll_offset;
          diff_scroll_offset;
        }
      else
        let len = List.length (filtered_repositories t) in
        let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
        let scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_index
        in
        if Int.equal selected_index t.selected_index then
          { t with selected_index; scroll_offset }
        else
          {
            t with
            selected_index;
            scroll_offset;
            change_selected_index = 0;
            change_scroll_offset = 0;
            diff_scroll_offset = 0;
          })
  | Nav.Infra_code ->
      let reviewing =
        match t.code.right_mode with
        | Code_review -> true
        | Code_file | Code_search_results | Code_lsp_results | Code_git_status
        | Code_git_branches | Code_git_worktrees | Code_git_blame | Code_git_log ->
            false
      in
      if pane_index <> 1 && reviewing then
        select_review_change ~delta t
      else if pane_index = 1 then
        match t.code.right_mode with
        | Code_file -> (
            match t.code.name_picker with
            | Some picker ->
                (* The list over the file takes the keys while it is open. *)
                let selected =
                  Text_util.clamp_index (List.length picker.names) (picker.selected + delta)
                in
                { t with code = { t.code with name_picker = Some { picker with selected } } }
            | None ->
            let lines =
              match open_file_for_current t with
              | Some file ->
                  List.length (String.split_on_char '\n' file.content)
              | None -> 0
            in
            let max_scroll = Lazy.force max_detail_scroll in
            (* The cursor moves and the view follows it: the rows shown are
               the file's lines less the rows the view cannot reach. *)
            let file_cursor_line =
              Store_scroll.clamp_scroll ~max_scroll:(max 0 (lines - 1))
                (t.code.file_cursor_line + delta)
            in
            let shown = max 1 (lines - max_scroll) in
            let followed =
              if file_cursor_line < t.code.file_scroll_offset then file_cursor_line
              else if file_cursor_line >= t.code.file_scroll_offset + shown then
                file_cursor_line - shown + 1
              else t.code.file_scroll_offset
            in
            let file_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll followed
            in
            { t with code = { t.code with file_cursor_line; file_scroll_offset } })
        | Code_search_results ->
            let len =
              match code_answer t t.code.search_result with
              | Some found -> List.length found.matches
              | None -> 0
            in
            let search_selected_index =
              Text_util.clamp_index len (t.code.search_selected_index + delta)
            in
            let git_scroll_offset =
              adjust_scroll ?viewport_rows ~scroll:t.code.git_scroll_offset
                search_selected_index
            in
            {
              t with
              code = { t.code with search_selected_index; git_scroll_offset };
            }
        | Code_lsp_results -> (
            let selectable_rows =
              match Observed.to_option t.code.lsp_answer with
              | Some (Wire_infra.Lsp_locations locations) -> Some (List.length locations)
              | Some (Wire_infra.Lsp_symbols _) -> Some (List.length (lsp_symbol_rows t))
              | Some (Wire_infra.Lsp_symbol_lookup_result _) ->
                  Some (List.length (lsp_symbol_lookup_rows t))
              | Some (Wire_infra.Lsp_hover_text _) | None -> None
            in
            match selectable_rows with
            | Some rows ->
                (* A list of places or of symbols: the keys select one, as in
                   search. *)
                let lsp_selected_index =
                  Text_util.clamp_index rows (t.code.lsp_selected_index + delta)
                in
                let git_scroll_offset =
                  adjust_scroll ?viewport_rows ~scroll:t.code.git_scroll_offset
                    lsp_selected_index
                in
                {
                  t with
                  code = { t.code with lsp_selected_index; git_scroll_offset };
                }
            | None ->
                (* Hover is text: the keys scroll it, as in the git views. *)
                let max_scroll = Lazy.force max_detail_scroll in
                let git_scroll_offset =
                  Store_scroll.clamp_scroll ~max_scroll
                    (t.code.git_scroll_offset + delta)
                in
                { t with code = { t.code with git_scroll_offset } })
        | Code_git_status
        | Code_git_branches
        | Code_git_worktrees
        | Code_git_blame
        | Code_git_log
        | Code_review ->
            let max_scroll = Lazy.force max_detail_scroll in
            let git_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (t.code.git_scroll_offset + delta)
            in
            { t with code = { t.code with git_scroll_offset } }
      else
        let nodes = visible_code_tree_nodes t in
        let len = List.length nodes in
        let tree_selected_index =
          Text_util.clamp_index len (t.code.tree_selected_index + delta)
        in
        let tree_scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.code.tree_scroll_offset
            tree_selected_index
        in
        let active_file_path, git_scroll_offset =
          match t.code.right_mode with
          | Code_git_blame | Code_git_log -> (
              match List.nth_opt nodes tree_selected_index with
              | Some n when not n.has_children ->
                  let changed =
                    not
                      (Option.equal String.equal t.code.active_file_path
                         (Some n.path))
                  in
                  (Some n.path, if changed then 0 else t.code.git_scroll_offset)
              | Some _ | None ->
                  (t.code.active_file_path, t.code.git_scroll_offset))
          | Code_file
          | Code_search_results
          | Code_lsp_results
          | Code_git_status
          | Code_git_branches
          | Code_git_worktrees
          | Code_review ->
              (t.code.active_file_path, t.code.git_scroll_offset)
        in
        {
          t with
          code =
            {
              t.code with
              tree_selected_index;
              tree_scroll_offset;
              active_file_path;
              git_scroll_offset;
            };
        }
  | Nav.Infra_activity_logs ->
      if pane_index = 1 then
        let max_scroll = Lazy.force max_detail_scroll in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        let len = List.length (visible_timeline t) in
        let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
        let scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_index
        in
        let detail_scroll_offset =
          if Int.equal selected_index t.selected_index then
            t.detail_scroll_offset
          else 0
        in
        { t with selected_index; scroll_offset; detail_scroll_offset }

let set_filter filter_query t =
  let base =
    if Nav.equal_infra_tab t.active_tab Nav.Infra_activity_logs then
      let parsed_k, _ = parse_log_keeper_query filter_query in
      let prev_k, _ = parse_log_keeper_query t.filter_query in
      if Option.is_some parsed_k then set_log_keeper_filter parsed_k t
      else if Option.is_some prev_k || String.equal (String.trim filter_query) "" then
        set_log_keeper_filter None t
      else t
    else t
  in
  {
    base with
    filter_query;
    sandbox_target = Browse_sandboxes;
    selected_index = 0;
    scroll_offset = 0;
    diff_scroll_offset = 0;
    change_selected_index = 0;
    change_scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let mark_stale_all t =
  let t = invalidate_sandboxes t in
  {
    t with
    repositories = Observed.invalidate t.repositories;
    repository_details = String_map.map Observed.invalidate t.repository_details;
    repo_activity =
      Option.map
        (fun slot -> { slot with activity = Observed.invalidate slot.activity })
        t.repo_activity;
    runtime_trace = Observed.invalidate t.runtime_trace;
    activity_seen_seqs = String_set.empty;
    activity_seen_entries = [];
    file_peek =
      Option.map
        (fun r -> { r with peek_content = Observed.invalidate r.peek_content })
        t.file_peek;
    code =
      {
        t.code with
        open_file = Observed.invalidate t.code.open_file;
        files_catalog = Observed.invalidate t.code.files_catalog;
        search_result = Observed.invalidate t.code.search_result;
        git_status = Observed.invalidate t.code.git_status;
        git_branches = Observed.invalidate t.code.git_branches;
        git_worktrees = Observed.invalidate t.code.git_worktrees;
        git_blame = Observed.invalidate t.code.git_blame;
        git_log = Observed.invalidate t.code.git_log;
        git_diff = Observed.invalidate t.code.git_diff;
      };
  }

let forget_logs t =
  { t with logs = []; logs_loaded = false; last_log_seq = None; log_level_filter = None }

let forget_log_cursor t =
  {
    t with
    last_log_seq = None;
    logs_loaded = false;
    activity_events_loaded = false;
    activity_seen_seqs = String_set.empty;
    activity_seen_entries = [];
  }

let equal_activity_row (a : activity_row) (b : activity_row) =
  Float.equal a.at_unix b.at_unix
  && a.kind = b.kind
  && Option.equal String.equal a.keeper b.keeper
  && String.equal a.summary b.summary
  && Option.equal String.equal a.detail b.detail

let activity_kind_of_wire = function
  | Activity_event_kind.Tool_execution _ -> Activity_tool_call
  | Activity_event_kind.Keeper_turn _ -> Activity_turn_complete
  | Activity_event_kind.Other _ -> Activity_other

let activity_keeper (ev : Wire_infra.activity_event_item) =
  match ev.actor_kind with
  | Some "keeper" -> ev.actor_id
  (* Keeper_tool_activity and Keeper_turn_helpers use agent actors. An
     external agent with the same name does not own this Keeper's events. *)
  | Some "agent" ->
      (match ev.kind with
       | Activity_event_kind.Keeper_turn _
       | Tool_execution Keeper_in_turn_tool_executed -> ev.actor_id
       | Tool_execution External_tool_called | Other _ -> None)
  | Some _ | None -> None

let apply_activity_events_backfill (items : Wire_infra.activity_event_item list) t =
  let sorted_items =
    List.sort
      (fun (a : Wire_infra.activity_event_item) b -> Int.compare b.seq a.seq)
      items
  in
  let _seen, rev_rows, rev_entries =
    List.fold_left
      (fun (seen_acc, rows_acc, entries_acc)
           (ev : Wire_infra.activity_event_item) ->
        let key = Int.to_string ev.seq in
        if String_set.mem key seen_acc then (seen_acc, rows_acc, entries_acc)
        else
          let keeper = activity_keeper ev in
          let event_name =
            let name = Activity_event_kind.to_string ev.kind in
            match keeper, ev.actor_kind, ev.actor_id with
            | None, Some actor, Some id -> Printf.sprintf "%s · %s %s" name actor id
            | None, None, Some id -> name ^ " · " ^ id
            | Some _, _, _ | None, _, None -> name
          in
          let summary =
            match ev.subject_id with
            | Some subj -> Printf.sprintf "%s (%s)" event_name subj
            | None -> event_name
          in
          let detail =
            match ev.payload with
            | `Null | `Assoc [] -> None
            | p -> Some (Yojson.Safe.pretty_to_string p)
          in
          let row =
            {
              at_unix = float_of_int ev.ts_ms /. 1000.0;
              kind = activity_kind_of_wire ev.kind;
              keeper;
              summary;
              detail;
            }
          in
          let seen_acc' = String_set.add key seen_acc in
          let entries_acc' = (key, row.at_unix) :: entries_acc in
          let rows_acc' =
            if List.exists (equal_activity_row row) t.activity_events then
              rows_acc
            else row :: rows_acc
          in
          (seen_acc', rows_acc', entries_acc'))
      (t.activity_seen_seqs, [], []) sorted_items
  in
  let new_rows = List.rev rev_rows in
  let new_entries = List.rev rev_entries in
  let combined =
    let merged =
      List.stable_sort
        (fun a b -> Float.compare b.at_unix a.at_unix)
        (new_rows @ t.activity_events)
    in
    List.take max_activity merged
  in
  let min_retained_at =
    if List.length combined < max_activity then None
    else
      match List.rev combined with
      | oldest :: _ -> Some oldest.at_unix
      | [] -> None
  in
  let retained_entries =
    let sorted_entries =
      List.stable_sort
        (fun (_, a) (_, b) -> Float.compare b a)
        (new_entries @ t.activity_seen_entries)
    in
    let rec dedup_take n seen acc = function
      | [] -> List.rev acc
      | _ when n <= 0 -> List.rev acc
      | (k, ts) :: rest ->
          let in_window =
            match min_retained_at with
            | Some min_ts -> ts >= min_ts
            | None -> true
          in
          if (not in_window) || String_set.mem k seen then
            dedup_take n seen acc rest
          else dedup_take (n - 1) (String_set.add k seen) ((k, ts) :: acc) rest
    in
    dedup_take max_activity String_set.empty [] sorted_entries
  in
  let activity_seen_seqs =
    List.fold_left
      (fun acc (k, _) -> String_set.add k acc)
      String_set.empty retained_entries
  in
  anchor_timeline_selection ~prev_t:t
    {
      t with
      activity_events = combined;
      activity_events_loaded = true;
      activity_seen_seqs;
      activity_seen_entries = retained_entries;
    }

let toggle_acting_rail t =
  { t with acting_rail_open = not t.acting_rail_open; acting_selected_index = 0 }

let move_acting_selection ~count ~delta t =
  {
    t with
    acting_selected_index = Text_util.clamp_index count (t.acting_selected_index + delta);
  }

let apply_runtime_trace ~observed_at ~keeper snap t =
  {
    t with
    runtime_trace =
      Observed.settle (Observed.answer ~observed_at (keeper, snap)) t.runtime_trace;
    runtime_trace_keeper = Some keeper;
  }

let reserve_runtime_trace ~keeper ~read t =
  let base =
    match t.runtime_trace_keeper, Observed.to_option t.runtime_trace with
    | Some k, _ when String.equal k keeper -> t.runtime_trace
    | None, Some (k, _) when String.equal k keeper -> t.runtime_trace
    | Some _, _ | None, Some _ | None, None -> Observed.unreported
  in
  {
    t with
    runtime_trace = Observed.reserve read base;
    runtime_trace_keeper = Some keeper;
  }

let sync_runtime_trace_keeper ~keeper t =
  let same_keeper =
    match t.runtime_trace_keeper with
    | Some k -> String.equal k keeper
    | None -> (
        match Observed.to_option t.runtime_trace with
        | Some (k, _) -> String.equal k keeper
        | None -> true)
  in
  if same_keeper then t
  else
    {
      t with
      runtime_trace = Observed.unreported;
      runtime_trace_keeper = Some keeper;
    }

let runtime_trace_for ~keeper t =
  match Observed.to_option t.runtime_trace with
  | Some (k, snap) when String.equal k keeper -> Some snap
  | Some _ | None -> None

let code_right_mode_rank = function
  | Code_file -> 0
  | Code_search_results -> 1
  | Code_git_status -> 2
  | Code_git_branches -> 3
  | Code_git_worktrees -> 4
  | Code_git_blame -> 5
  | Code_git_log -> 6
  | Code_review -> 7
  | Code_lsp_results -> 8

let equal_code_right_mode a b =
  Int.equal (code_right_mode_rank a) (code_right_mode_rank b)

let code_right_mode_label = function
  | Code_file -> Say.make ~ko:"파일" ~en:"File"
  | Code_search_results -> Say.make ~ko:"검색 결과" ~en:"Search"
  | Code_lsp_results -> Say.make ~ko:"언어 서버" ~en:"Language server"
  | Code_git_status -> Say.make ~ko:"Git 상태" ~en:"Git Status"
  | Code_git_branches -> Say.make ~ko:"브랜치" ~en:"Branches"
  | Code_git_worktrees -> Say.make ~ko:"워크트리" ~en:"Worktrees"
  | Code_git_blame -> Say.make ~ko:"Blame" ~en:"Blame"
  | Code_git_log -> Say.make ~ko:"Git 로그" ~en:"Git Log"
  | Code_review -> Say.make ~ko:"변경 검토" ~en:"Review"

(* The rows of a hover answer, as the results pane draws them. *)
let lsp_hover_lines t =
  match Observed.to_option t.code.lsp_answer with
  | Some (Wire_infra.Lsp_hover_text (Some text)) -> String.split_on_char '\n' text
  | Some (Wire_infra.Lsp_hover_text None)
  | Some
      ( Wire_infra.Lsp_locations _
      | Wire_infra.Lsp_symbols _
      | Wire_infra.Lsp_symbol_lookup_result _ )
  | None ->
      []

let set_code_right_mode right_mode t =
  let leaving_search =
    not (equal_code_right_mode right_mode Code_search_results)
  in
  let active_search_query =
    if leaving_search then None else t.code.active_search_query
  in
  let search_result =
    if leaving_search && Observed.is_loading t.code.search_result then
      Observed.unreported
    else t.code.search_result
  in
  keep_a_review_selection
    {
      t with
      code =
        {
          t.code with
          right_mode;
          active_search_query;
          search_result;
          git_scroll_offset = 0;
          name_picker = None;
        };
    }

let cycle_code_git_mode t =
  let next =
    match t.code.right_mode with
    | Code_file | Code_search_results | Code_lsp_results -> Code_git_status
    | Code_git_status -> Code_git_branches
    | Code_git_branches -> Code_git_worktrees
    | Code_git_worktrees -> Code_git_blame
    | Code_git_blame -> Code_git_log
    | Code_git_log -> Code_review
    | Code_review -> Code_file
  in
  set_code_right_mode next t

let set_code_scope scope t =
  if Wire_infra.equal_workspace_scope scope t.code.scope then t
  else { t with code = { empty_code_state with scope } }

let toggle_code_dir dir t =
  let expanded_dirs =
    if String_set.mem dir t.code.expanded_dirs then
      String_set.remove dir t.code.expanded_dirs
    else String_set.add dir t.code.expanded_dirs
  in
  { t with code = { t.code with expanded_dirs } }

let apply_workspace_children ~scope ~dir nodes t =
  if not (Wire_infra.equal_workspace_scope scope t.code.scope) then t
  else
    let children_by_dir = String_map.add dir nodes t.code.children_by_dir in
    let tree_loaded = t.code.tree_loaded || String.equal dir "" in
    { t with code = { t.code with children_by_dir; tree_loaded } }

let apply_workspace_files ~observed_at ~scope catalog t =
  if not (Wire_infra.equal_workspace_scope scope t.code.scope) then t
  else
    {
      t with
      code =
        {
          t.code with
          files_catalog =
            Observed.settle
              (Observed.answer ~observed_at (scope, catalog))
              t.code.files_catalog;
        };
    }

let begin_workspace_search ~query t =
  {
    t with
    search_generation = t.search_generation + 1;
    code =
      {
        t.code with
        active_search_query = Some query;
        right_mode = Code_search_results;
        search_selected_index = 0;
        git_scroll_offset = 0;
        name_picker = None;
      };
  }

let workspace_search_is_current ~scope ~query ~generation t =
  Int.equal generation t.search_generation
  && Wire_infra.equal_workspace_scope scope t.code.scope
  && Option.equal String.equal t.code.active_search_query (Some query)

let apply_workspace_search ~observed_at ~scope
    (result : Wire_infra.workspace_search_result) t =
  if
    (not (Wire_infra.equal_workspace_scope scope t.code.scope))
    || not
         (Option.equal String.equal t.code.active_search_query
            (Some result.query))
  then t
  else
    {
      t with
      code =
        {
          t.code with
          active_search_query = None;
          search_result =
            Observed.settle
              (Observed.answer ~observed_at (scope, result))
              t.code.search_result;
          search_selected_index = 0;
          right_mode = Code_search_results;
          git_scroll_offset = 0;
        };
    }

let set_code_active_file active_file_path t =
  {
    t with
    code =
      {
        t.code with
        active_file_path;
        file_scroll_offset = 0;
        file_cursor_line = 0;
        pending_jump_line = None;
        name_picker = None;
      };
  }

let apply_workspace_file ~observed_at ~scope ~path content t =
  if
    (not (Wire_infra.equal_workspace_scope scope t.code.scope))
    || not (path_matches_active_code ~path t)
  then t
  else
    let last_line =
      max 0
        (List.length (String.split_on_char '\n' content.Wire_infra.content) - 1)
    in
    let file_scroll_offset, file_cursor_line =
      match t.code.pending_jump_line with
      | Some (target_path, line) when String.equal target_path path ->
          let target = min last_line (max 0 (line - 1)) in
          (target, target)
      | Some _ | None -> (
          match Observed.to_option t.code.open_file with
          | Some (previous_scope, previous_path, _)
            when Wire_infra.equal_workspace_scope previous_scope scope
                 && String.equal previous_path path ->
              let cursor = min last_line t.code.file_cursor_line in
              (min cursor t.code.file_scroll_offset, cursor)
          | Some _ | None -> (0, 0))
    in
    {
      t with
      code =
        {
          t.code with
          active_file_path = Some path;
          open_file =
            Observed.settle
              (Observed.answer ~observed_at (scope, path, content))
              t.code.open_file;
          file_scroll_offset;
          file_cursor_line;
          pending_jump_line = None;
          name_picker =
            (match t.code.name_picker with
             | Some picker
               when picker.line = file_cursor_line + 1
                    && String.equal picker.revision content.revision ->
                 Some picker
             | Some _ | None -> None);
        };
    }

(* --- the names on the cursor's line ------------------------------------- *)

let is_name_start c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || Char.equal c '_'

let is_name_char c = is_name_start c || (c >= '0' && c <= '9') || Char.equal c '\''

(* The starts of [needle] in [line] before byte [upto], overlapping ones
   included: the server finds the asked start by this count
   ([Lsp_position.columns_of]), not by words. *)
let starts_before ~line ~needle upto =
  let n = String.length needle in
  let rec count i acc =
    if i >= upto || i + n > String.length line then acc
    else count (i + 1) (if String.equal (String.sub line i n) needle then acc + 1 else acc)
  in
  count 0 0

(* Each name once, at its first start as a whole word, in the order the line
   gives them. A name is an ASCII identifier ([_] and, inside it, digits and
   [']); the server decides what it means. *)
let names_on_line line =
  let len = String.length line in
  let rec name_end j = if j < len && is_name_char line.[j] then name_end (j + 1) else j in
  let rec scan i seen acc =
    if i >= len then List.rev acc
    else if is_name_start line.[i] && (i = 0 || not (is_name_char line.[i - 1])) then
      let j = name_end (i + 1) in
      let name = String.sub line i (j - i) in
      if List.exists (String.equal name) seen then scan j seen acc
      else
        scan j (name :: seen)
          ({ name; occurrence = starts_before ~line ~needle:name i + 1 } :: acc)
    else scan (i + 1) seen acc
  in
  scan 0 [] []

type name_picker_refusal =
  | Picker_not_a_keeper_tree
  | Picker_no_open_file
  | Picker_no_name_on_line

let open_name_picker t =
  match t.code.scope with
  | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> Error Picker_not_a_keeper_tree
  | Wire_infra.Ws_keeper _ -> (
      match open_file_for_current t with
      | None -> Error Picker_no_open_file
      | Some f -> (
          let line =
            List.nth_opt (String.split_on_char '\n' f.Wire_infra.content)
              t.code.file_cursor_line
          in
          match Option.map names_on_line line with
          | None | Some [] -> Error Picker_no_name_on_line
          | Some names ->
              Ok
                {
                  t with
                  code =
                    {
                      t.code with
                      name_picker =
                        Some
                          { line = t.code.file_cursor_line + 1; revision = f.revision;
                            names; selected = 0 };
                    };
                }))

let close_name_picker t = { t with code = { t.code with name_picker = None } }

type outline_refusal = Outline_not_a_keeper_tree | Outline_no_open_file

let outline_ask t =
  match t.code.scope with
  | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> Error Outline_not_a_keeper_tree
  | Wire_infra.Ws_keeper keeper -> (
      match open_file_for_current t with
      | None -> Error Outline_no_open_file
      | Some f -> Ok (Wire_infra.Lsp_outline { keeper; path = f.Wire_infra.path }))

let picked_lsp_request ~question t =
  match t.code.scope, t.code.name_picker, open_file_for_current t with
  | Wire_infra.Ws_keeper keeper, Some picker, Some f -> (
      match List.nth_opt picker.names (Text_util.clamp_index (List.length picker.names) picker.selected) with
      | Some pick ->
          Some
            {
              Wire_infra.keeper;
              question;
              path = f.Wire_infra.path;
              line = picker.line;
              symbol = pick.name;
              occurrence = pick.occurrence;
            }
      | None -> None)
  | (Wire_infra.Ws_project | Wire_infra.Ws_repo _ | Wire_infra.Ws_keeper _), _, _ -> None

let picked_symbol_lookup_ask t =
  match t.code.scope, t.code.name_picker, open_file_for_current t with
  | Wire_infra.Ws_keeper keeper, Some picker, Some _ -> (
      match List.nth_opt picker.names (Text_util.clamp_index (List.length picker.names) picker.selected) with
      | Some pick ->
          Some
            (Wire_infra.Lsp_symbol_lookup
               { keeper; symbol = pick.name; path = None })
      | None -> None)
  | (Wire_infra.Ws_project | Wire_infra.Ws_repo _ | Wire_infra.Ws_keeper _), _, _ -> None

let review_diff_rows ~cols t =
  match Observed.to_option t.code.git_diff with
  | Some (sc, path, (df : Wire_infra.git_diff_snapshot))
    when Wire_infra.equal_workspace_scope sc t.code.scope
         && Option.equal String.equal t.code.active_file_path (Some path) ->
      Code_review_layout.rows
        ~side_by_side:(Code_review_layout.side_by_side ~cols)
        df.rows
  | Some _ | None -> []

let code_review_active t =
  Nav.equal_infra_tab t.active_tab Nav.Infra_code
  &&
  match t.code.right_mode with
  | Code_review -> true
  | Code_file | Code_search_results | Code_lsp_results | Code_git_status
  | Code_git_branches | Code_git_worktrees | Code_git_blame | Code_git_log ->
      false

let step_review_hunk ~cols ~delta t =
  match
    Code_review_layout.step_hunk ~delta ~scroll:t.code.git_scroll_offset
      (review_diff_rows ~cols t)
  with
  | Some git_scroll_offset -> { t with code = { t.code with git_scroll_offset } }
  | None -> t

let open_file_peek ~keeper ~path t =
  {
    t with
    file_peek =
      Some { peek_keeper = keeper; peek_path = path; peek_content = Observed.unreported };
  }

let file_peek_is ~keeper ~path (r : file_peek_read) =
  String.equal r.peek_keeper keeper && String.equal r.peek_path path

let file_peek_state ~keeper ~path t =
  match t.file_peek with
  | Some r when file_peek_is ~keeper ~path r -> r.peek_content
  | Some _ | None -> Observed.unreported

let file_peek_content ~keeper ~path t =
  Observed.to_option (file_peek_state ~keeper ~path t)

let update_file_peek ~keeper ~path f t =
  match t.file_peek with
  | Some r when file_peek_is ~keeper ~path r ->
      { t with file_peek = Some { r with peek_content = f r.peek_content } }
  | Some _ | None -> t

let apply_file_peek ~observed_at ~keeper ~path content t =
  update_file_peek ~keeper ~path
    (fun held -> Observed.settle (Observed.answer ~observed_at content) held)
    t

let fail_file_peek ~keeper ~path ~failure t = update_file_peek ~keeper ~path failure t

let reserve_file_peek ~read ~keeper ~path t =
  update_file_peek ~keeper ~path (Observed.reserve read) t

let drop_file_peek_content t =
  {
    t with
    file_peek =
      Option.map (fun r -> { r with peek_content = Observed.unreported }) t.file_peek;
  }

let apply_git_status ~observed_at ~scope snap t =
  if not (Wire_infra.equal_workspace_scope scope t.code.scope) then t
  else
    keep_a_review_selection
      {
        t with
        code =
          {
            t.code with
            git_status =
              Observed.settle
                (Observed.answer ~observed_at (scope, snap))
                t.code.git_status;
          };
      }

let apply_git_branches ~observed_at ~scope branches t =
  if not (Wire_infra.equal_workspace_scope scope t.code.scope) then t
  else
    {
      t with
      code =
        {
          t.code with
          git_branches =
            Observed.settle
              (Observed.answer ~observed_at (scope, branches))
              t.code.git_branches;
        };
    }

let apply_git_worktrees ~observed_at ~scope wts t =
  if not (Wire_infra.equal_workspace_scope scope t.code.scope) then t
  else
    {
      t with
      code =
        {
          t.code with
          git_worktrees =
            Observed.settle
              (Observed.answer ~observed_at (scope, wts))
              t.code.git_worktrees;
        };
    }

(* Asking shows the results pane at once, empty until the reply: the reply
   for this question, and no earlier one, fills it. *)
let ask_lsp request t =
  let generation = t.lsp_generation + 1 in
  let search_result =
    if Observed.is_loading t.code.search_result then Observed.unreported
    else t.code.search_result
  in
  let code =
    {
      t.code with
      right_mode = Code_lsp_results;
      active_search_query = None;
      search_result;
      lsp_asked = Some request;
      lsp_answer = Observed.unreported;
      lsp_selected_index = 0;
      git_scroll_offset = 0;
      name_picker = None;
    }
  in
  { t with lsp_generation = generation; code }, { Wire_infra.request; generation }

let lsp_attempt_is_current (attempt : Wire_infra.lsp_attempt) t =
  Int.equal attempt.generation t.lsp_generation
  && Option.equal Wire_infra.equal_lsp_ask (Some attempt.request) t.code.lsp_asked

let clear_lsp t =
  let code = t.code in
  let right_mode =
    if equal_code_right_mode code.right_mode Code_lsp_results
    then Code_file else code.right_mode
  in
  let code =
    { code with right_mode; lsp_asked = None; lsp_answer = Observed.absent;
      lsp_selected_index = 0; name_picker = None }
  in
  { t with lsp_generation = t.lsp_generation + 1; code }

let apply_lsp_answer ~observed_at ~attempt answer t =
  if not (lsp_attempt_is_current attempt t) then t
  else
    {
      t with
      code =
        {
          t.code with
          lsp_answer =
            Observed.settle (Observed.answer ~observed_at answer) t.code.lsp_answer;
          lsp_selected_index = 0;
        };
    }

(* The place a selected answer names, when it is in the Keeper's tree: a
   place outside it (the standard library, a package) is shown, not
   opened. *)
let selected_lsp_location t =
  match t.code.lsp_asked, Observed.to_option t.code.lsp_answer with
  | Some ask, Some (Wire_infra.Lsp_locations locations) -> (
      match List.nth_opt locations (Text_util.clamp_index (List.length locations) t.code.lsp_selected_index) with
      | Some (location : Wire_infra.lsp_location) when location.in_workspace ->
          Some (Wire_infra.lsp_ask_keeper ask, location)
      | Some _ | None -> None)
  | Some (Wire_infra.Lsp_outline { keeper; path }), Some (Wire_infra.Lsp_symbols _) -> (
      (* A symbol is in the file the outline was asked about. *)
      let rows = lsp_symbol_rows t in
      match List.nth_opt rows (Text_util.clamp_index (List.length rows) t.code.lsp_selected_index) with
      | Some (_, (symbol : Wire_infra.lsp_symbol)) ->
          Some
            ( keeper,
              { Wire_infra.path; in_workspace = true; line = symbol.line;
                character = symbol.character } )
      | None -> None)
  | Some (Wire_infra.Lsp_symbol_lookup { keeper; _ }),
    Some (Wire_infra.Lsp_symbol_lookup_result _) -> (
      let rows = lsp_symbol_lookup_rows t in
      match List.nth_opt rows (Text_util.clamp_index (List.length rows) t.code.lsp_selected_index) with
      | Some (Lookup_definition d) ->
          Some
            ( keeper,
              { Wire_infra.path = d.path; in_workspace = true;
                line = max 1 d.line; character = 1 } )
      | Some (Lookup_other_place { path; line }) ->
          Some
            ( keeper,
              { Wire_infra.path; in_workspace = true;
                line = max 1 line; character = 1 } )
      | None -> None)
  | Some (Wire_infra.Lsp_at _ | Wire_infra.Lsp_symbol_lookup _),
    Some (Wire_infra.Lsp_symbols _)
  | Some (Wire_infra.Lsp_at _ | Wire_infra.Lsp_outline _),
    Some (Wire_infra.Lsp_symbol_lookup_result _)
  | Some _, (Some (Wire_infra.Lsp_hover_text _) | None)
  | None, _ ->
      None

let apply_git_blame ~observed_at ~scope ~path entries t =
  if
    (not (Wire_infra.equal_workspace_scope scope t.code.scope))
    || not (path_matches_active_code ~path t)
  then t
  else
    {
      t with
      code =
        {
          t.code with
          git_blame =
            Observed.settle
              (Observed.answer ~observed_at (scope, path, entries))
              t.code.git_blame;
        };
    }

let apply_git_log ~observed_at ~scope ~path commits t =
  if
    (not (Wire_infra.equal_workspace_scope scope t.code.scope))
    || not (path_matches_active_code ~path t)
  then t
  else
    {
      t with
      code =
        {
          t.code with
          git_log =
            Observed.settle
              (Observed.answer ~observed_at (scope, path, commits))
              t.code.git_log;
        };
    }

let git_diff_target_matches ~scope ~path t =
  Wire_infra.equal_workspace_scope scope t.code.scope
  && path_matches_active_code ~path t

let apply_git_diff ~observed_at ~scope ~path diff t =
  if not (git_diff_target_matches ~scope ~path t) then t
  else
    {
      t with
      code =
        {
          t.code with
          git_diff =
            Observed.settle
              (Observed.answer ~observed_at (scope, path, diff))
              t.code.git_diff;
        };
    }

let apply_repository_detail ~repo_id ~observed_at obs t =
  {
    t with
    repository_details =
      String_map.add repo_id
        (Observed.settle
           (Observed.answer ~observed_at obs)
           (Option.value ~default:Observed.unreported
              (String_map.find_opt repo_id t.repository_details)))
        t.repository_details;
  }

let repository_detail_for ~repo_id t =
  match String_map.find_opt repo_id t.repository_details with
  | Some slot -> slot
  | None -> Observed.unreported

let fail_repository_detail ~repo_id fail t =
  let prev = repository_detail_for ~repo_id t in
  {
    t with
    repository_details = String_map.add repo_id (fail prev) t.repository_details;
  }
