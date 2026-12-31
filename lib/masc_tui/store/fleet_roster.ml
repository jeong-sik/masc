open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let next_group_axis = function
  | Fleet_state.Group_by_company -> Fleet_state.Group_by_status
  | Fleet_state.Group_by_status -> Fleet_state.Group_by_sandbox
  | Fleet_state.Group_by_sandbox -> Fleet_state.Group_by_runtime
  | Fleet_state.Group_by_runtime -> Fleet_state.Group_by_company

let fleet_health_counts (ks : Wire_keepers_roster.keeper_summary list) :
    Fleet_live_state.fleet_health_counts =
  List.fold_left
    (fun acc (k : Wire_keepers_roster.keeper_summary) ->
      let total = acc.Fleet_live_state.total + 1 in
      match k.health with
      | Wire_keepers_roster.Keeper_failing ->
          { acc with total; Fleet_live_state.failing = acc.Fleet_live_state.failing + 1 }
      | Wire_keepers_roster.Keeper_offline ->
          { acc with total; Fleet_live_state.offline = acc.Fleet_live_state.offline + 1 }
      | Wire_keepers_roster.Keeper_paused ->
          { acc with total; Fleet_live_state.paused = acc.Fleet_live_state.paused + 1 }
      | Wire_keepers_roster.Keeper_healthy
      | Wire_keepers_roster.Keeper_working
      | Wire_keepers_roster.Keeper_booting
      | Wire_keepers_roster.Keeper_idle
      | Wire_keepers_roster.Keeper_degraded
      | Wire_keepers_roster.Keeper_recovering
        when k.paused ->
          { acc with total; Fleet_live_state.paused = acc.Fleet_live_state.paused + 1 }
      | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_booting ->
          { acc with total; Fleet_live_state.active = acc.Fleet_live_state.active + 1; Fleet_live_state.working = acc.Fleet_live_state.working + 1 }
      | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering ->
          { acc with total; Fleet_live_state.active = acc.Fleet_live_state.active + 1; Fleet_live_state.degraded = acc.Fleet_live_state.degraded + 1 }
      | Wire_keepers_roster.Keeper_healthy ->
          if Option.is_some k.active_turn then
            { acc with total; Fleet_live_state.active = acc.Fleet_live_state.active + 1; Fleet_live_state.working = acc.Fleet_live_state.working + 1 }
          else
            { acc with total; Fleet_live_state.active = acc.Fleet_live_state.active + 1; Fleet_live_state.healthy = acc.Fleet_live_state.healthy + 1 }
      | Wire_keepers_roster.Keeper_idle ->
          if Option.is_some k.active_turn then
            { acc with total; Fleet_live_state.active = acc.Fleet_live_state.active + 1; Fleet_live_state.working = acc.Fleet_live_state.working + 1 }
          else if k.keepalive_running then
            { acc with total; Fleet_live_state.active = acc.Fleet_live_state.active + 1; Fleet_live_state.healthy = acc.Fleet_live_state.healthy + 1 }
          else { acc with total; Fleet_live_state.offline = acc.Fleet_live_state.offline + 1 })
    {
      Fleet_live_state.total = 0;
      active = 0;
      working = 0;
      healthy = 0;
      degraded = 0;
      failing = 0;
      paused = 0;
      offline = 0;
    }
    ks

let adjust_scroll = Store_scroll.adjust_scroll
let adjust_grouped_scroll = Store_scroll.adjust_grouped_scroll

let filter_matched_keepers t =
  let q = String.trim t.Fleet_state.filter_query in
  let base = Fleet_state.keepers_list t in
  if String.equal q "" then base
  else
    List.filter
      (fun (k : Wire_keepers_roster.keeper_summary) ->
        Text_util.contains_ci ~needle:q k.name
        || Text_util.contains_ci ~needle:q k.company
        || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q)
             (Wire_keepers_roster.keeper_runtime_id k)
        ||
        match k.model_id with
        | Some m -> Text_util.contains_ci ~needle:q m
        | None -> false)
      base

type companies_nav_row =
  | Nav_company_collapsed of string
  | Nav_keeper of Wire_keepers_roster.keeper_summary

(* The place of a Keeper's group on the chosen axis, and its label. Companies
   and runtimes have no order of their own, so their groups share a place. *)
let group_of_keeper t (k : Wire_keepers_roster.keeper_summary) =
  match t.Fleet_state.group_axis with
  | Fleet_state.Group_by_company -> (0, k.company)
  | Fleet_state.Group_by_status -> (
      match k.health with
      | Wire_keepers_roster.Keeper_failing -> (0, "Failing")
      | Wire_keepers_roster.Keeper_degraded -> (1, "Degraded")
      | Wire_keepers_roster.Keeper_working -> (2, "Working")
      | Wire_keepers_roster.Keeper_healthy -> (3, "Healthy")
      | Wire_keepers_roster.Keeper_recovering -> (4, "Recovering")
      | Wire_keepers_roster.Keeper_booting -> (5, "Booting")
      | Wire_keepers_roster.Keeper_idle -> (6, "Idle")
      | Wire_keepers_roster.Keeper_paused -> (7, "Paused")
      | Wire_keepers_roster.Keeper_offline -> (8, "Offline"))
  | Fleet_state.Group_by_sandbox -> (
      match Fleet_state.String_map.find_opt k.name t.Fleet_state.sandbox_profiles with
      | Some Wire_keepers_roster.Profile_microvm -> (0, "microVM")
      | Some Wire_keepers_roster.Profile_remote_ssh -> (1, "Remote SSH")
      | Some Wire_keepers_roster.Profile_docker -> (2, "Docker")
      | Some (Wire_keepers_roster.Profile_other s) ->
          let trimmed = String.trim s in
          (3, if String.equal trimmed "" then "Other" else trimmed)
      | None -> (3, "Unreported"))
  | Fleet_state.Group_by_runtime ->
      ( 0
      , match k.runtime with
        | Wire_keepers_roster.Runs_on id -> id
        | Wire_keepers_roster.Runtime_unassigned -> "(unassigned)"
        | Wire_keepers_roster.Runtime_not_loaded -> "(not loaded)" )

let group_key_of_keeper t k = snd (group_of_keeper t k)

let runtime_say = function
  | Wire_keepers_roster.Runs_on runtime_id -> Say.literal runtime_id
  | Wire_keepers_roster.Runtime_unassigned -> Say.make ~ko:"미배정" ~en:"unassigned"
  | Wire_keepers_roster.Runtime_not_loaded ->
      Say.make ~ko:"쓸 모델 설정 없음" ~en:"no usable model settings"

