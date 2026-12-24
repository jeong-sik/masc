open Masc_tui_core
open Masc_tui_protocol

let prompt_urgency_rank (p : Wire_prompts.prompt_item) =
  if String.equal p.source "missing" then 0
  else if p.has_override && p.override_default_moved then 1
  else if p.has_override then 2
  else 3

let focus_prompts ~pp_customized_only ~filter_query
    (cat : Wire_prompts.prompts_catalog) =
  let sorted =
    List.stable_sort
      (fun a b -> Int.compare (prompt_urgency_rank a) (prompt_urgency_rank b))
      cat.prompts
  in
  let q = String.trim filter_query in
  if not (String.equal q "") then
    let matches =
      List.filter
        (fun (p : Wire_prompts.prompt_item) ->
          Text_util.contains_ci ~needle:q p.key
          || Text_util.contains_ci ~needle:q p.category
          || Text_util.contains_ci ~needle:q p.description)
        sorted
    in
    (matches, 0)
  else if not pp_customized_only then (sorted, 0)
  else
    let urgent = List.filter (fun p -> prompt_urgency_rank p < 3) sorted in
    match urgent with
    | [] -> (sorted, 0)
    | _ :: _ -> (urgent, List.length sorted - List.length urgent)

let filtered_prompts t =
  match Observed.to_option t.Runtime_state.prompts_catalog with
  | None -> []
  | Some cat ->
      fst
        (focus_prompts ~pp_customized_only:t.Runtime_state.pp_customized_only
           ~filter_query:t.Runtime_state.filter_query cat)

let selected_prompt_item t =
  let xs = filtered_prompts t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.Runtime_state.pp_selected_index)

let filtered_presets t =
  match Observed.to_option t.Runtime_state.presets_listing with
  | None -> []
  | Some listing ->
      let q = String.trim t.Runtime_state.filter_query in
      if String.equal q "" then listing.presets
      else
        List.filter
          (fun (p : Wire_presets.preset_manifest) ->
            Text_util.contains_ci ~needle:q p.name || Text_util.contains_ci ~needle:q p.description)
          listing.presets

let selected_preset_manifest t =
  let xs = filtered_presets t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.Runtime_state.pp_selected_index)

let find_preset_index ~name xs =
  let rec loop i = function
    | [] -> None
    | (p : Wire_presets.preset_manifest) :: rest ->
        if String.equal p.name name then Some i else loop (i + 1) rest
  in
  loop 0 xs

let select_preset_by_name name t =
  let xs = filtered_presets t in
  match find_preset_index ~name xs with
  | Some idx ->
      let changed =
        (not (Runtime_state.equal_prompts_presets_section t.Runtime_state.pp_section Runtime_state.Sec_presets))
        || not (Int.equal idx t.Runtime_state.pp_selected_index)
      in
      {
        t with
        Runtime_state.pp_section = Runtime_state.Sec_presets;
        pp_selected_index = idx;
        pp_scroll_offset = idx;
        pending_preset_select = None;
        detail_scroll_offset = (if changed then 0 else t.Runtime_state.detail_scroll_offset);
        preset_detail =
          (match t.Runtime_state.preset_detail with
          | Observed.Value { data = n, _; _ } when String.equal n name ->
              t.Runtime_state.preset_detail
          | Observed.Value _
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              Observed.absent);
      }
  | None ->
      {
        t with
        Runtime_state.pp_section = Runtime_state.Sec_presets;
        pending_preset_select = Some name;
        preset_detail = Observed.absent;
      }

let runtime_param_urgency_rank (p : Wire_runtime_params.runtime_param_item) =
  if p.has_override then 0 else 1

