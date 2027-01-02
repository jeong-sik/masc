open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let live_keeper (model : Model.t) ~name =
  let with_turn (keeper : Wire_keepers_roster.keeper_summary) =
    match Chat_live_phase.fresh_turn_state ~model ~keeper:name with
    | Some (Wire_keeper_turns.Turn_active turn) -> { keeper with active_turn = Some turn }
    | Some Wire_keeper_turns.Turn_idle ->
        let health =
          match keeper.health with
          | Wire_keepers_roster.Keeper_working -> Wire_keepers_roster.Keeper_idle
          | ( Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_idle
            | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering
            | Wire_keepers_roster.Keeper_failing | Wire_keepers_roster.Keeper_paused
            | Wire_keepers_roster.Keeper_offline | Wire_keepers_roster.Keeper_booting ) as
            health ->
              health
        in
        { keeper with active_turn = None; health }
    | Some (Wire_keeper_turns.Turn_unavailable _) | None -> keeper
  in
  Option.map with_turn (Fleet_state.find_keeper ~name model.fleet)

let title (model : Model.t) ~embedded ~name =
  if embedded then
    Ops_common.say model ~ko:"Keeper 프리뷰" ~en:"Keeper Preview" ^ Typography.sep_dot ^ name
  else
    Printf.sprintf "%s %s %s"
      (Say.resolve model.lang (Nav.workspace_label Nav.Keepers))
      (Glyph.to_utf8 Glyph.Prompt_caret)
      name

(* ---------- The badge ---------- *)

let status (model : Model.t) ~name ~activity keeper =
  if Ops_common.keeper_has_attention model.attention name then
    Some Ops_common.keeper_attention_badge
  else
    match keeper with
    | None -> (
        (* The roster has no such Keeper, but the turns may. *)
        match (activity, Chat_live_phase.fresh_turn_state ~model ~keeper:name) with
        | None, Some Wire_keeper_turns.Turn_idle -> Some Fleet_roster.keeper_idle_status
        | ( None,
            ( Some (Wire_keeper_turns.Turn_active _ | Wire_keeper_turns.Turn_unavailable _)
            | None ) )
        | Some _, _ ->
            activity)
    | Some (keeper : Wire_keepers_roster.keeper_summary) -> (
        let status = Ops_common.keeper_live_status ~has_attention:false keeper in
        match keeper.health with
        | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_healthy
        | Wire_keepers_roster.Keeper_idle ->
            Some (Option.value activity ~default:status)
        | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering
        | Wire_keepers_roster.Keeper_failing | Wire_keepers_roster.Keeper_paused
        | Wire_keepers_roster.Keeper_offline | Wire_keepers_roster.Keeper_booting ->
            Some status)

let badge (model : Model.t) ~name ~activity keeper =
  Option.map
    (fun (glyph, tone, label) ->
      { Card.glyph = Some glyph; text = Say.resolve model.lang label; tone = Some tone })
    (status model ~name ~activity keeper)

(* ---------- The line under the title ---------- *)

let tools_shown (model : Model.t) =
  match Chat_tool_groups.tools_mode model with
  | Slash.Tools_compact -> None
  | Slash.Tools_results ->
      Some (Ops_common.say model ~ko:"도구: 결과 펼침" ~en:"Tools: results")
  | Slash.Tools_full -> Some (Ops_common.say model ~ko:"도구: 전체 펼침" ~en:"Tools: full")

(* The runtime that the Keeper runs on, by its id or else by its model. *)
let runtime_of (model : Model.t) (keeper : Wire_keepers_roster.keeper_summary) =
  let runtimes = Runtime_accounts_store.runtime_options model.runtime in
  let find_by value_of wanted =
    List.find_opt
      (fun (runtime : Wire_runtime_resolved.runtime_option) ->
        Option.equal String.equal (value_of runtime) (Some wanted))
      runtimes
  in
  let by_id =
    Option.bind
      (Wire_keepers_roster.keeper_runtime_id keeper)
      (find_by (fun runtime -> Some runtime.id))
  in
  match (by_id, Option.map String.trim keeper.model_id) with
  | Some _, _ | None, (None | Some "") -> by_id
  | None, Some model_id -> find_by (fun runtime -> runtime.model) model_id

let image_tags model keeper =
  match Option.bind keeper (runtime_of model) with
  | None -> []
  | Some (runtime : Wire_runtime_resolved.runtime_option) ->
      let tag supported text =
        if Option.value supported ~default:false then [ text ] else []
      in
      tag runtime.supports_image_input "[Vision]"
      @ tag runtime.supports_image_output "[Image Gen]"

let company (keeper : Wire_keepers_roster.keeper_summary) =
  match String.trim keeper.company with "" -> None | company -> Some company

let subtitle (model : Model.t) ~embedded ~tab keeper =
  let of_chat =
    match tab with
    | Nav.Keeper_chat ->
        let images =
          match image_tags model keeper with
          | [] -> None
          | tags -> Some (String.concat " " tags)
        in
        [ images; tools_shown model ]
    | Nav.Keeper_trace | Nav.Keeper_memory | Nav.Keeper_work_sandbox
    | Nav.Keeper_files | Nav.Keeper_config | Nav.Keeper_identity ->
        []
  in
  let tab_name =
    if embedded then Some (Say.resolve model.lang (Nav.keeper_tab_label tab)) else None
  in
  match
    List.filter_map Fun.id ((tab_name :: of_chat) @ [ Option.bind keeper company ])
  with
  | [] -> None
  | parts -> Some (String.concat Typography.sep_dot parts)