type standing =
  | Stopped
  | Failing
  | Running

let standing (keeper : Wire_keepers_roster.keeper_summary) =
  if keeper.paused then Stopped
  else
    match keeper.health with
    | Wire_keepers_roster.Keeper_paused | Wire_keepers_roster.Keeper_offline -> Stopped
    | Wire_keepers_roster.Keeper_failing
    | Wire_keepers_roster.Keeper_degraded
    | Wire_keepers_roster.Keeper_recovering ->
        Failing
    | Wire_keepers_roster.Keeper_healthy
    | Wire_keepers_roster.Keeper_working
    | Wire_keepers_roster.Keeper_idle
    | Wire_keepers_roster.Keeper_booting ->
        Running

let path_rest_for ~(keeper : Wire_keepers_roster.keeper_summary) t =
  let runnable =
    keeper.keepalive_running
    &&
    match standing keeper with
    | Stopped -> false
    | Failing | Running -> true
  in
  if not runnable then None
  else
    match Fleet_state.String_map.find_opt keeper.name t.Fleet_state.keeper_diagnostics with
    | Some { runtime_path_rest = Some r; phase; _ }
      when (match Wire_keeper_diagnostics.classify_path_rest_status r.status with
            | Wire_keeper_diagnostics.Path_rest_resting -> true
            | Wire_keeper_diagnostics.Path_rest_other _ -> false)
           && (match r.release_at_unix with
               | Some ts when t.Fleet_state.wall_unix > 0.0 && ts <= t.Fleet_state.wall_unix -> false
               | Some _ | None -> true)
           && not
                (match Option.map Wire_keeper_diagnostics.classify_keeper_phase phase with
                | Some
                    ( Wire_keeper_diagnostics.Phase_paused
                    | Wire_keeper_diagnostics.Phase_stopped
                    | Wire_keeper_diagnostics.Phase_offline ) ->
                    true
                | Some (Wire_keeper_diagnostics.Phase_other _) | None -> false) ->
        Some r
    | Some _ | None -> None

let roster_priority_rank ~has_attention ?path_rest
    (k : Wire_keepers_roster.keeper_summary) =
  if has_attention then 0
  else
    match k.health with
    | Wire_keepers_roster.Keeper_failing -> 1
    | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering -> 2
    | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_booting ->
        if Option.is_some path_rest then 2 else 3
    | Wire_keepers_roster.Keeper_healthy -> (
        if Option.is_some path_rest then 2
        else match k.active_turn with Some _ -> 3 | None -> 4)
    | Wire_keepers_roster.Keeper_idle -> (
        if Option.is_some path_rest then 2
        else match k.active_turn with Some _ -> 3 | None -> 5)
    | Wire_keepers_roster.Keeper_paused -> 5
    | Wire_keepers_roster.Keeper_offline -> 6

let sort_roster_keepers ?attention_names t ks =
  let effective_attention_names =
    match attention_names with
    | Some names -> names
    | None -> t.Fleet_state.attention_names
  in
  let rank (k : Wire_keepers_roster.keeper_summary) =
    let has_attention = Fleet_state.String_set.mem k.name effective_attention_names in
    let path_rest = path_rest_for ~keeper:k t in
    roster_priority_rank ~has_attention ?path_rest k
  in
  List.stable_sort
    (fun (a : Wire_keepers_roster.keeper_summary) (b : Wire_keepers_roster.keeper_summary) ->
      let c = Int.compare (rank a) (rank b) in
      if c <> 0 then c else String.compare a.name b.name)
    ks

let complete_roster t =
  not t.Fleet_state.roster_truncated && not (Observed.is_stale t.keepers)

let company_groups_with_costs ?attention ?now_unix ~keeper_costs_24h t =
  let sandbox_profiles = Fleet_state.String_map.bindings t.Fleet_state.sandbox_profiles in
  let turn_pulses = Fleet_state.String_map.bindings t.Fleet_state.turn_pulses in
  let now_unix =
    match now_unix with
    | Some _ as n -> n
    | None -> if Float.is_finite t.Fleet_state.wall_unix && t.Fleet_state.wall_unix > 0.0 then Some t.Fleet_state.wall_unix else None
  in
  Keeper_companies.group_by_company ?attention ~sandbox_profiles ~keeper_costs_24h
    ?now_unix ~turn_pulses
    (filter_matched_keepers t)
  |> List.map (fun (g : Keeper_companies.company_group) ->
       let turns_complete = g.turns_complete && complete_roster t in
       { g with keepers = sort_roster_keepers t g.keepers; turns_complete;
                cost_24h_usd = if complete_roster t then g.cost_24h_usd else Observed.unreported;
                sparkline_24h = if turns_complete then g.sparkline_24h else [] })

let company_groups ?attention ?now_unix t =
  company_groups_with_costs ?attention ?now_unix ~keeper_costs_24h:Observed.unreported t

