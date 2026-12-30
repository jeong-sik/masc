open Masc_tui_core
open Masc_tui_protocol

let selected_keeper (m : Model.t) =
  match m.fleet.selected_keeper, Model.selected_keeper_name m with
  | Some selected, Some shown
    when String.equal selected shown && String.trim shown <> ""
         && not (Observed.is_stale m.fleet.keepers)
         && Option.is_some (Fleet_state.find_keeper ~name:shown m.fleet) ->
      Some shown
  | (Some _ | None), (Some _ | None) -> None

let scope (m : Model.t) =
  let k = m.knowledge in
  match k.memory_diff_keeper with
  | Some name when String.trim name <> "" ->
      if m.nav.pane_index >= 1 || Model.is_zoomed_active m then Some name
      else (
        match Knowledge_memory_store.selected_memory_left_row k with
        | Some (Left_writer w) when String.equal w.keeper name -> Some name
        | Some (Left_writer _ | Left_world_scope | Left_conflict _) | None -> None)
  | Some _ | None -> None

let target (m : Model.t) =
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m) then None
  else
    match m.nav.workspace with
    | Nav.Knowledge when Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory ->
        scope m
    | Nav.Keepers
      when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
           && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory ->
        selected_keeper m
    | Nav.Pulse | Work | Keepers | Knowledge | Runtime | Infra -> None

let in_world ~keeper (k : Knowledge_state.t) : Wire_memory_diff.keeper_writer_status option =
  match k.world_memory with
  | Observed.Value { data; freshness = Fresh; _ } -> (
      match data.librarian_writers with
      | Writers_none_in_process -> Some Keeper_writer_none_in_process
      | Writers_running { keepers; _ } -> (
          let named (w : Wire_world_memory.librarian_writer_row) = String.equal w.keeper keeper in
          match List.filter named keepers with
          | [ row ] -> Some (Keeper_writer_active row)
          | [] | _ :: _ :: _ -> None))
  | Value { freshness = Stale; _ } | Loading _ | Failed _ | Absent | Unreported -> None

let writer ~keeper (k : Knowledge_state.t) =
  match Knowledge_memory_store.memory_diff_for ~keeper:(Some keeper)
          ~window:k.memory_diff_window k with
  | Observed.Value { data; freshness = Fresh; _ } -> (
      match data.body with
      | Wire_memory_diff.World_diff _ -> None
      | Keeper_diff { writer_status; _ } -> (
          match writer_status with
          | Keeper_writer_active row when not (String.equal row.keeper keeper) -> None
          | Keeper_writer_active _ | Keeper_writer_none | Keeper_writer_none_in_process ->
              Some writer_status))
  | Unreported | Loading _ -> in_world ~keeper k
  | Value { freshness = Stale; _ } | Failed _ | Absent -> None

let actions ~keeper k =
  match writer ~keeper k with
  | Some (Wire_memory_diff.Keeper_writer_active row) -> Some row.available_act_tokens
  | Some (Keeper_writer_none | Keeper_writer_none_in_process) -> Some []
  | None -> None