let focus_runtime_params ~pp_customized_only ~filter_query
    (rp : Wire_runtime_params.runtime_params_snapshot) =
  let sorted =
    List.stable_sort
      (fun a b ->
        Int.compare
          (runtime_param_urgency_rank a)
          (runtime_param_urgency_rank b))
      rp.parameters
  in
  let q = String.trim filter_query in
  if not (String.equal q "") then
    let matches =
      List.filter
        (fun (p : Wire_runtime_params.runtime_param_item) ->
          Text_util.contains_ci ~needle:q p.key
          || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q)
               p.description)
        sorted
    in
    (matches, 0)
  else if not pp_customized_only then (sorted, 0)
  else
    let overridden =
      List.filter
        (fun (p : Wire_runtime_params.runtime_param_item) -> p.has_override)
        sorted
    in
    match overridden with
    | [] -> (sorted, 0)
    | _ :: _ -> (overridden, List.length sorted - List.length overridden)

let filtered_runtime_params t =
  match Observed.to_option t.Runtime_state.runtime_params with
  | None -> []
  | Some rp ->
      fst
        (focus_runtime_params ~pp_customized_only:t.Runtime_state.pp_customized_only
           ~filter_query:t.Runtime_state.filter_query rp)

let selected_runtime_param t =
  let xs = filtered_runtime_params t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.Runtime_state.pp_selected_index)

let filtered_async_requests t =
  match Observed.to_option t.Runtime_state.async_requests with
  | None -> []
  | Some snap ->
      let q = String.trim t.Runtime_state.filter_query in
      if String.equal q "" then snap.requests
      else
        List.filter
          (fun (r : Wire_async_requests.async_request_row) ->
            Text_util.contains_ci ~needle:q r.request_id
            || Text_util.contains_ci ~needle:q r.keeper_name
            || Text_util.contains_ci ~needle:q r.status)
          snap.requests

let selected_async_request t =
  let xs = filtered_async_requests t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.Runtime_state.pp_selected_index)

let pp_section_len t =
  match t.Runtime_state.pp_section with
  | Runtime_state.Sec_prompts -> List.length (filtered_prompts t)
  | Runtime_state.Sec_presets -> List.length (filtered_presets t)
  | Runtime_state.Sec_params -> List.length (filtered_runtime_params t)
  | Runtime_state.Sec_async_requests -> List.length (filtered_async_requests t)

let clamp_pp_selection t =
  let len = pp_section_len t in
  let pp_selected_index = Text_util.clamp_index len t.Runtime_state.pp_selected_index in
  let pp_scroll_offset =
    Int.min pp_selected_index (Int.max 0 t.Runtime_state.pp_scroll_offset)
  in
  { t with Runtime_state.pp_selected_index; pp_scroll_offset }

let pp_hidden_default_count t =
  match t.Runtime_state.pp_section with
  | Runtime_state.Sec_prompts -> (
      match Observed.to_option t.Runtime_state.prompts_catalog with
      | None -> 0
      | Some cat ->
          snd
            (focus_prompts ~pp_customized_only:t.Runtime_state.pp_customized_only
               ~filter_query:t.Runtime_state.filter_query cat))
  | Runtime_state.Sec_params -> (
      match Observed.to_option t.Runtime_state.runtime_params with
      | None -> 0
      | Some rp ->
          snd
            (focus_runtime_params ~pp_customized_only:t.Runtime_state.pp_customized_only
               ~filter_query:t.Runtime_state.filter_query rp))
  | Runtime_state.Sec_presets | Runtime_state.Sec_async_requests -> 0

let preserve_pp_selection_in ~keys ~selected_key next =
  let rec find target i = function
    | [] -> None
    | k :: rest ->
        if String.equal k target then Some i else find target (i + 1) rest
  in
  match Option.bind selected_key (fun k -> find k 0 keys) with
  | Some idx ->
      {
        next with
        Runtime_state.pp_selected_index = idx;
        pp_scroll_offset = Int.min (Int.max 0 next.Runtime_state.pp_scroll_offset) idx;
      }
  | None ->
      let clamped = clamp_pp_selection next in
      { clamped with Runtime_state.detail_scroll_offset = 0 }