let grouped_keepers ?attention ?now_unix ?(keeper_costs_24h = Observed.unreported) t =
  match t.Fleet_state.group_axis with
  | Fleet_state.Group_by_company ->
      company_groups_with_costs ?attention ?now_unix ~keeper_costs_24h t
  | Fleet_state.Group_by_status | Fleet_state.Group_by_sandbox | Fleet_state.Group_by_runtime ->
      let matched = filter_matched_keepers t in
      let now_opt =
        match now_unix with
        | Some _ as n -> n
        | None ->
            if Float.is_finite t.Fleet_state.wall_unix && t.Fleet_state.wall_unix > 0.0 then
              Some t.Fleet_state.wall_unix
            else None
      in
      let attn_by_keeper =
        match attention with
        | None -> Fleet_state.String_map.empty
        | Some items ->
            List.fold_left
              (fun acc (it : Keeper_companies.attention_item) ->
                match it.keeper with
                | None -> acc
                | Some kn ->
                    let prev =
                      Option.value ~default:0 (Fleet_state.String_map.find_opt kn acc)
                    in
                    Fleet_state.String_map.add kn (prev + 1) acc)
              Fleet_state.String_map.empty items
      in
      let cost_of = Keeper_companies.group_cost keeper_costs_24h in
      let buckets =
        List.fold_left
          (fun acc (k : Wire_keepers_roster.keeper_summary) ->
            let place, key = group_of_keeper t k in
            let prev =
              match Fleet_state.String_map.find_opt key acc with
              | Some (_, ks) -> ks
              | None -> []
            in
            Fleet_state.String_map.add key (place, k :: prev) acc)
          Fleet_state.String_map.empty matched
      in
      let groups =
        Fleet_state.String_map.fold
          (fun bucket_key (place, rev_ks) acc ->
            let ks = sort_roster_keepers t rev_ks in
            let running_count = ref 0 in
            let working_count = ref 0 in
            let failing_count = ref 0 in
            let paused_count = ref 0 in
            let attention_count = ref 0 in
            let microvm_count = ref 0 in
            let ssh_count = ref 0 in
            let docker_count = ref 0 in
            let turns_24h = ref 0 in
            let complete = ref 0 in
            let spark_slots = Array.make Wire_turn_pulse.pulse_window_slots_24h 0.0 in
            let has_spark = ref false in
            List.iter
              (fun (k : Wire_keepers_roster.keeper_summary) ->
                if k.keepalive_running && not k.paused then incr running_count;
                (match k.health with
                 | Wire_keepers_roster.Keeper_working -> incr working_count
                 | Wire_keepers_roster.Keeper_failing -> incr failing_count
                 | Wire_keepers_roster.Keeper_paused -> incr paused_count
                 | Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_idle
                 | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering
                 | Wire_keepers_roster.Keeper_booting | Wire_keepers_roster.Keeper_offline -> ());
                attention_count :=
                  !attention_count
                  + Option.value ~default:0 (Fleet_state.String_map.find_opt k.name attn_by_keeper);
                (match Fleet_state.String_map.find_opt k.name t.Fleet_state.sandbox_profiles with
                 | Some Wire_keepers_roster.Profile_microvm -> incr microvm_count
                 | Some Wire_keepers_roster.Profile_remote_ssh -> incr ssh_count
                 | Some Wire_keepers_roster.Profile_docker -> incr docker_count
                 | Some (Wire_keepers_roster.Profile_other _) | None -> ());
                match (now_opt, Fleet_state.String_map.find_opt k.name t.Fleet_state.turn_pulses) with
                | Some now_u, Some pulse ->
                    if Wire_turn_pulse.covers_window ~now_unix:now_u pulse then incr complete;
                    turns_24h :=
                      !turns_24h
                      + Wire_turn_pulse.turns_24h_of_pulse ~now_unix:now_u pulse;
                    let sp =
                      Wire_turn_pulse.sparkline_24h_of_pulse ~now_unix:now_u pulse
                    in
                    List.iteri
                      (fun i v ->
                        if i < Array.length spark_slots then begin
                          spark_slots.(i) <- spark_slots.(i) +. v;
                          has_spark := true
                        end)
                      sp
                | (Some _ | None), (Some _ | None) -> ())
              ks;
            let turns_complete = complete_roster t && !complete = List.length ks in
            let grp : Keeper_companies.company_group =
              {
                company = bucket_key;
                keepers = ks;
                running_count = !running_count;
                working_count = !working_count;
                failing_count = !failing_count;
                paused_count = !paused_count;
                attention_count = !attention_count;
                microvm_count = !microvm_count;
                ssh_count = !ssh_count;
                docker_count = !docker_count;
                turns_24h = !turns_24h;
                turns_complete;
                cost_24h_usd = if complete_roster t then cost_of ks else Observed.unreported;
                sparkline_24h =
                  if !has_spark && turns_complete then Array.to_list spark_slots else [];
              }
            in
            (place, grp) :: acc)
          buckets []
      in
      List.sort
        (fun (place_a, (a : Keeper_companies.company_group))
             (place_b, (b : Keeper_companies.company_group)) ->
          let c =
            match t.Fleet_state.group_axis with
            | Fleet_state.Group_by_status | Fleet_state.Group_by_sandbox ->
                Int.compare place_a place_b
            | Fleet_state.Group_by_runtime | Fleet_state.Group_by_company ->
                Int.compare (List.length b.keepers) (List.length a.keepers)
          in
          if c <> 0 then c else String.compare a.company b.company)
        groups
      |> List.map snd

let companies_nav_rows t =
  let groups = grouped_keepers t in
  List.concat_map
    (fun (g : Keeper_companies.company_group) ->
      if Fleet_state.String_set.mem g.company t.Fleet_state.collapsed_companies then
        [ Nav_company_collapsed g.company ]
      else List.map (fun k -> Nav_keeper k) g.keepers)
    groups

let filtered_keepers t =
  let matched = filter_matched_keepers t in
  match t.Fleet_state.fleet_mode with
  | Nav.Fleet_companies ->
      let groups = grouped_keepers t in
      let uncollapsed =
        List.concat_map
          (fun (g : Keeper_companies.company_group) ->
            if Fleet_state.String_set.mem g.company t.Fleet_state.collapsed_companies then []
            else g.keepers)
          groups
      in
      if uncollapsed <> [] then uncollapsed
      else List.concat_map (fun (g : Keeper_companies.company_group) -> g.keepers) groups
  | Nav.Fleet_attention -> sort_roster_keepers t matched
  | Nav.Fleet_pulse_wall ->
      List.stable_sort
        (fun (a : Wire_keepers_roster.keeper_summary) (b : Wire_keepers_roster.keeper_summary) ->
          let turns name =
            match Fleet_state.String_map.find_opt name t.Fleet_state.turn_pulses with
            | Some pulse -> Wire_turn_pulse.turns_24h_of_pulse ~now_unix:t.Fleet_state.wall_unix pulse
            | None -> 0
          in
          let c = Int.compare (turns b.name) (turns a.name) in
          if c <> 0 then c else String.compare a.name b.name)
        matched
  | Nav.Fleet_personal -> matched

let tasks_done_24h_by t =
  Option.bind
    (Observed.to_option t.Fleet_state.shell)
    (fun (shell : Wire_dashboard_shell.dashboard_shell) -> shell.tasks_done_24h_by_assignee)
  |> Option.map (fun rows ->
         let counts = Fleet_state.String_map.of_list rows in
         fun name ->
           Option.value ~default:0 (Fleet_state.String_map.find_opt name counts))

let sandbox_profile_of ~keeper t =
  Fleet_state.String_map.find_opt keeper t.Fleet_state.sandbox_profiles

let fleet_infra_counts t =
  Fleet_state.String_map.fold
    (fun _ prof (vm, ssh, dock) ->
      match prof with
      | Wire_keepers_roster.Profile_microvm -> (vm + 1, ssh, dock)
      | Wire_keepers_roster.Profile_remote_ssh -> (vm, ssh + 1, dock)
      | Wire_keepers_roster.Profile_docker -> (vm, ssh, dock + 1)
      | Wire_keepers_roster.Profile_other _ -> (vm, ssh, dock))
    t.Fleet_state.sandbox_profiles (0, 0, 0)

