open Masc_tui_core
open Masc_tui_protocol

let selected_tools_surface_keeper ~keeper_names t =
  let sorted = List.sort String.compare keeper_names in
  let len = List.length sorted in
  if len <= 0 then None
  else List.nth_opt sorted (Text_util.clamp_index len t.Runtime_state.tools_surface_keeper_idx)

let step_tools_surface_keeper ~keeper_names ~delta t =
  let sorted = List.sort String.compare keeper_names in
  let len = List.length sorted in
  if len <= 0 then (t, None)
  else
    let next_idx = (t.Runtime_state.tools_surface_keeper_idx + delta) mod len in
    let tools_surface_keeper_idx =
      if next_idx < 0 then next_idx + len else next_idx
    in
    let name = List.nth_opt sorted tools_surface_keeper_idx in
    let next =
      {
        t with
        tools_surface_keeper_idx;
        Runtime_state.tools_dashboard = Tool_dashboard.select ~keeper:name t.Runtime_state.tools_dashboard;
        Runtime_state.keeper_waiting_inventory =
          Observed.invalidate t.Runtime_state.keeper_waiting_inventory;
        Runtime_state.scroll_offset = 0;
        Runtime_state.detail_scroll_offset = 0;
      }
    in
    (next, name)

let filtered_skill_surfaces t =
  match Observed.to_option t.Runtime_state.skills with
  | None -> []
  | Some sk ->
      let q = String.trim t.Runtime_state.filter_query in
      if String.equal q "" then sk.surfaces
      else
        List.filter
          (fun (sf : Wire_runtime.skill_surface_entry) ->
            Text_util.contains_ci ~needle:q sf.reference
            || Text_util.contains_ci ~needle:q (Wire_runtime.skill_surface_kind_label sf.kind)
            || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q) sf.summary)
          sk.surfaces

let selected_skill_surface t =
  let xs = filtered_skill_surfaces t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.Runtime_state.skill_selected_index)

let find_skill_surface ~reference t =
  let needle = String.trim reference in
  if String.equal needle "" then None
  else match Observed.to_option t.Runtime_state.skills with
  | None -> None
  | Some sk -> (
      match
        List.find_opt
          (fun (sf : Wire_runtime.skill_surface_entry) ->
            String.equal sf.reference needle)
          sk.surfaces
      with
      | Some _ as exact -> exact
      | None ->
          List.find_opt
            (fun (sf : Wire_runtime.skill_surface_entry) ->
              Text_util.contains_ci ~needle sf.reference)
            sk.surfaces)

(* A higher-priority source can replace a skill without changing its
   display name. Keep the previous structured reference until the new
   read settles so the mutation guard still rejects a changed revision. *)
let refresh_skill_source t =
  match Observed.to_option t.Runtime_state.skill_editor_loaded with
  | None -> t.Runtime_state.skill_editor_loaded
  | Some (requested, loaded) ->
      match find_skill_surface ~reference:requested t with
      | Some { reference; reference_json = Some current; _ }
        when String.equal reference loaded.reference
             && not (Yojson.Safe.equal current loaded.reference_json) ->
          Observed.invalidate t.Runtime_state.skill_editor_loaded
      | Some _ | None -> t.Runtime_state.skill_editor_loaded

let apply_skills ~observed_at snap t =
  let base =
    { t with Runtime_state.skills = Observed.settle (Observed.answer ~observed_at snap) t.Runtime_state.skills }
  in
  let len = List.length (filtered_skill_surfaces base) in
  let skill_selected_index = Text_util.clamp_index len base.Runtime_state.skill_selected_index in
  let skill_scroll_offset =
    Int.min skill_selected_index (Int.max 0 base.Runtime_state.skill_scroll_offset)
  in
  { base with skill_selected_index; skill_scroll_offset;
              Runtime_state.skill_editor_loaded = refresh_skill_source base }

let apply_skill_editor_sources ~observed_at sources t =
  {
    t with
    Runtime_state.skill_editor_sources =
      Observed.settle (Observed.answer ~observed_at sources) t.Runtime_state.skill_editor_sources;
    skill_editor_sources_absent = false;
    skill_editor_sources_auth_denied = false;
  }

let apply_skill_editor_tools ~observed_at tools t =
  {
    t with
    Runtime_state.skill_editor_tools =
      Observed.settle (Observed.answer ~observed_at tools) t.Runtime_state.skill_editor_tools;
    skill_editor_tools_absent = false;
    skill_editor_tools_auth_denied = false;
  }

let apply_skill_editor_loaded ~observed_at ~reference loaded t =
  {
    t with
    Runtime_state.skill_editor_loaded =
      Observed.settle
        (Observed.answer ~observed_at (reference, loaded))
        t.Runtime_state.skill_editor_loaded;
  }

let skill_editor_loaded_for ~reference t =
  match Observed.to_option t.Runtime_state.skill_editor_loaded with
  | Some (r, loaded)
    when String.equal r reference || String.equal loaded.reference reference ->
      Some loaded
  | Some _ | None -> None

type skill_mutation_target =
  | Loaded_skill of Wire_runtime.skill_editor_loaded
  | Catalog_skill of Yojson.Safe.t

let skill_mutation_target ~reference t =
  if String.equal (String.trim reference) "" then None
  else
    let loaded =
      match Observed.to_option t.Runtime_state.skill_editor_loaded with
      | Some (_, skill) when String.equal skill.reference reference -> Some skill
      | Some _ | None -> None
    in
    let entries =
      match Observed.to_option t.Runtime_state.skills with
      | None -> []
      | Some snapshot ->
          List.filter (fun (entry : Wire_runtime.skill_surface_entry) ->
              String.equal entry.reference reference) snapshot.surfaces
    in
    match entries, loaded with
    | _ :: _ :: _, _ -> None
    | [ { reference_json = Some actual; _ } ], Some skill
      when not (Yojson.Safe.equal actual skill.reference_json) -> None
    | ([] | [ _ ]), Some skill -> Some (Loaded_skill skill)
    | [ { reference_json = Some actual; _ } ], None -> Some (Catalog_skill actual)
    | ([] | [ { reference_json = None; _ } ]), None -> None

let skill_write_reference ~reference t =
  match skill_mutation_target ~reference t with
  | Some (Loaded_skill { access = Wire_runtime.Skill_read_write; reference_json; _ }
         | Catalog_skill reference_json) -> Some reference_json
  | Some (Loaded_skill { access = Skill_read_only; _ }) | None -> None

let apply_skill_editor_preview ~observed_at preview t =
  {
    t with
    Runtime_state.skill_editor_preview =
      Observed.settle (Observed.answer ~observed_at preview) t.Runtime_state.skill_editor_preview;
  }