let toggle_pp_customized_only t =
  let selected_key =
    match t.Runtime_state.pp_section with
    | Runtime_state.Sec_prompts ->
        Option.map (fun (p : Wire_prompts.prompt_item) -> p.key)
          (selected_prompt_item t)
    | Runtime_state.Sec_params ->
        Option.map (fun (p : Wire_runtime_params.runtime_param_item) -> p.key)
          (selected_runtime_param t)
    | Runtime_state.Sec_presets | Runtime_state.Sec_async_requests -> None
  in
  let next = { t with Runtime_state.pp_customized_only = not t.Runtime_state.pp_customized_only } in
  match next.Runtime_state.pp_section with
  | Runtime_state.Sec_prompts ->
      let keys =
        List.map (fun (p : Wire_prompts.prompt_item) -> p.key)
          (filtered_prompts next)
      in
      preserve_pp_selection_in ~keys ~selected_key next
  | Runtime_state.Sec_params ->
      let keys =
        List.map (fun (p : Wire_runtime_params.runtime_param_item) -> p.key)
          (filtered_runtime_params next)
      in
      preserve_pp_selection_in ~keys ~selected_key next
  | Runtime_state.Sec_presets | Runtime_state.Sec_async_requests -> clamp_pp_selection next

let apply_async_requests ~observed_at snap t =
  {
    t with
    Runtime_state.async_requests = Observed.settle (Observed.answer ~observed_at snap) t.Runtime_state.async_requests;
    async_requests_absent = false;
    async_requests_auth_denied = false;
  }
  |> clamp_pp_selection

let apply_prompts_catalog ~observed_at cat t =
  {
    t with
    Runtime_state.prompts_catalog =
      Observed.settle (Observed.answer ~observed_at cat) t.Runtime_state.prompts_catalog;
    prompts_absent = false;
  }
  |> clamp_pp_selection

let apply_presets_listing ~observed_at listing t =
  let base =
    {
      t with
      Runtime_state.presets_listing =
        Observed.settle (Observed.answer ~observed_at listing) t.Runtime_state.presets_listing;
      presets_absent = false;
      presets_auth_denied = false;
    }
  in
  match base.Runtime_state.pending_preset_select with
  | Some name -> (
      match find_preset_index ~name (filtered_presets base) with
      | Some idx ->
          {
            base with
            Runtime_state.pp_selected_index = idx;
            pp_scroll_offset = idx;
            pending_preset_select = None;
          }
      | None -> { base with Runtime_state.pending_preset_select = None } |> clamp_pp_selection)
  | None -> (
      match base.Runtime_state.pp_section with
      | Runtime_state.Sec_presets ->
          (* The first restore puts [_autosave] in the list, ahead of the preset
             whose detail says how the restore went. *)
          let name (p : Wire_presets.preset_manifest) = p.name in
          preserve_pp_selection_in
            ~keys:(List.map name (filtered_presets base))
            ~selected_key:(Option.map name (selected_preset_manifest t))
            base
      | Runtime_state.Sec_prompts | Runtime_state.Sec_params | Runtime_state.Sec_async_requests -> clamp_pp_selection base)

let apply_preset_detail ~observed_at ~name detail t =
  {
    t with
    Runtime_state.preset_detail =
      Observed.settle (Observed.answer ~observed_at (name, detail)) t.Runtime_state.preset_detail;
  }

let preset_detail_for ~name t =
  match Observed.to_option t.Runtime_state.preset_detail with
  | Some (n, d) when String.equal n name -> Some d
  | Some _ | None -> None

let restore_out t =
  match t.Runtime_state.preset_restore with
  | Some (name, Runtime_state.Restore_sent) -> Some name
  | Some
      ( _
      , ( Runtime_state.Restore_asked | Runtime_state.Restore_failed _ | Runtime_state.Restore_unknown _ | Runtime_state.Restore_unread _
        | Runtime_state.Restore_done _ ) )
  | None ->
      None

let apply_runtime_params ~observed_at rp t =
  {
    t with
    Runtime_state.runtime_params = Observed.settle (Observed.answer ~observed_at rp) t.Runtime_state.runtime_params;
    runtime_params_absent = false;
  }
  |> clamp_pp_selection