let set_wall_unix w t =
  if Float.is_finite w && w > t.Fleet_state.wall_unix then { t with Fleet_state.wall_unix = w } else t

let full_pulse ~now_unix ~keeper t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.turn_pulses with
  | Some pulse when not (Observed.is_stale t.keepers)
                    && Wire_turn_pulse.covers_window ~now_unix pulse -> Some pulse
  | Some _ | None -> None

let sparkline_24h ~now_unix ~keeper t =
  match full_pulse ~now_unix ~keeper t with
  | Some pulse -> Wire_turn_pulse.sparkline_24h_of_pulse ~now_unix pulse
  | None -> []

let aggregate_sparkline_24h ~now_unix ~keepers t =
  if keepers = [] || not (complete_roster t) then []
  else
    let counts = Array.make Wire_turn_pulse.pulse_window_slots_24h 0. in
    let add keeper =
      match full_pulse ~now_unix ~keeper t with
      | None -> false
      | Some pulse ->
          Array.iteri (fun i n -> counts.(i) <- counts.(i) +. Float.of_int n)
            (Wire_turn_pulse.aligned_24h_slot_counts ~now_unix pulse);
          true
    in
    if List.for_all add (List.sort_uniq String.compare keepers)
    then Array.to_list counts
    else []

let keeper_turns_24h ~now_unix ~keeper t =
  Option.map (Wire_turn_pulse.turns_24h_of_pulse ~now_unix)
    (full_pulse ~now_unix ~keeper t)

let selected_keeper_summary t =
  let ks = filtered_keepers t in
  match t.Fleet_state.selected_keeper with
  | Some name -> (
      match
        List.find_opt
          (fun (k : Wire_keepers_roster.keeper_summary) -> String.equal k.name name)
          ks
      with
      | Some k -> Some k
      | None -> List.nth_opt ks (Text_util.clamp_index (List.length ks) t.Fleet_state.selected_index))
  | None -> List.nth_opt ks (Text_util.clamp_index (List.length ks) t.Fleet_state.selected_index)

let selected_company_keeper t =
  let groups = company_groups t in
  let total = List.length groups in
  if total = 0 then None
  else
    let by_name =
      match t.Fleet_state.selected_keeper with
      | None -> None
      | Some name ->
          List.find_map
            (fun (g : Keeper_companies.company_group) ->
              List.find_opt
                (fun (k : Wire_keepers_roster.keeper_summary) ->
                  String.equal k.name name)
                g.keepers)
            groups
    in
    match by_name with
    | Some _ as k -> k
    | None -> (
        match List.nth_opt groups (Text_util.clamp_index total t.Fleet_state.selected_index) with
        | Some g -> (
            match g.keepers with lead :: _ -> Some lead | [] -> None)
        | None -> None)

let apply_shell ~observed_at shell t =
  {
    t with
    Fleet_state.shell = Observed.settle (Observed.answer ~observed_at shell) t.Fleet_state.shell;
    raw_shell_scorecard = Some shell.scorecard_24h;
  }

let index_of_keeper_name name (ks : Wire_keepers_roster.keeper_summary list) =
  let rec find i = function
    | [] -> None
    | (k : Wire_keepers_roster.keeper_summary) :: rest ->
        if String.equal k.name name then Some i else find (i + 1) rest
  in
  find 0 ks

let resolve_current_index t (ks : Wire_keepers_roster.keeper_summary list) =
  let len = List.length ks in
  match t.Fleet_state.selected_keeper with
  | Some name -> (
      match index_of_keeper_name name ks with
      | Some idx -> idx
      | None -> Text_util.clamp_index len t.Fleet_state.selected_index)
  | None -> Text_util.clamp_index len t.Fleet_state.selected_index

let visual_row_for_selection t ~selected_index ~selected_keeper =
  match t.Fleet_state.fleet_mode with
  | Nav.Fleet_attention | Nav.Fleet_pulse_wall | Nav.Fleet_personal ->
      (selected_index, selected_index)
  | Nav.Fleet_companies -> (
      let groups = grouped_keepers t in
      match selected_keeper with
      | None -> (selected_index, selected_index)
      | Some want ->
          let rec walk_groups row = function
            | [] -> (selected_index, selected_index)
            | (g : Keeper_companies.company_group) :: rest ->
                let hdr_row = row in
                if Fleet_state.String_set.mem g.company t.Fleet_state.collapsed_companies then
                  if
                    List.exists
                      (fun (k : Wire_keepers_roster.keeper_summary) ->
                        String.equal k.name want)
                      g.keepers
                  then (hdr_row, hdr_row)
                  else walk_groups (row + 1) rest
                else
                  let rec walk_members first r = function
                    | [] -> walk_groups r rest
                    | (k : Wire_keepers_roster.keeper_summary) :: ks ->
                        if String.equal k.name want then
                          ((if first then hdr_row else r), r)
                        else walk_members false (r + 1) ks
                  in
                  walk_members true (row + 1) g.keepers
          in
          walk_groups 0 groups)

let sync_selection_after_change ~prev_index ~reset_scroll ~clear_if_empty next =
  let visible = filtered_keepers next in
  let len = List.length visible in
  let n_groups = List.length (company_groups next) in
  let pulse_scroll_offset =
    if reset_scroll || n_groups = 0 then 0
    else min next.Fleet_state.pulse_scroll_offset (max 0 (n_groups - 1))
  in
  (* A roster refresh can remove the company the cursor sits on while its
     collapsed flag stays set. Keep the header selection only while its row is
     still one of the navigable rows. *)
  let selected_collapsed_company =
    match next.Fleet_state.selected_collapsed_company with
    | None -> None
    | Some company ->
        let still_navigable =
          List.exists
            (function
              | Nav_company_collapsed name -> String.equal name company
              | Nav_keeper _ -> false)
            (companies_nav_rows next)
        in
        if still_navigable then Some company else None
  in
  if len = 0 then
    let selected_keeper = if clear_if_empty then None else next.Fleet_state.selected_keeper in
    {
      next with
      Fleet_state.selected_index = 0;
      scroll_offset = 0;
      pulse_scroll_offset;
      selected_keeper;
      selected_collapsed_company;
    }
  else
    let selected_index, selected_keeper =
      match next.Fleet_state.selected_keeper with
      | Some name -> (
          match index_of_keeper_name name visible with
          | Some idx -> (idx, Some name)
          | None ->
              let idx = Text_util.clamp_index len prev_index in
              let kp =
                match List.nth_opt visible idx with
                | Some k -> Some k.name
                | None -> None
              in
              (idx, kp))
      | None ->
          let idx = Text_util.clamp_index len prev_index in
          let kp =
            match List.nth_opt visible idx with
            | Some k -> Some k.name
            | None -> None
          in
          (idx, kp)
    in
    let header_row, vis_row =
      visual_row_for_selection next ~selected_index ~selected_keeper
    in
    let base_scroll = if reset_scroll then 0 else next.Fleet_state.scroll_offset in
    let scroll_offset =
      adjust_grouped_scroll ~scroll:base_scroll ~header_row vis_row
    in
    {
      next with
      Fleet_state.selected_index;
      scroll_offset;
      pulse_scroll_offset;
      selected_keeper;
      selected_collapsed_company;
    }