(* ---------- The keys ---------- *)

let trace_keys (model : Model.t) ~embedded ~name =
  let say = Ops_common.say model in
  let trace = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
  match trace.trace_section with
  | Keeper_context_store.Trace_metrics_logs ->
      if embedded then say ~ko:"[t] 섹션" ~en:"[t] Section"
      else say ~ko:"[t] 섹션 · [v] 보기" ~en:"[t] Section · [v] View"
  | Keeper_context_store.Trace_context ->
      say ~ko:"[t] 섹션 · [v] 하위탭" ~en:"[t] Section · [v] View"
  | Keeper_context_store.Trace_tool_calls ->
      say ~ko:"[t] 섹션 · [Enter] 결과" ~en:"[t] Section · [Enter] Result"
  | Keeper_context_store.Trace_runtime ->
      say ~ko:"[t] 섹션 · [r] 새로고침" ~en:"[t] Section · [r] Reload"
  | Keeper_context_store.Trace_causal ->
      if Option.is_some trace.pinned_causal_turn_ref then
        say ~ko:"[t] 섹션 · [< >] 고정 해제 · [r] 새로고침"
          ~en:"[t] Section · [< >] Unpin · [r] Reload"
      else
        say ~ko:"[t] 섹션 · [< >] 턴 · [r] 새로고침"
          ~en:"[t] Section · [< >] Turn · [r] Reload"

(* How to stop the turn that runs now. Esc stops it only where Esc has nothing
   else to do. *)
let interrupt_keys (model : Model.t) ~name =
  let say = Ops_common.say model in
  if Option.is_some (Chat_live_phase.escape_interrupt_target ~model ~keeper:name) then
    Some (say ~ko:"[Esc/Ctrl+X] 턴 중단" ~en:"[Esc/Ctrl+X] Interrupt")
  else
    let turn = Fleet_state.active_turn_for ~keeper:name model.fleet in
    match Chat_live_phase.explicit_interrupt_target ~model ~keeper:name turn with
    | Some target
      when not (Chat_live_phase.interrupt_target_pending ~model ~keeper:name target) ->
        Some (say ~ko:"[Ctrl+X] 턴 중단" ~en:"[Ctrl+X] Interrupt")
    | Some _ | None -> None

let hotkey (model : Model.t) ~embedded ~tab ~name =
  let say = Ops_common.say model in
  match tab with
  | Nav.Keeper_memory -> None
  | Nav.Keeper_chat ->
      if embedded then Some (say ~ko:"[Ctrl+T] 대기열" ~en:"[Ctrl+T] Queue")
      else interrupt_keys model ~name
  | Nav.Keeper_trace -> Some (trace_keys model ~embedded ~name)
  | Nav.Keeper_work_sandbox ->
      Some (say ~ko:"[S] 옷장 · [%] 영수증" ~en:"[S] Wardrobe · [%] Receipts")
  | Nav.Keeper_files ->
      Some (say ~ko:"[Enter] 열기/접기 · [r] 새로고침" ~en:"[Enter] Toggle/Open · [r] Reload")
  | Nav.Keeper_config ->
      Some (say ~ko:"[Enter] 편집 · [Ctrl+S] 저장" ~en:"[Enter] Edit · [Ctrl+S] Save")
  | Nav.Keeper_identity ->
      Some (say ~ko:"[l] 로그인 · [a] 전환" ~en:"[l] Login · [a] Switch")

let footer_hint (model : Model.t) ~embedded ~tab ~name =
  let say = Ops_common.say model in
  let stop_armed =
    match model.keeper_stop_armed with
    | Some (armed, _) -> String.equal armed name
    | None -> false
  in
  if stop_armed then
    Some
      (say ~ko:"[D] 한 번 더 눌러 중지 확정 · [Esc] 취소"
         ~en:"Press [D] again to confirm stop · [Esc] Cancel")
  else if embedded then Some (say ~ko:"[Enter/z] 확대" ~en:"[Enter/z] Zoom")
  else if Pane_focus.is_memory_diff_pin_surface model then
    Some (say ~ko:"[D] 비교 구간 고정" ~en:"[D] Pin Diff")
  else
    match tab with
    | Nav.Keeper_chat -> Some (say ~ko:"[Ctrl+O] 도구 상세" ~en:"[Ctrl+O] Tools")
    | Nav.Keeper_trace | Nav.Keeper_memory | Nav.Keeper_work_sandbox
    | Nav.Keeper_files | Nav.Keeper_config | Nav.Keeper_identity ->
        None

let spec ~embedded ~tab ~activity ~(model : Model.t) ~name keeper : Card.spec =
  let focused =
    Pane_focus.body_has_focus model && ((not embedded) || model.nav.pane_index >= 1)
  in
  {
    (Card.default_spec ~title:(title model ~embedded ~name)) with
    subtitle = subtitle model ~embedded ~tab keeper;
    badge = badge model ~name ~activity keeper;
    hotkey = (if focused then hotkey model ~embedded ~tab ~name else None);
    footer_hint = footer_hint model ~embedded ~tab ~name;
    focused;
  }