let roster_keeper_with_turn t (keeper : Wire_keepers_roster.keeper_summary) =
  match Observed.to_option t.Fleet_state.turns with
  | Some rows -> Fleet_turns.overlay_turn_on_keeper rows keeper
  | None ->
      (match Fleet_state.String_map.find_opt keeper.name t.Fleet_state.turn_preview_updates with
       | Some update -> Fleet_turns.apply_keeper_preview update keeper
       | None -> keeper)

let settle_keepers ~observed_at ks t =
  let ks = List.map (roster_keeper_with_turn t) ks in
  { t with Fleet_state.keepers = Observed.settle (Observed.answer ~observed_at ks) t.Fleet_state.keepers }

let sync_roster_selection ~previous next =
  let prev_index = resolve_current_index previous (filtered_keepers previous) in
  sync_selection_after_change ~prev_index ~reset_scroll:false ~clear_if_empty:true next

let apply_keepers ~observed_at ks t =
  settle_keepers ~observed_at ks t |> sync_roster_selection ~previous:t

let apply_roster ~observed_at (roster : Wire_keepers_roster.keepers_roster) t =
  apply_keepers ~observed_at roster.keepers
    { t with Fleet_state.unreadable_keepers = roster.unreadable; declared_keepers = roster.declared }

let apply_roster_extras (extras : Wire_keepers_roster.keeper_roster_extras) t =
  let sandbox_profiles =
    List.fold_left
      (fun acc (name, prof) -> Fleet_state.String_map.add name prof acc)
      Fleet_state.String_map.empty extras.sandbox_profiles
  in
  let candle_balances_milli =
    List.fold_left
      (fun acc (name, bal) -> Fleet_state.String_map.add name bal acc)
      Fleet_state.String_map.empty extras.candle_balances_milli
  in
  (* The roster read carries every keeper's pulse, so it replaces the map: a
     keeper whose row no longer sends one has none. *)
  let turn_pulses =
    List.fold_left
      (fun acc (name, pulse) -> Fleet_state.String_map.add name pulse acc)
      Fleet_state.String_map.empty extras.turn_pulses
  in
  let keeper_diagnostics =
    List.fold_left
      (fun acc (name, diag) -> Fleet_state.String_map.add name diag acc)
      Fleet_state.String_map.empty extras.diagnostics
  in
  {
    t with
    sandbox_profiles;
    candle_balances_milli;
    Fleet_state.candle_summary_fallback = extras.candle_summary;
    turn_pulses;
    keeper_diagnostics;
    Fleet_state.roster_total = extras.roster_total;
    Fleet_state.roster_truncated = extras.roster_truncated;
  }

let clear_roster_read_order t =
  { t with Fleet_state.roster_read_order = Roster_order.empty;
           candle_balances_milli = Fleet_state.String_map.empty; candle_summary_fallback = None }

let roster_observer_instance_id t =
  if Observed.is_value t.Fleet_state.keepers then Roster_order.observer_instance_id t.Fleet_state.roster_read_order
  else None

let can_read_roster_member ~keeper t = Roster_order.has_member ~keeper t.Fleet_state.roster_read_order
let roster_refresh_required t = Roster_order.awaits_roster t.Fleet_state.roster_read_order

let require_roster_read ~since t =
  { t with Fleet_state.keepers = Observed.invalidate t.Fleet_state.keepers;
    roster_read_order = Roster_order.await_roster ~since t.Fleet_state.roster_read_order }

let current_roster_read ~started_at t = Roster_order.admits_roster ~started_at t.Fleet_state.roster_read_order

let current_keeper_row_read ~keeper ~started_at t =
  Roster_order.admits_row ~keeper ~started_at t.Fleet_state.roster_read_order

let applied_keeper_row ~keeper ~started_at ~before t =
  Roster_order.installed_row ~keeper ~started_at
    ~before:before.Fleet_state.roster_read_order t.Fleet_state.roster_read_order

(* A known member can move between the readable and unreadable lists. *)
let replace_roster_member name_of keeper replacement rows =
  let matches row = String.equal (name_of row) keeper in
  match replacement with
  | None -> List.filter (fun row -> not (matches row)) rows
  | Some value when List.exists matches rows ->
      List.map (fun row -> if matches row then value else row) rows
  | Some value ->
      let rec insert = function
        | [] -> [value]
        | head :: _ as rest when String.compare keeper (name_of head) < 0 -> value :: rest
        | head :: tail -> head :: insert tail
      in
      insert rows

let patch_roster_row keeper row t =
  let summary, unreadable, declared, extras = match row with
    | Wire_keepers_roster.Listed (summary, extras) ->
        Some (roster_keeper_with_turn t summary), None, None, Some extras
    | Unreadable (unreadable, extras) -> None, Some unreadable, None, Some extras
    | Declared_only (declared, extras) -> None, None, Some declared, Some extras
    | Not_listed -> None, None, None, None in
  let patch_extra field map =
    match Option.bind extras field with
    | Some value -> Fleet_state.String_map.add keeper value map
    | None -> Fleet_state.String_map.remove keeper map in
  { t with
    Fleet_state.keepers = Observed.map (replace_roster_member
      (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) keeper summary) t.Fleet_state.keepers;
    unreadable_keepers = replace_roster_member
      (fun (u : Wire_keepers_roster.unreadable_keeper) -> u.name) keeper unreadable t.Fleet_state.unreadable_keepers;
    declared_keepers = replace_roster_member
      (fun (d : Wire_keepers_roster.declared_keeper) -> d.name) keeper declared t.Fleet_state.declared_keepers;
    sandbox_profiles = patch_extra (fun ex -> ex.sandbox_profile) t.Fleet_state.sandbox_profiles;
    candle_balances_milli = (match t.Fleet_state.candle_summary_fallback with
      | Some (Wire_keepers_roster.Candle_ready _) ->
          patch_extra (fun ex -> ex.balance_milli) t.Fleet_state.candle_balances_milli
      | None | Some (Candle_off | Candle_disabled _) -> Fleet_state.String_map.empty);
    turn_pulses = patch_extra (fun ex -> ex.pulse) t.Fleet_state.turn_pulses;
    keeper_diagnostics = patch_extra (fun ex -> ex.diagnostics) t.Fleet_state.keeper_diagnostics }

let observe_keeper_row ~keeper ~started_at (row, candle) t =
  match Roster_order.note_candle ~started_at candle t.Fleet_state.roster_read_order with
  | Older_projection at -> require_roster_read ~since:at t
  | Changed_projection order ->
      require_roster_read ~since:started_at
        { t with Fleet_state.roster_read_order = order; candle_summary_fallback = candle;
                 candle_balances_milli = Fleet_state.String_map.empty }
  | Current_projection order ->
      let next =
        { t with Fleet_state.roster_read_order = order; candle_summary_fallback = Roster_order.candle order } in
      match row with
      | Wire_keepers_roster.Not_listed -> require_roster_read ~since:started_at next
      | Listed _ | Unreadable _ | Declared_only _ ->
          if not (can_read_roster_member ~keeper next) then require_roster_read ~since:started_at next
          else
            patch_roster_row keeper row
              { next with Fleet_state.roster_read_order = Roster_order.add_row ~keeper ~started_at row order }
            |> sync_roster_selection ~previous:t

let observe_roster ~observer_instance_id ~started_at ~observed_at (roster : Wire_keepers_roster.keepers_roster) extras t =
  let candle = Option.bind extras (fun (ex : Wire_keepers_roster.keeper_roster_extras) -> ex.candle_summary) in
  match
    Roster_order.note_roster_candle ~observer_instance_id ~started_at candle t.Fleet_state.roster_read_order
  with
  | Older_projection at -> require_roster_read ~since:at t
  | Current_projection order | Changed_projection order ->
      let names =
        List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) roster.keepers
        @ List.map (fun (u : Wire_keepers_roster.unreadable_keeper) -> u.name) roster.unreadable
        @ List.map (fun (d : Wire_keepers_roster.declared_keeper) -> d.name) roster.declared in
      let total =
        Option.bind extras (fun (ex : Wire_keepers_roster.keeper_roster_extras) ->
            if ex.roster_truncated then None else ex.roster_total) in
      let settled = Roster_order.settle_roster ~observer_instance_id ~started_at ~names ~total order in
      let next = settle_keepers ~observed_at roster.keepers
          { t with Fleet_state.roster_read_order = settled.order; unreadable_keepers = roster.unreadable;
                   declared_keepers = roster.declared } in
      let next = match extras with
        | Some ex -> apply_roster_extras ex next
        | None -> { next with Fleet_state.roster_total = None; roster_truncated = false;
                              sandbox_profiles = Fleet_state.String_map.empty } in
      let candle_summary_fallback = Roster_order.candle settled.order in
      let candle_balances_milli = match candle_summary_fallback with
        | Some (Wire_keepers_roster.Candle_ready _) -> next.Fleet_state.candle_balances_milli
        | None when Option.is_none observer_instance_id && Option.is_some extras ->
            (* An older, unscoped server can supply balances without a summary. *)
            next.Fleet_state.candle_balances_milli
        | None | Some (Candle_off | Candle_disabled _) -> Fleet_state.String_map.empty in
      let next = { next with Fleet_state.candle_summary_fallback; candle_balances_milli } in
      let next =
        List.fold_left (fun acc (keeper, row) -> patch_roster_row keeper row acc) next settled.newer_rows
        |> sync_roster_selection ~previous:t in
      if settled.newer_row_unlisted then require_roster_read ~since:started_at next else next

let diagnostics_for ~keeper t = Fleet_state.String_map.find_opt keeper t.Fleet_state.keeper_diagnostics

let has_persisted_op_match f (messages : Wire_chat_history.chat_message list) op_ids =
  List.exists
    (fun row ->
      match f row with
      | Some id -> List.exists (String.equal id) op_ids
      | None -> false)
    messages

let set_attention_names attention_names t =
  if Fleet_state.String_set.equal attention_names t.Fleet_state.attention_names then t
  else
    let next = { t with Fleet_state.attention_names } in
    sync_selection_after_change ~prev_index:t.Fleet_state.selected_index ~reset_scroll:false
      ~clear_if_empty:false next

let set_fleet_mode fleet_mode t =
  let next = { t with fleet_mode; Fleet_state.selected_collapsed_company = None } in
  sync_selection_after_change ~prev_index:0 ~reset_scroll:true
    ~clear_if_empty:false next

let cycle_fleet_mode dir t =
  let next_mode =
    match dir with
    | Keymap.Next -> Nav.next_keepers_fleet_mode t.Fleet_state.fleet_mode
    | Keymap.Prev -> Nav.prev_keepers_fleet_mode t.Fleet_state.fleet_mode
  in
  set_fleet_mode next_mode t

let set_keeper_dive_tab keeper_dive_tab t = { t with Fleet_state.keeper_dive_tab }

let cycle_keeper_dive_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_keeper_tab t.Fleet_state.keeper_dive_tab
    | Keymap.Prev -> Nav.prev_keeper_tab t.Fleet_state.keeper_dive_tab
  in
  { t with Fleet_state.keeper_dive_tab = next_tab }

let visual_row_for_collapsed_company t company =
  let groups = grouped_keepers t in
  let rec walk row = function
    | [] -> (0, 0)
    | (g : Keeper_companies.company_group) :: rest ->
        if String.equal g.company company then (row, row)
        else
          let step =
            if Fleet_state.String_set.mem g.company t.Fleet_state.collapsed_companies then 1
            else 1 + List.length g.keepers
          in
          walk (row + step) rest
  in
  walk 0 groups

let toggle_company_collapsed company t =
  let prev_index = resolve_current_index t (filtered_keepers t) in
  let was_collapsed = Fleet_state.String_set.mem company t.Fleet_state.collapsed_companies in
  let collapsed_companies =
    if was_collapsed then Fleet_state.String_set.remove company t.Fleet_state.collapsed_companies
    else Fleet_state.String_set.add company t.Fleet_state.collapsed_companies
  in
  let next = { t with Fleet_state.collapsed_companies } in
  if not was_collapsed then
    let selected_was_in_company =
      match t.Fleet_state.selected_keeper with
      | None -> true
      | Some sn ->
          let groups = grouped_keepers t in
          List.exists
            (fun (g : Keeper_companies.company_group) ->
              String.equal g.company company
              && List.exists
                   (fun (k : Wire_keepers_roster.keeper_summary) ->
                     String.equal k.name sn)
                   g.keepers)
            groups
    in
    let synced =
      sync_selection_after_change ~prev_index ~reset_scroll:false
        ~clear_if_empty:false next
    in
    let all_collapsed = filtered_keepers next = [] in
    if selected_was_in_company || all_collapsed then
      (* Collapsing the active company (or the last open company) anchors cursor
         on the collapsed company header so the operator can immediately
         re-expand it with Space/Enter instead of getting trapped outside. *)
      let header_row, vis_row = visual_row_for_collapsed_company next company in
      let scroll_offset =
        adjust_grouped_scroll ~scroll:t.Fleet_state.scroll_offset ~header_row vis_row
      in
      {
        synced with
        Fleet_state.selected_collapsed_company = Some company;
        scroll_offset;
      }
    else
      { synced with Fleet_state.selected_collapsed_company = t.Fleet_state.selected_collapsed_company }
  else
    (* Expanding clears collapsed-header focus and selects the first keeper in
       this company so the newly revealed members are immediately focused. *)
    let first_keeper_opt =
      let groups = grouped_keepers next in
      List.find_map
        (fun (g : Keeper_companies.company_group) ->
          if String.equal g.company company then
            match g.keepers with k :: _ -> Some k.name | [] -> None
          else None)
        groups
    in
    let next1 =
      {
        next with
        Fleet_state.selected_collapsed_company = None;
        selected_keeper =
          (match first_keeper_opt with
          | Some _ as k -> k
          | None -> next.Fleet_state.selected_keeper);
      }
    in
    sync_selection_after_change ~prev_index ~reset_scroll:false
      ~clear_if_empty:false next1

let set_group_axis axis t =
  if Fleet_state.equal_group_axis t.Fleet_state.group_axis axis then t
  else
    let next =
      {
        t with
        Fleet_state.group_axis = axis;
        collapsed_companies = Fleet_state.String_set.empty;
        selected_collapsed_company = None;
        scroll_offset = 0;
      }
    in
    sync_selection_after_change ~prev_index:0 ~reset_scroll:true
      ~clear_if_empty:false next

let cycle_group_axis t = set_group_axis (next_group_axis t.Fleet_state.group_axis) t

let select_keeper name t =
  let changed = not (Option.equal String.equal t.Fleet_state.selected_keeper (Some name)) in
  let chat_scroll_offset = if changed then 0 else t.Fleet_state.chat_scroll_offset in
  let ks = filtered_keepers t in
  match index_of_keeper_name name ks with
  | Some idx ->
      let selected_keeper = Some name in
      let header_row, vis_row =
        visual_row_for_selection t ~selected_index:idx ~selected_keeper
      in
      let scroll_offset =
        adjust_grouped_scroll ~scroll:t.Fleet_state.scroll_offset ~header_row vis_row
      in
      {
        t with
        selected_keeper;
        Fleet_state.selected_collapsed_company = None;
        Fleet_state.selected_index = idx;
        scroll_offset;
        chat_scroll_offset;
      }
  | None ->
      {
        t with
        Fleet_state.selected_keeper = Some name;
        selected_collapsed_company = None;
        chat_scroll_offset;
      }

let move_selection ?viewport_rows ~delta t =
  match t.Fleet_state.fleet_mode with
  | Nav.Fleet_companies ->
      let nav_rows = companies_nav_rows t in
      let nav_len = List.length nav_rows in
      if nav_len = 0 then { t with Fleet_state.selected_collapsed_company = None }
      else
        let cur_nav =
          match t.Fleet_state.selected_collapsed_company with
          | Some c ->
              let rec find i = function
                | [] -> 0
                | Nav_company_collapsed name :: _ when String.equal name c -> i
                | (Nav_company_collapsed _ | Nav_keeper _) :: rest ->
                    find (i + 1) rest
              in
              find 0 nav_rows
          | None -> (
              match t.Fleet_state.selected_keeper with
              | Some sn ->
                  let rec find i = function
                    | [] -> Text_util.clamp_index nav_len t.Fleet_state.selected_index
                    | Nav_keeper k :: _ when String.equal k.name sn -> i
                    | (Nav_company_collapsed _ | Nav_keeper _) :: rest ->
                        find (i + 1) rest
                  in
                  find 0 nav_rows
              | None -> Text_util.clamp_index nav_len t.Fleet_state.selected_index)
        in
        let next_nav = Text_util.clamp_index nav_len (cur_nav + delta) in
        (match List.nth_opt nav_rows next_nav with
        | Some (Nav_company_collapsed company) ->
            let header_row, vis_row =
              visual_row_for_collapsed_company t company
            in
            let scroll_offset =
              adjust_grouped_scroll ?viewport_rows ~scroll:t.Fleet_state.scroll_offset
                ~header_row vis_row
            in
            {
              t with
              Fleet_state.selected_collapsed_company = Some company;
              scroll_offset;
            }
        | Some (Nav_keeper k) ->
            let ks = filtered_keepers t in
            let selected_index =
              match index_of_keeper_name k.name ks with
              | Some idx -> idx
              | None -> Text_util.clamp_index (List.length ks) t.Fleet_state.selected_index
            in
            let selected_keeper = Some k.name in
            let changed =
              not (Option.equal String.equal t.Fleet_state.selected_keeper selected_keeper)
            in
            let chat_scroll_offset =
              if changed then 0 else t.Fleet_state.chat_scroll_offset
            in
            let header_row, vis_row =
              visual_row_for_selection t ~selected_index ~selected_keeper
            in
            let scroll_offset =
              adjust_grouped_scroll ?viewport_rows ~scroll:t.Fleet_state.scroll_offset
                ~header_row vis_row
            in
            {
              t with
              selected_index;
              scroll_offset;
              selected_keeper;
              Fleet_state.selected_collapsed_company = None;
              chat_scroll_offset;
            }
        | None -> t)
  | Nav.Fleet_attention | Nav.Fleet_pulse_wall | Nav.Fleet_personal ->
      let ks = filtered_keepers t in
      let len = List.length ks in
      let cur = resolve_current_index t ks in
      let selected_index = Text_util.clamp_index len (cur + delta) in
      let selected_keeper =
        match List.nth_opt ks selected_index with
        | Some k -> Some k.name
        | None -> None
      in
      let changed =
        not (Option.equal String.equal t.Fleet_state.selected_keeper selected_keeper)
      in
      let chat_scroll_offset = if changed then 0 else t.Fleet_state.chat_scroll_offset in
      let header_row, vis_row =
        visual_row_for_selection t ~selected_index ~selected_keeper
      in
      let scroll_offset =
        if len = 0 then 0
        else
          adjust_grouped_scroll ?viewport_rows ~scroll:t.Fleet_state.scroll_offset
            ~header_row vis_row
      in
      {
        t with
        selected_index;
        scroll_offset;
        selected_keeper;
        Fleet_state.selected_collapsed_company = None;
        chat_scroll_offset;
      }

let move_company_selection ?viewport_rows ~delta t =
  let groups = company_groups t in
  let total = List.length groups in
  if total = 0 then { t with Fleet_state.pulse_scroll_offset = 0 }
  else
    let current_group_idx =
      let sel_name =
        match t.Fleet_state.selected_keeper with
        | Some _ as s -> s
        | None ->
            Option.map
              (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
              (selected_company_keeper t)
      in
      let by_selected =
        match sel_name with
        | None -> None
        | Some name ->
            let rec find i = function
              | [] -> None
              | (g : Keeper_companies.company_group) :: rest ->
                  if
                    List.exists
                      (fun (k : Wire_keepers_roster.keeper_summary) ->
                        String.equal k.name name)
                      g.keepers
                  then Some i
                  else find (i + 1) rest
            in
            find 0 groups
      in
      match by_selected with
      | Some idx -> idx
      | None -> Text_util.clamp_index total t.Fleet_state.selected_index
    in
    let target_idx = Text_util.clamp_index total (current_group_idx + delta) in
    let vr =
      max 1 (Option.value ~default:Store_scroll.default_viewport_rows viewport_rows)
    in
    let max_pulse_scroll = max 0 (total - vr) in
    let pulse_scroll_offset =
      adjust_scroll ~viewport_rows:vr ~scroll:t.Fleet_state.pulse_scroll_offset target_idx
      |> Store_scroll.clamp_scroll ~max_scroll:max_pulse_scroll
    in
    match List.nth_opt groups target_idx with
    | None -> { t with Fleet_state.pulse_scroll_offset }
    | Some target_group -> (
        match target_group.keepers with
        | [] -> { t with Fleet_state.pulse_scroll_offset }
        | lead :: _ ->
            let ks = filtered_keepers t in
            let selected_index =
              match index_of_keeper_name lead.name ks with
              | Some idx -> idx
              | None -> Text_util.clamp_index (List.length ks) t.Fleet_state.selected_index
            in
            let selected_keeper = Some lead.name in
            let changed =
              not (Option.equal String.equal t.Fleet_state.selected_keeper selected_keeper)
            in
            let chat_scroll_offset =
              if changed then 0 else t.Fleet_state.chat_scroll_offset
            in
            let header_row, vis_row =
              visual_row_for_selection t ~selected_index ~selected_keeper
            in
            let scroll_offset =
              adjust_grouped_scroll ~scroll:t.Fleet_state.scroll_offset ~header_row vis_row
            in
            {
              t with
              Fleet_state.selected_index;
              scroll_offset;
              pulse_scroll_offset;
              selected_keeper;
              chat_scroll_offset;
            })

let set_filter filter_query t =
  let next = { t with filter_query; Fleet_state.selected_collapsed_company = None } in
  sync_selection_after_change ~prev_index:0 ~reset_scroll:true
    ~clear_if_empty:false next

let mark_keeper_details_stale t =
  {
    t with
    Fleet_state.keepers = Observed.invalidate t.Fleet_state.keepers;
    turn_records = Fleet_state.String_map.map Observed.invalidate t.Fleet_state.turn_records;
  }

(* A roster change can also mean a finished turn. *)
let mark_keepers_stale t =
  {
    (mark_keeper_details_stale t) with
    Fleet_state.turns = Observed.invalidate t.Fleet_state.turns;
    turns_background_refresh = false;
  }

let keeper_idle_status =
  (Glyph.Live_idle, Theme.Status_historical, Say.make ~ko:"대기 중" ~en:"Idle")

let keeper_status (k : Wire_keepers_roster.keeper_summary) =
  match k.health with
  | Wire_keepers_roster.Keeper_failing ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.make ~ko:"실행 실패" ~en:"Failing" )
  | Wire_keepers_roster.Keeper_offline ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.make ~ko:"오프라인" ~en:"Offline" )
  | Wire_keepers_roster.Keeper_working ->
      ( Glyph.Live_working
      , Theme.Status_active
      , Say.make ~ko:"작업 중" ~en:"Working" )
  | Wire_keepers_roster.Keeper_booting ->
      ( Glyph.Live_working
      , Theme.Status_active
      , Say.make ~ko:"시작 중" ~en:"Booting" )
  | Wire_keepers_roster.Keeper_degraded ->
      ( Glyph.Live_working
      , Theme.Status_attention
      , Say.make ~ko:"성능 저하" ~en:"Degraded" )
  | Wire_keepers_roster.Keeper_recovering ->
      ( Glyph.Live_working
      , Theme.Status_attention
      , Say.make ~ko:"복구 중" ~en:"Recovering" )
  | Wire_keepers_roster.Keeper_healthy -> (
      match k.active_turn with
      | Some _ ->
          ( Glyph.Live_working
          , Theme.Status_active
          , Say.make ~ko:"작업 중" ~en:"Working" )
      | None ->
          ( Glyph.Live_healthy
          , Theme.Status_ok
          , Say.make ~ko:"정상" ~en:"Healthy" ))
  | Wire_keepers_roster.Keeper_paused ->
      ( Glyph.Live_paused
      , Theme.Status_historical
      , Say.make ~ko:"일시정지" ~en:"Paused" )
  | Wire_keepers_roster.Keeper_idle -> (
      match k.active_turn with
      | Some _ ->
          ( Glyph.Live_working
          , Theme.Status_active
          , Say.make ~ko:"작업 중" ~en:"Working" )
      | None -> keeper_idle_status)
