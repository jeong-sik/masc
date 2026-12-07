open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

type viewport = {
  cols : int;
  rows : int;
}

type breakpoint =
  | Wide
  | Standard
  | Compact
  | Micro

type composer_mode =
  | Auto_folded_pill
  | Collapsed_bar
  | Expanded_multiline

type memory_diff_pin_frame = {
  pin_keeper : string option;
  from_rev : int;
  to_rev : int;
}

type workspace_return_frame = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
  work_tab : Nav.work_tab;
  work_return_entity_id : string option;
  knowledge_tab : Nav.knowledge_tab;
  runtime_tab : Nav.runtime_tab;
  infra_tab : Nav.infra_tab;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  overlay : Nav.overlay option;
  memory_diff_pin : memory_diff_pin_frame option;
}

type fold_mode =
  | Fold_compact
  | Fold_expanded

let equal_fold_mode a b =
  match (a, b) with
  | Fold_compact, Fold_compact | Fold_expanded, Fold_expanded -> true
  | Fold_compact, Fold_expanded | Fold_expanded, Fold_compact -> false

let toggle_fold_mode = function
  | Fold_compact -> Fold_expanded
  | Fold_expanded -> Fold_compact

type nav_state = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
  workspace_return_stack : workspace_return_frame list;
  overlay : Nav.overlay option;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  filter_focused : bool;
  sidebar_open : bool option;
  sidebar_focused : bool;
  sidebar_cursor : int;
  sidebar_scroll : int;
  collapsed_sidebar_sections : Nav.menu_section list;
  sidebar_width_delta : int;
  split_ratio_delta : float;
  inspector_scroll_offset : int;
  inspector_fold : fold_mode;
  detail_payload_fold : fold_mode;
  keeper_detail_scroll_offset : int;
  json_scroll_offset : int;
  help_scroll_offset : int;
  queue_scroll_offset : int;
  btw_scroll_offset : int;
  palette_scroll_offset : int;
  modal_edit_cursor : int;
  return_overlay : Nav.overlay option;
}

type pulse_pane =
  | Pulse_attention
  | Pulse_companies
  | Pulse_goals
  | Pulse_world

type freshness_state = {
  observer : Health.source_freshness;
  fleet : Health.source_freshness;
  view_stream : Health.source_freshness option;
  last_observer_cursor : int option;
  last_wall_unix : float;
  last_mono : Clock.Mono.t;
  server_offline : bool;
}

type view_ssot_mode =
  | Live_sse of {
      stream_name : string;
      freshness : Health.source_freshness;
      live_count : int;
      planned_count : int;
    }
  | Synced_snapshot of {
      observer : Health.source_freshness;
      observed_at : Clock.Mono.t option;
    }
  | Snapshot_only of { observed_at : Clock.Mono.t option }

type mismatch_state =
  | Mismatch_none
  | Mismatch_recovering
  | Mismatch_halted

type server_identity = {
  health : Wire_common.server_health option;
  workspace : Wire_common.workspace_identity option;
  observer_instance_id : string option;
  observer_version : string option;
  observer_commit : string option;
  mismatch_state : mismatch_state;
  last_mismatch_epoch : Epoch.t option;
  autostart_attempted : bool;
}

type discord_source = {
  target : Wire_discord_reply.target;
  speaker : string;
  excerpt : string;
}

type palette_mode =
  | Palette_commands
  | Palette_keepers
  | Palette_models
  | Palette_discord_replies of {
      epoch : Epoch.t;
      workspace : Wire_work.expected_workspace;
      sources : discord_source list;
    }

type palette_state = {
  mode : palette_mode;
  query : string;
  selected : int;
}

type modal_form_field = {
  key : string;
  label : Say.t;
  value : string;
  required : bool;
  secret : bool;
}

type inline_modal_state = {
  kind : Nav.inline_action_kind;
  fields : modal_form_field list;
  active_field : int;
  submitting : bool;
  submission_id : int;
  board_attachments : Drafts.board_attachments;
  setup_key_scope_id : string option;
  note_prefill_id : int option;
  error : string option;
}

module Ask_draft_key = struct
  type t = string * string

  let compare (a1, q1) (a2, q2) =
    let c = String.compare a1 a2 in
    if c <> 0 then c else String.compare q1 q2
end

module Ask_draft_map = Map.Make (Ask_draft_key)

type ask_answer_mode =
  | Ask_mode_unanswered
  | Ask_mode_choices
  | Ask_mode_free_text
  | Ask_mode_skipped

type ask_question_draft = {
  choice_ids : string list;
  free_text : string;
  free_text_cursor : int;
  mode : ask_answer_mode;
}

type ask_modal_row =
  | Ask_row_choice of int * Wire_work.ask_choice
  | Ask_row_free_text
  | Ask_row_skip

type ask_live_status =
  | Ask_live_open
  | Ask_live_in_flight
  | Ask_live_closed

type ask_modal = {
  ask : Wire_work.ask_row;
  lane_addon_declaration_id : string option;
  question_idx : int;
  cursor : int;
  prompt_scroll : int;
  per_question : ask_question_draft Ask_draft_map.t;
  editing_free_text : bool;
  submitting : bool;
  error : Say.t option;
}

type toast_level =
  | Toast_info
  | Toast_success
  | Toast_warning
  | Toast_error

type toast_tag =
  | Toast_generic
  | Toast_quit_arm
  | Toast_keeper_stop_arm

(* What a second [U] would cut. A binding row carries the Keeper it names, so
   a row bound to another Keeper since the first press is another target. *)
type unbind_target =
  | Unbind_oauth_provider of { keeper : string; provider : string }
  | Unbind_connector_target of {
      connector : string;
      target : Wire_runtime.binding_target;
      keeper_name : string;
    }

type toast = {
  message : Say.t;
  level : toast_level;
  tag : toast_tag;
  expires_at : Clock.Mono.t;
}

type cell_pos = { x : int; y : int }

type mouse_selection_state =
  | No_selection
  | Dragging of { anchor : cell_pos; cursor : cell_pos }
  | Settled of { anchor : cell_pos; cursor : cell_pos; copied : bool }

type inspector_fetched_image = {
  url : string;
  png_bytes : string;
  dims : (int * int) option;
  decoded_rgba : (Masc_tui_term.Png_decode.rgba_image, string) result;
}

type image_inspector_state = {
  images : Wire_fleet.retained_image list;
  index : int;
  zoom : float;
  pan_x : float;
  pan_y : float;
  fetched : inspector_fetched_image Observed.t;
}

type server_starting = {
  step : Server_boot.step option;
  retry_at : Clock.Mono.t option;
}

type t = {
  epoch : Epoch.t;
  viewport : viewport;
  breakpoint : breakpoint;
  lang : Say.lang;
  theme_preset : Theme.preset;
  cli_lang_override : bool;
  cli_theme_override : bool;
  tz_offset_sec : int;
  tui_version : string;
  tui_commit : string option;
  nav : nav_state;
  freshness : freshness_state;
  server_identity : server_identity;
  auth_session : Rbac.auth_session;
  last_auth_recheck_mono : Clock.Mono.t option;
  server_starting : server_starting option;
  attention : Attention.t;
  incidents : Incidents.t;
  drafts : Drafts.t;
  fleet : Fleet_store.t;
  keeper_context : Keeper_context_store.t;
  work : Work_store.t;
  knowledge : Knowledge_store.t;
  runtime : Runtime_store.t;
  infra : Infra_store.t;
  config : Config_store.t;
  account : Account_store.t;
  personal_keepers : Personal_keepers_store.t;
  personal_memory : Personal_memory_store.t;
  palette : palette_state;
  inline_modal : inline_modal_state option;
  image_inspector : image_inspector_state option;
  discord_replies : Discord_reply_store.t;
  ask_modal : ask_modal option;
  toast : toast option;
  quit_armed_at : Clock.Mono.t option;
  keeper_stop_armed : (string * Clock.Mono.t) option;
  unbind_armed : (unbind_target * Clock.Mono.t) option;
  typing_guard : Typing_guard.t;
  keeper_resume_op_ids : (string * string * int) list;
  keeper_lifecycle_seq : int;
  modal_submission_seq : int;
  mouse_selection : mouse_selection_state;
  terminal_focused : bool;
}

let current_inspected_image (st : image_inspector_state) =
  List.nth_opt st.images st.index

let open_image_inspector ~read ~(images : Wire_fleet.retained_image list) ?index
    (m : t) =
  match images with
  | [] -> { m with image_inspector = None }
  | _ ->
      let count = List.length images in
      let idx =
        match index with
        | Some i -> Int.max 0 (Int.min (count - 1) i)
        | None -> count - 1
      in
      let st =
        {
          images;
          index = idx;
          zoom = 1.0;
          pan_x = 0.5;
          pan_y = 0.5;
          fetched = Observed.reserve read Observed.unreported;
        }
      in
      { m with image_inspector = Some st }

let close_image_inspector (m : t) =
  match m.image_inspector with
  | None -> m
  | Some _ -> { m with image_inspector = None }

let clamp_unit f = Float.max 0.0 (Float.min 1.0 f)

let inspector_zoom_by ~factor (st : image_inspector_state) =
  let zoom = Float.max 1.0 (Float.min 8.0 (st.zoom *. factor)) in
  if zoom <= 1.001 then { st with zoom = 1.0; pan_x = 0.5; pan_y = 0.5 }
  else { st with zoom }

let inspector_reset_view (st : image_inspector_state) =
  { st with zoom = 1.0; pan_x = 0.5; pan_y = 0.5 }

let inspector_pan_by ~dx ~dy (st : image_inspector_state) =
  if st.zoom <= 1.001 then st
  else
    let step_scale = 1.0 /. st.zoom in
    {
      st with
      pan_x = clamp_unit (st.pan_x +. (dx *. step_scale));
      pan_y = clamp_unit (st.pan_y +. (dy *. step_scale));
    }

let inspector_select_delta ~read ~delta (st : image_inspector_state) =
  let n = List.length st.images in
  if n <= 1 then st
  else
    let next_idx = ((st.index + delta) mod n + n) mod n in
    if next_idx = st.index then st
    else
      {
        st with
        index = next_idx;
        zoom = 1.0;
        pan_x = 0.5;
        pan_y = 0.5;
        (* Another image: it starts from no answer. *)
        fetched = Observed.reserve read Observed.unreported;
      }

let inspector_viewport_window ~img_px:(img_w, img_h) ~zoom ~pan_x ~pan_y ~cols
    ~rows : Masc_tui_term.Graphics.viewport_window =
  let iw = Int.max 1 img_w in
  let ih = Int.max 1 img_h in
  let z = Float.max 1.0 (Float.min 8.0 zoom) in
  let w =
    Int.max 1 (Int.min iw (int_of_float (Float.round (float_of_int iw /. z))))
  in
  let h =
    Int.max 1 (Int.min ih (int_of_float (Float.round (float_of_int ih /. z))))
  in
  let max_x = Int.max 0 (iw - w) in
  let max_y = Int.max 0 (ih - h) in
  let x =
    Int.max 0
      (Int.min max_x
         (int_of_float (Float.round (clamp_unit pan_x *. float_of_int max_x))))
  in
  let y =
    Int.max 0
      (Int.min max_y
         (int_of_float (Float.round (clamp_unit pan_y *. float_of_int max_y))))
  in
  {
    Masc_tui_term.Graphics.x;
    y;
    width = w;
    height = h;
    columns = Int.max 1 cols;
    rows = Int.max 1 rows;
  }

let inspector_modal_rect ~(outer : Rect.t) =
  let w = Int.min (Int.max 0 (outer.w - 4)) 104 in
  let h = Int.min (Int.max 0 (outer.h - 2)) 36 in
  Rect.centered ~outer ~w ~h

let inspector_canvas_rect_of_modal (modal_r : Rect.t) =
  if modal_r.w < 4 || modal_r.h < 6 then Rect.empty
  else
    let inner =
      Rect.make ~x:(modal_r.x + 1) ~y:(modal_r.y + 1)
        ~w:(Int.max 0 (modal_r.w - 2))
        ~h:(Int.max 0 (modal_r.h - 2))
    in
    let pad_x = if inner.w >= 48 then 2 else 1 in
    let content_x = inner.x + pad_x in
    let content_w = Int.max 0 (inner.w - (2 * pad_x)) in
    if inner.h <= 2 || content_w <= 0 then Rect.empty
    else
      Rect.make ~x:content_x ~y:(inner.y + 2) ~w:content_w
        ~h:(Int.max 0 (inner.h - 2))

let image_inspector_viewport_rect ~(model : t) =
  match model.nav.overlay, model.image_inspector with
  | Some (Nav.System_gate Nav.Media_viewer), Some _ ->
      let cols = model.viewport.cols in
      let rows = model.viewport.rows in
      let overlay_rect =
        Rect.make ~x:0 ~y:1 ~w:cols ~h:(Int.max 0 (rows - 2))
      in
      let modal_r = inspector_modal_rect ~outer:overlay_rect in
      let r = inspector_canvas_rect_of_modal modal_r in
      if Rect.is_empty r then None else Some r
  | Some (Nav.System_gate Nav.Media_viewer), None
  | ( Some
        ( Nav.Palette
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.Account
        | Nav.System_gate
            (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) )
    | None )
  , (Some _ | None) ->
      None

let equal_cell_pos (a : cell_pos) (b : cell_pos) =
  Int.equal a.x b.x && Int.equal a.y b.y

let equal_mouse_selection_state (a : mouse_selection_state)
    (b : mouse_selection_state) =
  match a, b with
  | No_selection, No_selection -> true
  | Dragging r1, Dragging r2 ->
      equal_cell_pos r1.anchor r2.anchor
      && equal_cell_pos r1.cursor r2.cursor
  | Settled r1, Settled r2 ->
      equal_cell_pos r1.anchor r2.anchor
      && equal_cell_pos r1.cursor r2.cursor
      && Bool.equal r1.copied r2.copied
  | No_selection, (Dragging _ | Settled _)
  | Dragging _, (No_selection | Settled _)
  | Settled _, (No_selection | Dragging _) ->
      false

let clear_mouse_selection (m : t) =
  match m.mouse_selection with
  | No_selection -> m
  | Dragging _ | Settled _ -> { m with mouse_selection = No_selection }

let clamp_cell ~cols ~rows ~x ~y : cell_pos =
  let max_x = Int.max 0 (cols - 1) in
  let max_y = Int.max 0 (rows - 1) in
  { x = Int.max 0 (Int.min max_x x); y = Int.max 0 (Int.min max_y y) }

let begin_mouse_selection ~x ~y (m : t) =
  let pos = clamp_cell ~cols:m.viewport.cols ~rows:m.viewport.rows ~x ~y in
  { m with mouse_selection = Dragging { anchor = pos; cursor = pos } }

let extend_mouse_selection ~x ~y (m : t) =
  match m.mouse_selection with
  | Dragging { anchor; _ } ->
      let cursor =
        clamp_cell ~cols:m.viewport.cols ~rows:m.viewport.rows ~x ~y
      in
      { m with mouse_selection = Dragging { anchor; cursor } }
  | No_selection | Settled _ -> m

let settle_mouse_selection (m : t) =
  match m.mouse_selection with
  | Dragging { anchor; cursor } ->
      if equal_cell_pos anchor cursor then
        { m with mouse_selection = No_selection }
      else
        { m with mouse_selection = Settled { anchor; cursor; copied = false } }
  | No_selection | Settled _ -> m

let mark_mouse_selection_copied (m : t) =
  match m.mouse_selection with
  | Settled { anchor; cursor; copied = false } ->
      { m with mouse_selection = Settled { anchor; cursor; copied = true } }
  | No_selection | Dragging _ | Settled { copied = true; _ } -> m

let mouse_selection_rect (m : t) : Rect.t option =
  let anchor_cursor =
    match m.mouse_selection with
    | Dragging { anchor; cursor } | Settled { anchor; cursor; _ } ->
        Some (anchor, cursor)
    | No_selection -> None
  in
  Option.bind anchor_cursor (fun (anchor, cursor) ->
      if equal_cell_pos anchor cursor then None
      else begin
        let x0 = Int.min anchor.x cursor.x in
        let y0 = Int.min anchor.y cursor.y in
        let x1 = Int.max anchor.x cursor.x in
        let y1 = Int.max anchor.y cursor.y in
        let rect =
          Rect.make ~x:x0 ~y:y0 ~w:(x1 - x0 + 1) ~h:(y1 - y0 + 1)
        in
        let viewport_rect =
          Rect.make ~x:0 ~y:0 ~w:m.viewport.cols ~h:m.viewport.rows
        in
        let clamped = Rect.intersect rect viewport_rect in
        if Rect.is_empty clamped then None else Some clamped
      end)

let mouse_selection_is_pending_copy (m : t) =
  match m.mouse_selection with
  | Settled { anchor; cursor; copied } ->
      not copied && not (equal_cell_pos anchor cursor)
  | No_selection | Dragging _ -> false

let quit_arm_window_s = 2.5

let quit_arm_toast_message =
  Say.make ~ko:"한 번 더 Ctrl+Q를 누르면 종료합니다"
    ~en:"Press Ctrl+Q again to quit"

let disarm_quit m =
  match m.quit_armed_at with
  | None -> m
  | Some _ ->
      let toast =
        match m.toast with
        | Some t -> (
            match t.tag with
            | Toast_quit_arm -> None
            | Toast_generic | Toast_keeper_stop_arm -> m.toast)
        | None -> None
      in
      { m with quit_armed_at = None; toast }

let keeper_stop_arm_window_s = 2.5
let unbind_arm_window_s = keeper_stop_arm_window_s

let equal_unbind_target a b =
  match (a, b) with
  | Unbind_oauth_provider x, Unbind_oauth_provider y ->
      String.equal x.keeper y.keeper && String.equal x.provider y.provider
  | Unbind_connector_target x, Unbind_connector_target y ->
      String.equal x.connector y.connector
      && Wire_runtime.equal_binding_target x.target y.target
      && String.equal x.keeper_name y.keeper_name
  | Unbind_oauth_provider _, Unbind_connector_target _
  | Unbind_connector_target _, Unbind_oauth_provider _ ->
      false

let unbind_is_armed ~now target m =
  match m.unbind_armed with
  | Some (armed, armed_at) when equal_unbind_target armed target ->
      let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
      elapsed >= 0.0 && elapsed < unbind_arm_window_s
  | Some _ | None -> false

let keeper_stop_arm_toast_message ~name =
  Say.make
    ~ko:
      (Printf.sprintf
         "한 번 더 [D]를 누르면 '%s'을(를) 중지(오프라인)합니다 (Esc 취소)"
         name)
    ~en:
      (Printf.sprintf "Press [D] again to stop '%s' (Esc to cancel)" name)

let disarm_keeper_stop m =
  match m.keeper_stop_armed with
  | None -> m
  | Some _ ->
      let toast =
        match m.toast with
        | Some t -> (
            match t.tag with
            | Toast_keeper_stop_arm -> None
            | Toast_generic | Toast_quit_arm -> m.toast)
        | None -> None
      in
      { m with keeper_stop_armed = None; toast }

let next_keeper_lifecycle_seq m =
  let seq = m.keeper_lifecycle_seq in
  let next_seq = if seq = Int.max_int then 1 else seq + 1 in
  (seq, { m with keeper_lifecycle_seq = next_seq })

let next_modal_submission_id m =
  let id = m.modal_submission_seq in
  let next_id = if id = Int.max_int then 1 else id + 1 in
  (id, { m with modal_submission_seq = next_id })

let modal_mark_submitting_with_id (modal : inline_modal_state) m =
  let sub_id, m1 = next_modal_submission_id m in
  ( sub_id
  , {
      m1 with
      inline_modal =
        Some
          {
            modal with
            submitting = true;
            submission_id = sub_id;
            note_prefill_id = None;
            error = None;
          };
    } )

let process_resume_nonce =
  let pid = Unix.getpid () in
  let ms = Int64.of_float (Unix.gettimeofday () *. 1000.0) in
  Printf.sprintf "%d-%Lx" pid ms

let resume_op_id_for ~keeper m =
  List.find_map
    (fun (k, op_id, _seq) -> if String.equal k keeper then Some op_id else None)
    m.keeper_resume_op_ids

let get_or_create_resume_op_id ~keeper m =
  match resume_op_id_for ~keeper m with
  | Some op_id -> (op_id, m)
  | None ->
      let minted_seq, m1 = next_keeper_lifecycle_seq m in
      let op_id =
        Printf.sprintf "tui-resume-%s-%d" process_resume_nonce minted_seq
      in
      let keeper_resume_op_ids =
        (keeper, op_id, minted_seq) :: m1.keeper_resume_op_ids
      in
      (op_id, { m1 with keeper_resume_op_ids })

let clear_resume_op_id ~keeper ~operator_operation_id m =
  let keeper_resume_op_ids =
    List.filter
      (fun (k, id, _seq) ->
        not (String.equal k keeper && String.equal id operator_operation_id))
      m.keeper_resume_op_ids
  in
  { m with keeper_resume_op_ids }

let clear_resume_op_ids_for_keeper ~keeper ~before_seq m =
  let keeper_resume_op_ids =
    List.filter
      (fun (k, _id, minted_seq) ->
        not (String.equal k keeper && minted_seq < before_seq))
      m.keeper_resume_op_ids
  in
  { m with keeper_resume_op_ids }

let equal_breakpoint a b =
  match a, b with
  | Wide, Wide | Standard, Standard | Compact, Compact | Micro, Micro -> true
  | Wide, (Standard | Compact | Micro)
  | Standard, (Wide | Compact | Micro)
  | Compact, (Wide | Standard | Micro)
  | Micro, (Wide | Standard | Compact) ->
      false

let equal_composer_mode a b =
  match a, b with
  | Auto_folded_pill, Auto_folded_pill
  | Collapsed_bar, Collapsed_bar
  | Expanded_multiline, Expanded_multiline ->
      true
  | Auto_folded_pill, (Collapsed_bar | Expanded_multiline)
  | Collapsed_bar, (Auto_folded_pill | Expanded_multiline)
  | Expanded_multiline, (Auto_folded_pill | Collapsed_bar) ->
      false

let equal_palette_mode a b =
  match a, b with
  | Palette_commands, Palette_commands
  | Palette_keepers, Palette_keepers
  | Palette_models, Palette_models ->
      true
  | Palette_discord_replies a, Palette_discord_replies b ->
      Epoch.is_current ~current:a.epoch ~reply:b.epoch
      && a.workspace = b.workspace && a.sources = b.sources
  | (Palette_commands | Palette_keepers | Palette_models | Palette_discord_replies _), _ -> false

let equal_mismatch_state a b =
  match a, b with
  | Mismatch_none, Mismatch_none
  | Mismatch_recovering, Mismatch_recovering
  | Mismatch_halted, Mismatch_halted ->
      true
  | Mismatch_none, (Mismatch_recovering | Mismatch_halted)
  | Mismatch_recovering, (Mismatch_none | Mismatch_halted)
  | Mismatch_halted, (Mismatch_none | Mismatch_recovering) ->
      false

let equal_pulse_pane a b =
  match a, b with
  | Pulse_attention, Pulse_attention
  | Pulse_companies, Pulse_companies
  | Pulse_goals, Pulse_goals
  | Pulse_world, Pulse_world ->
      true
  | Pulse_attention, (Pulse_companies | Pulse_goals | Pulse_world)
  | Pulse_companies, (Pulse_attention | Pulse_goals | Pulse_world)
  | Pulse_goals, (Pulse_attention | Pulse_companies | Pulse_world)
  | Pulse_world, (Pulse_attention | Pulse_companies | Pulse_goals) ->
      false

let classify_viewport { cols; rows } =
  if cols >= 140 && rows >= 36 then Wide
  else if cols >= 100 && rows >= 28 then Standard
  else if cols >= 80 && rows >= 24 then Compact
  else Micro

let is_too_small_viewport { cols; rows } = cols < 40 || rows < 12

let initial ?(cols = 140) ?(rows = 40) ?(lang = Say.Lang_ko)
    ?(theme_preset = Theme.Midnight) ?(cli_lang_override = false)
    ?(cli_theme_override = false) ?(tz_offset_sec = 0) ?(wall_unix = 0.0)
    ?(tui_version = "") ?(tui_commit = None)
    ?(auth_session = Rbac.Probing_health) () =
  let viewport = { cols = max 0 cols; rows = max 0 rows } in
  let breakpoint = classify_viewport viewport in
  let last_wall_unix =
    if Float.is_finite wall_unix && wall_unix > 0.0 then wall_unix else 0.0
  in
  {
    epoch = Epoch.initial;
    viewport;
    breakpoint;
    lang;
    theme_preset;
    cli_lang_override;
    cli_theme_override;
    tz_offset_sec;
    tui_version;
    tui_commit;
    nav =
      {
        workspace = Nav.Pulse;
        inspector = None;
        inspector_return = None;
        workspace_return_stack = [];
        overlay = None;
        pane_index = 0;
        pre_zoom_pane_index = None;
        zoomed = false;
        filter_focused = false;
        sidebar_open = None;
        sidebar_focused = false;
        sidebar_cursor = 0;
        sidebar_scroll = 0;
        collapsed_sidebar_sections = [];
        sidebar_width_delta = 0;
        split_ratio_delta = 0.0;
        inspector_scroll_offset = 0;
        inspector_fold = Fold_compact;
        detail_payload_fold = Fold_expanded;
        keeper_detail_scroll_offset = 0;
        json_scroll_offset = 0;
        help_scroll_offset = 0;
        queue_scroll_offset = 0;
        btw_scroll_offset = 0;
        palette_scroll_offset = 0;
        modal_edit_cursor = 0;
        return_overlay = None;
      };
    freshness =
      {
        observer = Health.Connecting;
        fleet = Health.Connecting;
        view_stream = None;
        last_observer_cursor = None;
        last_wall_unix;
        last_mono = Clock.Mono.zero;
        server_offline = false;
      };
    server_identity =
      {
        health = None;
        workspace = None;
        observer_instance_id = None;
        observer_version = None;
        observer_commit = None;
        mismatch_state = Mismatch_none;
        last_mismatch_epoch = None;
        autostart_attempted = false;
      };
    auth_session;
    last_auth_recheck_mono = None;
    server_starting = None;
    attention = Attention.empty;
    incidents = Incidents.empty;
    drafts = Drafts.empty;
    fleet = Fleet_store.set_wall_unix last_wall_unix Fleet_store.empty;
    keeper_context = Keeper_context_store.empty;
    work = Work_store.empty;
    knowledge = Knowledge_store.empty;
    runtime = Runtime_store.empty;
    infra = Infra_store.empty;
    config = Config_store.empty;
    account = Account_store.empty;
    personal_keepers = Personal_keepers_store.empty;
    personal_memory = Personal_memory_store.empty;
    palette = { mode = Palette_commands; query = ""; selected = 0 };
    inline_modal = None;
    image_inspector = None;
    discord_replies = Discord_reply_store.empty;
    ask_modal = None;
    toast = None;
    quit_armed_at = None;
    keeper_stop_armed = None;
    unbind_armed = None;
    typing_guard = Typing_guard.released;
    keeper_resume_op_ids = [];
    keeper_lifecycle_seq = 1;
    modal_submission_seq = 1;
    mouse_selection = No_selection;
    terminal_focused = true;
  }

let active_inspector m = m.nav.inspector

let active_machine_view m =
  if
    Nav.equal_workspace m.nav.workspace Nav.Runtime
    && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_addons_browser
    && Option.is_none m.nav.overlay
    && Option.is_none (active_inspector m)
    && not m.runtime.addon_catalog_mode
    && not (equal_breakpoint m.breakpoint Micro)
    && not m.freshness.server_offline
    && m.server_identity.mismatch_state = Mismatch_none
    && Rbac.is_allowed m.auth_session Rbac.Machine_play
  then m.runtime.machine_view
  else None

let drawer_queue ~keeper m =
  let queue = Fleet_store.chat_queue_for ~keeper m.fleet in
  let server_ids =
    queue.operations
    |> List.fold_left (fun ids (row : Wire_fleet.chat_operation) ->
         Fleet_store.String_set.add (Keeper_chat_operation.Operation_id.to_string row.id) ids) Fleet_store.String_set.empty
  in
  let remaining = Drafts.pending_txs_for_keeper ~keeper m.drafts
    |> List.filter (fun (tx : Drafts.pending_message) ->
         match tx.state with
         | Drafts.Delivered -> false
         | Drafts.Queued | Drafts.Sending | Drafts.Pending_processing
         | Drafts.Confirming_delivery | Drafts.Interrupting | Drafts.No_operation_record | Drafts.Failed_retryable _ ->
             not (Fleet_store.String_set.mem
               (Option.value tx.operation_id ~default:tx.request_id) server_ids))
  in
  queue, remaining

let wardrobe_target ~keeper m : Wire_wardrobe.target option =
  Option.map (fun (ws : Wire_common.workspace_identity) ->
    { Wire_wardrobe.keeper; workspace = ws.base_path }) m.server_identity.workspace

let selected_keeper_name m =
  let explicit =
    Option.bind m.fleet.selected_keeper (fun s ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed)
  in
  let filter_empty = String.equal (String.trim m.fleet.filter_query) "" in
  match explicit with
  | Some name
    when filter_empty
         && (m.nav.zoomed
             || Option.is_some (Fleet_store.find_keeper ~name m.fleet)) ->
      Some name
  | Some _ | None -> (
      match Fleet_store.selected_keeper_summary m.fleet with
      | Some k -> Some k.name
      | None -> if filter_empty then explicit else None)

let target_keeper m =
  match m.drafts.active_keeper with
  | Some k when not (String.equal (String.trim k) "") -> Some (String.trim k)
  | Some _ | None -> selected_keeper_name m

let is_personal_keepers_mode m =
  Nav.equal_keepers_fleet_mode m.fleet.fleet_mode Nav.Fleet_personal

let can_zoom_current_view m =
  if
    is_too_small_viewport m.viewport
    || equal_breakpoint m.breakpoint Micro
    || Option.is_some m.nav.overlay
  then false
  else
    match active_inspector m with
    | Some _ -> false
    | None -> (
        match m.nav.workspace with
        | Nav.Keepers ->
            (not (is_personal_keepers_mode m))
            && Option.is_some (selected_keeper_name m)
        | Nav.Knowledge -> (
            match m.knowledge.active_tab with
            | Nav.Knowledge_board
            | Nav.Knowledge_wiki
            | Nav.Knowledge_artifacts
            | Nav.Knowledge_memory ->
                true)
        | Nav.Work -> (
            match m.work.active_tab with
            | Nav.Work_pipeline
            | Nav.Work_tasks
            | Nav.Work_schedules
            | Nav.Work_harness ->
                true
            | Nav.Work_inbox -> (
                match m.work.inbox_subview with
                | Work_store.Inbox_rules -> true
                | Work_store.Inbox_history -> false
                | Work_store.Inbox_queue ->
                    Option.is_some
                      (Attention.current_filtered_item ~query:m.work.filter_query
                         m.attention))
            | Nav.Work_candle_scorecard -> false)
        | Nav.Runtime -> (
            match m.runtime.active_tab with
            | Nav.Runtime_failover_lanes | Nav.Runtime_fusion -> true
            | Nav.Runtime_tools_usage -> (
                match m.runtime.tools_subview with
                | Runtime_store.Tools_keeper_skills
                | Runtime_store.Tools_quality_gate
                | Runtime_store.Tools_prompts_presets ->
                    true
                | Runtime_store.Tools_usage_calls
                | Runtime_store.Tools_catalog_tree ->
                    false)
            | Nav.Runtime_addons_browser -> m.runtime.addon_catalog_mode
            | Nav.Runtime_quotas_credits
            | Nav.Runtime_efficiency_spend
            | Nav.Runtime_connectors ->
                false)
        | Nav.Infra -> (
            match m.infra.active_tab with
            | Nav.Infra_sandboxes
            | Nav.Infra_repos_changes
            | Nav.Infra_activity_logs
            | Nav.Infra_code ->
                true)
        | Nav.Pulse -> false)

let is_zoomed_active m = m.nav.zoomed && can_zoom_current_view m

let target_keeper_for_lifecycle m =
  match active_inspector m with
  | Some _ -> target_keeper m
  | None -> (
      match m.nav.workspace with
      | Nav.Keepers -> (
          match m.fleet.selected_collapsed_company with
          | Some _
            when Nav.equal_keepers_fleet_mode m.fleet.fleet_mode
                   Nav.Fleet_companies
                 && m.nav.pane_index = 0
                 && not (is_zoomed_active m) ->
              None
          | Some _ | None -> selected_keeper_name m)
      | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra ->
          target_keeper m)

let pulse_panes m =
  if Attention.is_empty m.attention then
    [ Pulse_companies; Pulse_goals; Pulse_world ]
  else [ Pulse_attention; Pulse_companies; Pulse_goals; Pulse_world ]

let active_pulse_pane m =
  let panes = pulse_panes m in
  let idx = Store_scroll.clamp_index (List.length panes) m.nav.pane_index in
  match List.nth_opt panes idx with
  | Some p -> p
  | None -> Pulse_companies

let is_in_keeper_chat m =
  (not (is_personal_keepers_mode m))
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
  && Option.is_some (selected_keeper_name m)
  && (m.nav.pane_index >= 1 || is_zoomed_active m)

let uses_keeper_split ~width m =
  (equal_breakpoint m.breakpoint Wide || equal_breakpoint m.breakpoint Standard)
  && width >= 104 && not (is_zoomed_active m)

let fast_approval_entry_access (e : Attention.entry) =
  match e.payload with
  | Attention.Payload_tool_approval _ | Attention.Payload_ask _ ->
      Rbac.Keeper_operator_decision
  | Attention.Payload_gate _ | Attention.Payload_goal_confirmation _ ->
      Rbac.Admin_only

let fast_approval_strip_item m =
  let on_work_inbox =
    Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
  in
  if
    is_too_small_viewport m.viewport
    || equal_breakpoint m.breakpoint Micro
    || (on_work_inbox
        && not
             (Work_store.equal_inbox_subview m.work.inbox_subview
                Work_store.Inbox_queue))
  then
    None
  else
    let allowed e =
      Rbac.is_allowed m.auth_session (fast_approval_entry_access e)
    in
    let candidate =
      match m.nav.overlay with
      | Some (Nav.System_gate _) -> None
      | Some
          ( Nav.Palette
          | Nav.Account
          | Nav.Settings _
          | Nav.Incidents
          | Nav.Queue_context _
          | Nav.Inline_action _
          | Nav.Ask_answer
          | Nav.Help )
      | None ->
          if Option.is_none m.nav.inspector && on_work_inbox then
            match
              Attention.current_filtered_item ~query:m.work.filter_query
                m.attention
            with
            | Some e when not (Attention.is_in_flight ~id:e.id m.attention) -> (
                match e.payload with
                | Attention.Payload_tool_approval _
                | Attention.Payload_gate _
                | Attention.Payload_goal_confirmation _ ->
                    Some e
                | Attention.Payload_ask _ -> None)
            | Some _ | None -> None
          else if
            Option.is_none m.nav.inspector
            && Nav.equal_workspace m.nav.workspace Nav.Pulse
            && equal_pulse_pane (active_pulse_pane m) Pulse_attention
          then
            match Attention.current_filtered_item ~query:"" m.attention with
            | Some e when not (Attention.is_in_flight ~id:e.id m.attention) ->
                Some e
            | Some _ | None -> None
          else if
            Option.is_some m.attention.selected_id
            && Option.is_none (Attention.current_triage_item m.attention)
          then None
          else Attention.top_fast_path ~eligible:allowed m.attention
    in
    match candidate with
    | Some e when allowed e -> Some e
    | Some _ | None -> None

let composer_mode m =
  if
    Drafts.is_focused m.drafts
    || Drafts.is_voice_active m.drafts
    || Drafts.current_draft_is_multiline m.drafts
  then Expanded_multiline
  else
    match m.breakpoint with
    | Wide | Standard -> Collapsed_bar
    | Compact | Micro ->
        let keeper = Drafts.target_keeper_key m.drafts in
        let has_tx =
          Drafts.has_active_tx_for ~keeper m.drafts
          || Fleet_store.has_active_chat_stream ~keeper m.fleet
          || Option.is_some (Fleet_store.active_turn_for ~keeper m.fleet)
        in
        if
          (not (Drafts.has_non_empty_draft m.drafts))
          && (not (is_in_keeper_chat m))
          && not has_tx
        then Auto_folded_pill
        else Collapsed_bar

let keeper_dive_focused m =
  is_zoomed_active m
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Option.is_some (selected_keeper_name m)

let sidebar_width = 24
let sidebar_gap = 1
let sidebar_docked_min_cols = 132
let sidebar_width_delta_min = -6
let sidebar_width_delta_max = 12
let split_ratio_delta_min = -0.14
let split_ratio_delta_max = 0.20

let clamp_sidebar_width_delta d =
  max sidebar_width_delta_min (min sidebar_width_delta_max d)

let clamp_split_ratio_delta d =
  if not (Float.is_finite d) then 0.0
  else Float.max split_ratio_delta_min (Float.min split_ratio_delta_max d)

let effective_sidebar_width m =
  max 18 (min 36 (sidebar_width + clamp_sidebar_width_delta m.nav.sidebar_width_delta))

let effective_split_ratio ~base ?(min_ratio = 0.24) ?(max_ratio = 0.72) m =
  let d = clamp_split_ratio_delta m.nav.split_ratio_delta in
  if Float.equal d 0.0 then base
  else Float.max min_ratio (Float.min max_ratio (base +. d))

let effective_split_ratio_for_width ~total_w ~base ?(min_pane_w = 24)
    ?(min_ratio = 0.24) ?(max_ratio = 0.72) m =
  let raw = effective_split_ratio ~base ~min_ratio ~max_ratio m in
  if total_w <= 0 then raw
  else
    let eff_min = max 1 min_pane_w in
    let usable = max 1 (total_w - 2) in
    if usable >= eff_min * 2 then
      let lo = Float.max min_ratio (float_of_int eff_min /. float_of_int usable) in
      let hi =
        Float.min max_ratio
          (float_of_int (usable - eff_min) /. float_of_int usable)
      in
      if lo <= hi then Float.max lo (Float.min hi raw)
      else Float.max min_ratio (Float.min max_ratio raw)
    else
      let d = clamp_split_ratio_delta m.nav.split_ratio_delta in
      if Float.equal d 0.0 then base
      else Float.max 0.35 (Float.min 0.65 raw)

let activity_logs_three_pane_ratios ~total_w m =
  let left =
    effective_split_ratio_for_width ~total_w ~base:0.50 ~min_pane_w:24
      ~min_ratio:0.38 ~max_ratio:0.58 m
  in
  let mid = Float.max 0.24 (Float.min 0.44 (0.82 -. left)) in
  (left, mid)

let keeper_split_left_width ~total_w ~gap m =
  let split_budget = max 0 (total_w - max 0 gap) in
  let d = clamp_split_ratio_delta m.nav.split_ratio_delta in
  if Float.equal d 0.0 then
    max 34
      (min 46
         (int_of_float (Float.floor (float_of_int split_budget *. 0.36))))
  else
    let ratio =
      effective_split_ratio_for_width ~total_w ~base:0.36 ~min_pane_w:28
        ~min_ratio:0.24 ~max_ratio:0.56 m
    in
    max 28
      (min (max 28 (split_budget - 36))
         (int_of_float (Float.floor (float_of_int split_budget *. ratio))))

let tool_inspector_top_height ~body_h =
  if body_h >= 24 then min 14 (body_h * 45 / 100)
  else if body_h >= 20 then 9
  else 6

let adjust_sidebar_width ~delta m =
  let sidebar_width_delta =
    clamp_sidebar_width_delta (m.nav.sidebar_width_delta + delta)
  in
  { m with nav = { m.nav with sidebar_width_delta } }

let adjust_split_ratio ~delta m =
  let split_ratio_delta =
    clamp_split_ratio_delta (m.nav.split_ratio_delta +. delta)
  in
  { m with nav = { m.nav with split_ratio_delta } }

let reset_pane_sizes m =
  {
    m with
    nav = { m.nav with sidebar_width_delta = 0; split_ratio_delta = 0.0 };
  }

let is_sidebar_section_collapsed sec m =
  List.exists (Nav.equal_menu_section sec) m.nav.collapsed_sidebar_sections

let toggle_sidebar_section sec m =
  let collapsed_sidebar_sections =
    if is_sidebar_section_collapsed sec m then
      List.filter
        (fun s -> not (Nav.equal_menu_section s sec))
        m.nav.collapsed_sidebar_sections
    else sec :: m.nav.collapsed_sidebar_sections
  in
  { m with nav = { m.nav with collapsed_sidebar_sections } }

let toggle_active_sidebar_section m =
  match Nav.menu_item_of_index m.nav.sidebar_cursor with
  | Some item -> toggle_sidebar_section item.section m
  | None -> m

let sidebar_docked m =
  (not (is_too_small_viewport m.viewport))
  && (not (equal_breakpoint m.breakpoint Micro))
  && not (keeper_dive_focused m)
  && m.viewport.cols >= sidebar_docked_min_cols
  &&
  match m.nav.sidebar_open with
  | Some false -> false
  | None | Some true -> true

let sidebar_drawer_open m =
  (not (is_too_small_viewport m.viewport))
  && (not (equal_breakpoint m.breakpoint Micro))
  && not (keeper_dive_focused m)
  && (not (sidebar_docked m))
  &&
  match m.nav.sidebar_open with
  | Some true -> true
  | None | Some false -> false

let sidebar_visible m = sidebar_docked m || sidebar_drawer_open m

let sidebar_has_focus m =
  sidebar_visible m
  && m.nav.sidebar_focused
  && Option.is_none m.nav.overlay
  && (not m.nav.filter_focused)
  && not (Drafts.is_focused m.drafts)

type sidebar_row =
  | Sidebar_section of Nav.menu_section
  | Sidebar_item of {
      index : int;
      item : Nav.menu_item;
    }

let sidebar_visual_rows_for ~collapsed =
  let is_collapsed sec = List.exists (Nav.equal_menu_section sec) collapsed in
  let acc = ref [] in
  let prev_sec = ref None in
  List.iteri
    (fun index (item : Nav.menu_item) ->
      let changed =
        match !prev_sec with
        | Some s -> not (Nav.equal_menu_section s item.section)
        | None -> true
      in
      if changed then begin
        acc := Sidebar_section item.section :: !acc;
        prev_sec := Some item.section
      end;
      if not (is_collapsed item.section) then
        acc := Sidebar_item { index; item } :: !acc)
    Nav.all_menu_items;
  List.rev !acc

let sidebar_visual_rows = sidebar_visual_rows_for ~collapsed:[]

let sidebar_cursor_visual_row_for ~rows ~cursor =
  let cursor_sec =
    Option.map (fun (it : Nav.menu_item) -> it.section)
      (Nav.menu_item_of_index cursor)
  in
  let rec find_item row = function
    | [] -> None
    | Sidebar_item { index; _ } :: _ when Int.equal index cursor -> Some row
    | (Sidebar_section _ | Sidebar_item _) :: rest -> find_item (row + 1) rest
  in
  match find_item 0 rows with
  | Some r -> r
  | None -> (
      match cursor_sec with
      | None -> 0
      | Some target_sec ->
          let rec find_sec row = function
            | [] -> 0
            | Sidebar_section sec :: _ when Nav.equal_menu_section sec target_sec
              ->
                row
            | (Sidebar_section _ | Sidebar_item _) :: rest ->
                find_sec (row + 1) rest
          in
          find_sec 0 rows)

let sidebar_cursor_visual_row ~cursor =
  sidebar_cursor_visual_row_for ~rows:sidebar_visual_rows ~cursor

let sidebar_has_below_overflow_for ~rows ~inner_h ~start =
  let total = List.length rows in
  inner_h >= 3 && start + inner_h < total

let sidebar_has_below_overflow ~inner_h ~start =
  sidebar_has_below_overflow_for ~rows:sidebar_visual_rows ~inner_h ~start

let sidebar_visible_data_rows_for ~rows ~inner_h ~start =
  if sidebar_has_below_overflow_for ~rows ~inner_h ~start then inner_h - 1
  else inner_h

let sidebar_visible_data_rows ~inner_h ~start =
  sidebar_visible_data_rows_for ~rows:sidebar_visual_rows ~inner_h ~start

let sidebar_hidden_below_sections_for ~rows ~inner_h ~start =
  let cutoff = start + sidebar_visible_data_rows_for ~rows ~inner_h ~start in
  let add_unique acc sec =
    if List.exists (Nav.equal_menu_section sec) acc then acc else sec :: acc
  in
  let rec walk idx acc = function
    | [] -> List.rev acc
    | row :: rest ->
        let acc =
          if idx < cutoff then acc
          else
            match row with
            | Sidebar_section sec -> add_unique acc sec
            | Sidebar_item { item; _ } -> add_unique acc item.section
        in
        walk (idx + 1) acc rest
  in
  walk 0 [] rows

let sidebar_hidden_below_sections ~inner_h ~start =
  sidebar_hidden_below_sections_for ~rows:sidebar_visual_rows ~inner_h ~start

let sidebar_viewport_start_for ~rows ~inner_h ~scroll ~cursor =
  let total = List.length rows in
  if inner_h <= 0 || total <= inner_h then 0
  else
    let vis_row = sidebar_cursor_visual_row_for ~rows ~cursor in
    let max_start = max 0 (total - inner_h) in
    let s0 = max 0 (min max_start scroll) in
    let target_top = if cursor = 0 then 0 else max 0 (vis_row - 1) in
    let s1 =
      if target_top < s0 then target_top
      else
        let eff_h =
          if inner_h >= 3 && s0 + inner_h < total && vis_row < total - 1 then
            inner_h - 1
          else inner_h
        in
        if vis_row >= s0 + eff_h then vis_row - eff_h + 1 else s0
    in
    max 0 (min max_start s1)

let sidebar_viewport_start ~inner_h ~scroll ~cursor =
  sidebar_viewport_start_for ~rows:sidebar_visual_rows ~inner_h ~scroll ~cursor

let active_menu_target m =
  match m.nav.overlay with
  | Some Nav.Account -> Nav.Menu_account
  | Some (Nav.Settings _) -> Nav.Menu_settings
  | Some Nav.Incidents -> Nav.Menu_incidents
  | Some (Nav.Queue_context _) -> Nav.Menu_queue_context
  | Some Nav.Help -> Nav.Menu_help
  | Some (Nav.Palette | Nav.Inline_action _ | Nav.Ask_answer | Nav.System_gate _) | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> Nav.Menu_pulse
      | Nav.Work -> Nav.Menu_work m.work.active_tab
      | Nav.Knowledge -> Nav.Menu_knowledge m.knowledge.active_tab
      | Nav.Keepers -> (
          let tab_opt =
            match active_inspector m with
            | Some _ -> None
            | None -> Some m.fleet.keeper_dive_tab
          in
          match tab_opt with
          | Some tab -> Nav.Menu_keeper_tab tab
          | None -> Nav.Menu_keepers)
      | Nav.Runtime -> Nav.Menu_runtime m.runtime.active_tab
      | Nav.Infra -> Nav.Menu_infra m.infra.active_tab)

let sync_sidebar_cursor m =
  let idx = Nav.menu_item_index (active_menu_target m) in
  { m with nav = { m.nav with sidebar_cursor = idx } }

let outer_margin_for = function
  | Wide | Standard -> 1
  | Compact | Micro -> 0

let full_inset_width m =
  let cols = max 0 m.viewport.cols in
  let margin = outer_margin_for m.breakpoint in
  if margin <= 0 || cols <= margin * 2 then cols else cols - (margin * 2)

let inner_body_width m =
  let full = full_inset_width m in
  let sw = effective_sidebar_width m in
  if sidebar_docked m && full >= sw + 20 then
    max 0 (full - sw - sidebar_gap)
  else full

let has_sub_tab_bar_for_model m =
  match active_inspector m with
  | Some _ -> true
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> false
      | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra -> true)

let vertical_chrome_bands m =
  let rows = max 0 m.viewport.rows in
  let top_rail_h = if rows >= 1 then 1 else 0 in
  let footer_h = if rows >= 2 then 1 else 0 in
  if is_too_small_viewport m.viewport || equal_breakpoint m.breakpoint Micro
  then
    let body_h = max 0 (rows - top_rail_h - footer_h) in
    (top_rail_h, body_h, 0, 0)
  else
    let sub_h = if has_sub_tab_bar_for_model m && rows >= 5 then 1 else 0 in
    let top_h = top_rail_h + sub_h in
    let avail = max 0 (rows - top_h - footer_h) in
    let raw_comp_h =
      match composer_mode m with
      | Auto_folded_pill -> 0
      | Collapsed_bar -> 1
      | Expanded_multiline ->
          let max_h = max 2 (min 6 (rows / 4)) in
          let cap = max 1 (min 6 max_h) in
          let draft_lines =
            List.length
              (String.split_on_char '\n' (Drafts.current_draft m.drafts).text)
          in
          let extra = if Drafts.is_voice_active m.drafts then 1 else 0 in
          max 2 (min cap (draft_lines + 1 + extra))
    in
    let comp_h = min raw_comp_h (max 0 (avail - 3)) in
    let approval_h =
      if Option.is_some (fast_approval_strip_item m) && avail - comp_h >= 4 then
        1
      else 0
    in
    let footer_sep_h =
      if
        equal_breakpoint m.breakpoint Wide
        && rows >= 36
        && avail - comp_h - approval_h >= 24
      then 1
      else 0
    in
    let comp_y = rows - footer_h - footer_sep_h - comp_h in
    let approval_y = comp_y - approval_h in
    let body_h = max 0 (approval_y - top_h) in
    (top_h, body_h, comp_y, comp_h)

let inner_body_height m =
  let _, body_h, _, _ = vertical_chrome_bands m in
  body_h

let composer_rect m =
  let cols = max 0 m.viewport.cols in
  let _, _, comp_y, comp_h = vertical_chrome_bands m in
  if comp_h > 0 && cols > 0 then
    Some (Rect.make ~x:0 ~y:comp_y ~w:cols ~h:comp_h)
  else None

let body_top_y m =
  let rows = max 0 m.viewport.rows in
  let top_rail_h = if rows >= 1 then 1 else 0 in
  if is_too_small_viewport m.viewport || equal_breakpoint m.breakpoint Micro
  then top_rail_h
  else
    let sub_h = if has_sub_tab_bar_for_model m && rows >= 5 then 1 else 0 in
    top_rail_h + sub_h

let sidebar_rect m =
  let cols = max 0 m.viewport.cols in
  let top_h = body_top_y m in
  let body_h = inner_body_height m in
  let margin = outer_margin_for m.breakpoint in
  let full_w = full_inset_width m in
  let sw = effective_sidebar_width m in
  if body_h <= 0 then None
  else if sidebar_docked m && full_w >= sw + 20 then
    Some (Rect.make ~x:margin ~y:top_h ~w:sw ~h:body_h)
  else if sidebar_drawer_open m && full_w >= 20 then
    let dw = min (sw + 2) (max 18 (cols - 4)) in
    let dx = margin in
    Some (Rect.make ~x:dx ~y:top_h ~w:dw ~h:body_h)
  else None

let body_rect m =
  let top_h = body_top_y m in
  let body_h = inner_body_height m in
  let margin = outer_margin_for m.breakpoint in
  let full_w = full_inset_width m in
  let sw = effective_sidebar_width m in
  if sidebar_docked m && full_w >= sw + 20 then
    Rect.make
      ~x:(margin + sw + sidebar_gap)
      ~y:top_h
      ~w:(max 0 (full_w - sw - sidebar_gap))
      ~h:body_h
  else Rect.make ~x:margin ~y:top_h ~w:full_w ~h:body_h

let work_pipeline_has_linked_card m =
  (not (is_zoomed_active m))
  && inner_body_width m >= 96 && inner_body_height m >= 15

let work_pipeline_verifs_visible m =
  work_pipeline_has_linked_card m
  && Work_store.filtered_verifications m.work <> []
  && inner_body_height m >= 18

let is_work_goal_zoomed m =
  Option.is_none m.nav.overlay
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Work
  && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
  && is_zoomed_active m

let is_work_task_zoomed m =
  Option.is_none m.nav.overlay
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Work
  && Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
  && is_zoomed_active m

let has_preserved_ask_return (nav : nav_state) =
  let has_ask_in_inspector_return = function
    | Some (_, _, ov) -> Option.equal Nav.equal_overlay ov (Some Nav.Ask_answer)
    | None -> false
  in
  has_ask_in_inspector_return nav.inspector_return
  || List.exists
       (fun (f : workspace_return_frame) ->
         Option.equal Nav.equal_overlay f.overlay (Some Nav.Ask_answer)
         || has_ask_in_inspector_return f.inspector_return)
       nav.workspace_return_stack

let detail_visible m =
  if is_too_small_viewport m.viewport || equal_breakpoint m.breakpoint Micro then
    false
  else if Option.is_some (active_inspector m) then true
  else if
    is_zoomed_active { m with nav = { m.nav with overlay = None } }
  then true
  else
    match m.nav.workspace with
    | Nav.Pulse -> false
    | Nav.Keepers -> uses_keeper_split ~width:(inner_body_width m) m
    | Nav.Knowledge -> true
    | Nav.Work -> (
        match m.work.active_tab with
        | Nav.Work_inbox -> (
            match m.work.inbox_subview with
            | Work_store.Inbox_rules -> true
            | Work_store.Inbox_history -> false
            | Work_store.Inbox_queue ->
                Option.is_some
                  (Attention.current_filtered_item ~query:m.work.filter_query
                     m.attention))
        | Nav.Work_pipeline
        | Nav.Work_tasks
        | Nav.Work_schedules
        | Nav.Work_candle_scorecard
        | Nav.Work_harness ->
            true)
    | Nav.Runtime -> (
        match m.runtime.active_tab with
        | Nav.Runtime_efficiency_spend -> false
        | Nav.Runtime_tools_usage -> (
            match m.runtime.tools_subview with
            | Runtime_store.Tools_keeper_skills
            | Runtime_store.Tools_quality_gate
            | Runtime_store.Tools_prompts_presets ->
                true
            | Runtime_store.Tools_usage_calls
            | Runtime_store.Tools_catalog_tree ->
                false)
        | Nav.Runtime_quotas_credits
        | Nav.Runtime_failover_lanes
        | Nav.Runtime_fusion
        | Nav.Runtime_connectors
        | Nav.Runtime_addons_browser ->
            true)
    | Nav.Infra -> (
        match m.infra.active_tab with
        | Nav.Infra_sandboxes -> inner_body_width m >= 100
        | Nav.Infra_repos_changes
        | Nav.Infra_activity_logs
        | Nav.Infra_code ->
            true)

let task_dive_has_two_main_panes m task_id =
  match
    List.find_opt
      (fun (tk : Wire_work.task) -> String.equal tk.id task_id)
      (Work_store.tasks m.work)
  with
  | Some tk ->
      Option.is_some tk.description
      && Option.is_some (Work_store.verification_for_task ~task:tk m.work)
  | None -> false

let dive_work_json_pane_index m =
  if not m.infra.show_raw_json then None
  else
    match active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        if inner_body_width m < 88 then Some 0 else Some 1
    | Some (Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) ->
        None
    | None ->
        if
          is_work_goal_zoomed m
          && Option.is_some (Work_store.selected_goal m.work)
        then if inner_body_width m < 88 then Some 0 else Some 2
        else if is_work_task_zoomed m then
          match Work_store.selected_task m.work with
          | None -> None
          | Some tk ->
              if inner_body_width m < 88 then Some 0
              else Some (if task_dive_has_two_main_panes m tk.id then 2 else 1)
        else None

let layout_breakpoint m =
  match m.breakpoint with
  | Wide -> Masc_tui_ui.Layout.Wide
  | Standard -> Masc_tui_ui.Layout.Standard
  | Compact -> Masc_tui_ui.Layout.Compact
  | Micro -> Masc_tui_ui.Layout.Micro

let card_pad_x m ~width =
  Masc_tui_ui.Layout.card_pad_x_for_width (layout_breakpoint m) width

let keeper_preview_has_inner_split m =
  match selected_keeper_name m with
  | None -> false
  | Some name -> (
      match m.fleet.keeper_dive_tab with
      | Nav.Keeper_trace -> (
          let ks =
            Keeper_context_store.get_keeper ~keeper:name m.keeper_context
          in
          match ks.trace_section with
          | Keeper_context_store.Trace_tool_calls -> true
          | Keeper_context_store.Trace_context -> (
              match ks.subtab with
              | Keeper_context_store.Ctx_exact_input
              | Keeper_context_store.Ctx_prompt_blocks ->
                  true
              | Keeper_context_store.Ctx_composition
              | Keeper_context_store.Ctx_flow
              | Keeper_context_store.Ctx_input_map
              | Keeper_context_store.Ctx_response ->
                  false)
          | Keeper_context_store.Trace_metrics_logs
          | Keeper_context_store.Trace_runtime ->
              false)
      | Nav.Keeper_chat
      | Nav.Keeper_memory
      | Nav.Keeper_work_sandbox
      | Nav.Keeper_config
      | Nav.Keeper_identity ->
          false)

let has_active_memory_reading m =
  let scope_opt =
    match active_inspector m with
    | Some _ -> None
    | None -> (
        match m.nav.workspace with
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_memory ->
            Some m.knowledge.memory_diff_keeper
        | Nav.Keepers
          when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory -> (
            match selected_keeper_name m with
            | Some name -> Some (Some name)
            | None -> None)
        | Nav.Pulse
        | Nav.Work
        | Nav.Keepers
        | Nav.Knowledge
        | Nav.Runtime
        | Nav.Infra ->
            None)
  in
  match scope_opt, m.knowledge.memory_reading with
  | Some keeper_opt, Some entry ->
      Knowledge_store.memory_reading_matches_scope ~keeper_opt entry
  | (Some _ | None), (Some _ | None) -> false

let focusable_pane_count m =
  if is_too_small_viewport m.viewport || equal_breakpoint m.breakpoint Micro then
    1
  else
    match m.nav.overlay with
    | Some (Nav.Settings _) ->
        if Config_store.is_two_pane_width ~cols:m.viewport.cols then 2 else 1
    | Some
        ( Nav.Palette
        | Nav.Account
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.System_gate _ ) ->
        1
    | None -> (
        match active_inspector m with
        | Some (Nav.Verification_inspector _) ->
            if m.infra.show_raw_json && inner_body_width m >= 88 then 2 else 1
        | Some (Nav.Tool_inspector _) -> 2
        | Some (Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) -> 1
        | None ->
            if is_zoomed_active m then
              match m.nav.workspace with
              | Nav.Keepers when keeper_preview_has_inner_split m -> 2
              | Nav.Work -> (
                  match m.work.active_tab with
                  | Nav.Work_pipeline -> (
                      match Work_store.selected_goal m.work with
                      | None -> 1
                      | Some _ ->
                          if m.infra.show_raw_json then
                            if inner_body_width m >= 88 then 3 else 1
                          else 2)
                  | Nav.Work_tasks -> (
                      match Work_store.selected_task m.work with
                      | None -> 1
                      | Some tk ->
                          if m.infra.show_raw_json && inner_body_width m < 88
                          then 1
                          else
                            let main_panes =
                              if task_dive_has_two_main_panes m tk.id then 2
                              else 1
                            in
                            let json_panes =
                              if
                                m.infra.show_raw_json
                                && inner_body_width m >= 88
                              then 1
                              else 0
                            in
                            main_panes + json_panes)
                  | Nav.Work_schedules
                  | Nav.Work_inbox
                  | Nav.Work_candle_scorecard
                  | Nav.Work_harness ->
                      1)
              | Nav.Pulse
              | Nav.Keepers
              | Nav.Knowledge
              | Nav.Runtime
              | Nav.Infra ->
                  1
            else
          match m.nav.workspace with
          | Nav.Pulse -> List.length (pulse_panes m)
          | Nav.Work -> (
              match m.work.active_tab with
              | Nav.Work_pipeline ->
                  if work_pipeline_has_linked_card m then 3 else 2
              | Nav.Work_tasks | Nav.Work_schedules -> 2
              | Nav.Work_inbox -> (
                  match m.work.inbox_subview with
                  | Work_store.Inbox_rules -> 2
                  | Work_store.Inbox_history -> 1
                  | Work_store.Inbox_queue ->
                      if
                        Option.is_some
                          (Attention.current_filtered_item
                             ~query:m.work.filter_query m.attention)
                      then 2
                      else 1)
              | Nav.Work_candle_scorecard -> 2
              | Nav.Work_harness -> 2)
          | Nav.Knowledge -> 2
          | Nav.Keepers ->
              if is_personal_keepers_mode m then
                if inner_body_width m >= 88 then 2 else 1
              else
                let empty_filter =
                  String.equal (String.trim m.fleet.filter_query) ""
                in
                let has_roster_or_loading =
                  (if empty_filter then
                     match Observed.to_option m.fleet.keepers with
                     | Some (_ :: _) -> true
                     | Some [] | None -> not (Observed.is_value m.fleet.keepers)
                   else
                     Fleet_store.filtered_keepers m.fleet <> []
                     || Fleet_store.companies_nav_rows m.fleet <> [])
                  || Option.is_some (selected_keeper_name m)
                in
                if
                  (equal_breakpoint m.breakpoint Wide
                   || equal_breakpoint m.breakpoint Standard)
                  && inner_body_width m >= 104
                  && has_roster_or_loading
                then if keeper_preview_has_inner_split m then 3 else 2
                else 1
          | Nav.Runtime -> (
              match m.runtime.active_tab with
              | Nav.Runtime_efficiency_spend -> 1
              | Nav.Runtime_tools_usage -> (
                  match m.runtime.tools_subview with
                  | Runtime_store.Tools_keeper_skills
                  | Runtime_store.Tools_quality_gate
                  | Runtime_store.Tools_prompts_presets ->
                      2
                  | Runtime_store.Tools_usage_calls
                  | Runtime_store.Tools_catalog_tree ->
                      1)
              | Nav.Runtime_connectors -> 3
              | Nav.Runtime_quotas_credits
              | Nav.Runtime_failover_lanes
              | Nav.Runtime_fusion
              | Nav.Runtime_addons_browser ->
                  2)
          | Nav.Infra -> (
              match m.infra.active_tab with
              | Nav.Infra_sandboxes ->
                  if inner_body_width m >= 100 then 2 else 1
              | Nav.Infra_code -> 2
              | Nav.Infra_activity_logs ->
                  if m.infra.acting_rail_open && inner_body_width m >= 104 then 3
                  else 2
              | Nav.Infra_repos_changes ->
                  if Infra_store.repo_changes m.infra <> [] then 3 else 2))

let split_h_ratio ~(gap : int) (r : Rect.t) (ratio : float) : Rect.t * Rect.t =
  let avail = max 0 (r.w - gap) in
  let lw = int_of_float (float_of_int avail *. ratio) in
  let lw = max 0 (min avail lw) in
  let rw = max 0 (avail - lw) in
  ( Rect.make ~x:r.x ~y:r.y ~w:lw ~h:r.h
  , Rect.make ~x:(r.x + lw + gap) ~y:r.y ~w:rw ~h:r.h )

let split_v_ratio ~(gap : int) (r : Rect.t) (ratio : float) : Rect.t * Rect.t =
  let avail = max 0 (r.h - gap) in
  let th = int_of_float (float_of_int avail *. ratio) in
  let th = max 0 (min avail th) in
  let bh = max 0 (avail - th) in
  ( Rect.make ~x:r.x ~y:r.y ~w:r.w ~h:th
  , Rect.make ~x:r.x ~y:(r.y + th + gap) ~w:r.w ~h:bh )

(* The Connectors screen draws the connector list above the selected
   connector's bindings in its left column, and the mouse hit test splits that
   column the same way. A card needs five rows; when two cards and their gap do
   not fit, only the one [show_bindings] names is drawn. *)
let connector_card_min_h = 5
let connector_split_min_h = (2 * connector_card_min_h) + 1

let connector_column_rects ~bp ~show_bindings m (rect : Rect.t) =
  if rect.h >= connector_split_min_h then
    let list_h =
      Masc_tui_ui.Layout.adaptive_list_height
        ~items:(List.length (Runtime_store.filtered_connectors m.runtime))
        ~min_h:connector_card_min_h
        ~max_h:(Int.max connector_card_min_h (rect.h / 2))
        ()
    in
    match
      Masc_tui_ui.Layout.split_v_bp bp rect
        [ Masc_tui_ui.Layout.Fixed list_h; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ list; bindings ] -> (list, bindings)
    | _ -> (rect, Rect.empty)
  else if show_bindings then (Rect.empty, rect)
  else (rect, Rect.empty)

let pane_rects m =
  let br = body_rect m in
  let gap_h = match m.breakpoint with Wide -> 2 | Standard | Compact | Micro -> 1 in
  let gap_v = match m.breakpoint with Wide | Standard -> 1 | Compact | Micro -> 0 in
  let is_compact = equal_breakpoint m.breakpoint Compact in
  let split2 ~left_ratio ~top_ratio r =
    if is_compact then split_v_ratio ~gap:gap_v r top_ratio
    else split_h_ratio ~gap:gap_h r left_ratio
  in
  let split_v_fixed ~(gap : int) (r : Rect.t) (top_h : int) : Rect.t * Rect.t =
    let th = max 0 (min r.h top_h) in
    let bh = max 0 (r.h - th - gap) in
    ( Rect.make ~x:r.x ~y:r.y ~w:r.w ~h:th
    , Rect.make ~x:r.x ~y:(r.y + th + gap) ~w:r.w ~h:bh )
  in
  let split_keeper_inner tab (r : Rect.t) =
    match tab with
    | Nav.Keeper_trace -> (
        let trace_sec =
          match selected_keeper_name m with
          | Some name ->
              (Keeper_context_store.get_keeper ~keeper:name m.keeper_context)
                .trace_section
          | None -> Keeper_context_store.Trace_context
        in
        match trace_sec with
        | Keeper_context_store.Trace_tool_calls ->
            if r.w >= 76 then split_h_ratio ~gap:2 r 0.50
            else split_v_ratio ~gap:1 r 0.46
        | Keeper_context_store.Trace_context ->
            if r.w >= 72 then split_h_ratio ~gap:2 r 0.44
            else split_v_ratio ~gap:1 r 0.48
        | Keeper_context_store.Trace_metrics_logs
        | Keeper_context_store.Trace_runtime ->
            (r, Rect.empty))
    | Nav.Keeper_chat
    | Nav.Keeper_memory
    | Nav.Keeper_work_sandbox
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        (r, Rect.empty)
  in
  let n = focusable_pane_count m in
  if n <= 1 || Rect.is_empty br then [ br ]
  else
    match active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        if m.infra.show_raw_json && inner_body_width m >= 88 then
          let ratio =
            effective_split_ratio_for_width ~total_w:br.w ~base:0.58 m
          in
          let l, r = split_h_ratio ~gap:gap_h br ratio in
          [ l; r ]
        else [ br ]
    | Some (Nav.Tool_inspector _) ->
        let top_h = tool_inspector_top_height ~body_h:br.h in
        let t, b = split_v_fixed ~gap:gap_v br top_h in
        [ t; b ]
    | Some (Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) ->
        [ br ]
    | None -> (
        if is_zoomed_active m then
          if
            Nav.equal_workspace m.nav.workspace Nav.Keepers
            && keeper_preview_has_inner_split m
          then
            let l, r = split_keeper_inner m.fleet.keeper_dive_tab br in
            [ l; r ]
          else if is_work_goal_zoomed m || is_work_task_zoomed m then
            if m.infra.show_raw_json && inner_body_width m >= 88 then
              let ratio =
                effective_split_ratio_for_width ~total_w:br.w ~base:0.58 m
              in
              let l, r = split_h_ratio ~gap:gap_h br ratio in
              if n >= 3 then
                let lt, lb = split_v_ratio ~gap:0 l 0.5 in
                [ lt; lb; r ]
              else [ l; r ]
            else
              let t, b = split_v_ratio ~gap:0 br 0.5 in
              [ t; b ]
          else [ br ]
        else
        match m.nav.workspace with
        | Nav.Pulse ->
            let work_r =
              match m.breakpoint with
              | (Wide | Standard) when br.h >= 24 ->
                  Rect.make ~x:br.x ~y:(br.y + 1) ~w:br.w ~h:(br.h - 1)
              | Wide | Standard | Compact | Micro -> br
            in
            let hero_h =
              match m.breakpoint with
              | Wide | Standard -> min 4 work_r.h
              | Compact | Micro -> min 3 work_r.h
            in
            let below_hero =
              Rect.make ~x:work_r.x ~y:(work_r.y + hero_h) ~w:work_r.w
                ~h:(max 0 (work_r.h - hero_h))
            in
            let main_r =
              if gap_v > 0 && below_hero.h > gap_v + 4 then
                Rect.make ~x:below_hero.x ~y:(below_hero.y + gap_v)
                  ~w:below_hero.w ~h:(below_hero.h - gap_v)
              else below_hero
            in
            let panes = pulse_panes m in
            let has_attn =
              List.exists (equal_pulse_pane Pulse_attention) panes
            in
            let attn_n = Attention.count m.attention in
            let groups_n =
              max 1 (List.length (Fleet_store.company_groups m.fleet))
            in
            let attn_h_for max_rows =
              if attn_n = 0 then 1 else min max_rows (max 4 (attn_n + 2))
            in
            if is_compact then
              let a_h = attn_h_for 4 in
              let comp_h = min 9 (max 6 (groups_n + 3)) in
              let a_r, rem1 = split_v_fixed ~gap:0 main_r a_h in
              let c_r, rem2 = split_v_fixed ~gap:0 rem1 (min rem1.h comp_h) in
              let g_h = min (max 0 rem2.h) (if rem2.h >= 8 then 5 else 4) in
              let g_r, w_r = split_v_fixed ~gap:0 rem2 g_h in
              if has_attn then [ a_r; c_r; g_r; w_r ] else [ c_r; g_r; w_r ]
            else
              let pulse_ratio =
                effective_split_ratio_for_width ~total_w:main_r.w ~base:0.46 m
              in
              let left_col, right_col =
                split_h_ratio ~gap:gap_h main_r pulse_ratio
              in
              let a_h =
                attn_h_for (if equal_breakpoint m.breakpoint Wide then 7 else 5)
              in
              let comp_h = min 12 (max 8 (groups_n + 4)) in
              let a_r, rem1 = split_v_fixed ~gap:gap_v left_col a_h in
              let c_h =
                min (max 0 (rem1.h - gap_v - 4)) (max 7 comp_h) |> max 0
              in
              let c_r, g_r = split_v_fixed ~gap:gap_v rem1 c_h in
              if has_attn then [ a_r; c_r; g_r; right_col ]
              else [ c_r; g_r; right_col ]
        | Nav.Work -> (
            match m.work.active_tab with
            | Nav.Work_pipeline ->
                let body =
                  Rect.make ~x:br.x ~y:(br.y + 1) ~w:br.w ~h:(max 0 (br.h - 1))
                in
                let left_ratio =
                  effective_split_ratio_for_width ~total_w:body.w ~base:0.46 m
                in
                let l, r = split2 ~left_ratio ~top_ratio:0.52 body in
                if work_pipeline_has_linked_card m then
                  let l_top, l_bot = split_v_ratio ~gap:gap_v l 0.54 in
                  [ l_top; l_bot; r ]
                else [ l; r ]
            | Nav.Work_tasks ->
                let body =
                  Rect.make ~x:br.x ~y:(br.y + 1) ~w:br.w ~h:(max 0 (br.h - 1))
                in
                let a, b =
                  if body.w >= 96 then
                    let ratio =
                      effective_split_ratio_for_width ~total_w:body.w ~base:0.54 m
                    in
                    split_h_ratio ~gap:gap_h body ratio
                  else split_v_ratio ~gap:gap_v body 0.52
                in
                [ a; b ]
            | Nav.Work_schedules ->
                let a, b =
                  if br.w >= 96 then
                    let ratio =
                      effective_split_ratio_for_width ~total_w:br.w ~base:0.60 m
                    in
                    split_h_ratio ~gap:gap_h br ratio
                  else split_v_ratio ~gap:gap_v br 0.58
                in
                [ a; b ]
            | Nav.Work_inbox ->
                let base_ratio =
                  match m.work.inbox_subview with
                  | Work_store.Inbox_rules -> 0.56
                  | Work_store.Inbox_history -> 0.42
                  | Work_store.Inbox_queue ->
                      if
                        Option.is_some
                          (Attention.current_filtered_item
                             ~query:m.work.filter_query m.attention)
                      then 0.42
                      else 0.56
                in
                let left_ratio =
                  effective_split_ratio_for_width ~total_w:br.w ~base:base_ratio m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.45 br in
                [ a; b ]
            | Nav.Work_candle_scorecard ->
                let kpi_h = if br.h >= 22 then 5 else 0 in
                let main_r =
                  Rect.make ~x:br.x ~y:(br.y + kpi_h) ~w:br.w
                    ~h:(max 0 (br.h - kpi_h))
                in
                let left_r =
                  if main_r.w >= 96 then
                    let ratio =
                      effective_split_ratio_for_width ~total_w:main_r.w
                        ~base:0.56 m
                    in
                    fst (split_h_ratio ~gap:gap_h main_r ratio)
                  else main_r
                in
                let bal_r, ev_r = split_v_ratio ~gap:gap_v left_r 0.54 in
                [ bal_r; ev_r ]
            | Nav.Work_harness ->
                let left_ratio =
                  effective_split_ratio_for_width ~total_w:br.w ~base:0.48 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.48 br in
                [ a; b ])
        | Nav.Knowledge ->
            let base, min_ratio, max_ratio, top_ratio =
              match m.knowledge.active_tab with
              | Nav.Knowledge_board -> (0.48, 0.24, 0.72, 0.54)
              | Nav.Knowledge_wiki -> (0.38, 0.24, 0.62, 0.48)
              | Nav.Knowledge_artifacts -> (0.44, 0.24, 0.72, 0.48)
              | Nav.Knowledge_memory -> (0.48, 0.24, 0.72, 0.48)
            in
            let left_ratio =
              effective_split_ratio_for_width ~total_w:br.w ~base ~min_ratio
                ~max_ratio m
            in
            let a, b = split2 ~left_ratio ~top_ratio br in
            [ a; b ]
        | Nav.Keepers ->
            if is_personal_keepers_mode m then
              let l, r = split_h_ratio ~gap:gap_h br 0.36 in
              [ l; r ]
            else
              let left_w = keeper_split_left_width ~total_w:br.w ~gap:gap_h m in
              let lw = min br.w left_w in
              let l = Rect.make ~x:br.x ~y:br.y ~w:lw ~h:br.h in
              let r =
                Rect.make ~x:(br.x + lw + gap_h) ~y:br.y
                  ~w:(max 0 (br.w - lw - gap_h)) ~h:br.h
              in
              if n = 3 then
                let rl, rr = split_keeper_inner m.fleet.keeper_dive_tab r in
                [ l; rl; rr ]
              else [ l; r ]
        | Nav.Runtime -> (
            let base, top_ratio =
              match m.runtime.active_tab with
              | Nav.Runtime_quotas_credits -> (0.46, 0.48)
              | Nav.Runtime_efficiency_spend -> (0.48, 0.48)
              | Nav.Runtime_failover_lanes -> (0.56, 0.54)
              | Nav.Runtime_fusion -> (0.44, 0.46)
              | Nav.Runtime_tools_usage -> (
                  match m.runtime.tools_subview with
                  | Runtime_store.Tools_prompts_presets -> (0.46, 0.48)
                  | Runtime_store.Tools_usage_calls -> (0.62, 0.48)
                  | Runtime_store.Tools_keeper_skills
                  | Runtime_store.Tools_quality_gate ->
                      (0.52, 0.50)
                  | Runtime_store.Tools_catalog_tree -> (0.48, 0.48))
              | Nav.Runtime_connectors -> (0.50, 0.52)
              | Nav.Runtime_addons_browser -> (0.52, 0.50)
            in
            let left_ratio =
              effective_split_ratio_for_width ~total_w:br.w ~base m
            in
            let a, b = split2 ~left_ratio ~top_ratio br in
            match m.runtime.active_tab with
            | Nav.Runtime_connectors ->
                let list, bindings =
                  connector_column_rects ~bp:(layout_breakpoint m)
                    ~show_bindings:(Int.equal m.nav.pane_index 1) m a
                in
                [ list; bindings; b ]
            | Nav.Runtime_quotas_credits
            | Nav.Runtime_efficiency_spend
            | Nav.Runtime_failover_lanes
            | Nav.Runtime_fusion
            | Nav.Runtime_tools_usage
            | Nav.Runtime_addons_browser ->
                [ a; b ])
        | Nav.Infra -> (
            match m.infra.active_tab with
            | Nav.Infra_sandboxes ->
                let top_h = if br.w >= 100 then 6 else 4 in
                let _, body = split_v_fixed ~gap:gap_v br top_h in
                let a, b =
                  split_h_ratio ~gap:gap_h body
                    (effective_split_ratio_for_width ~total_w:body.w ~base:0.60 m)
                in
                [ a; b ]
            | Nav.Infra_activity_logs when n = 3 -> (
                let left_r, mid_r =
                  activity_logs_three_pane_ratios ~total_w:br.w m
                in
                match
                  Masc_tui_ui.Layout.split_h ~gap:gap_h br
                    [
                      Masc_tui_ui.Layout.Ratio left_r;
                      Masc_tui_ui.Layout.Ratio mid_r;
                      Masc_tui_ui.Layout.Flex 1;
                    ]
                with
                | [ left; mid; right ] -> [ left; mid; right ]
                | _ ->
                    let left, rest = split_h_ratio ~gap:gap_h br left_r in
                    let mid, right = split_h_ratio ~gap:gap_h rest 0.64 in
                    [ left; mid; right ])
            | Nav.Infra_repos_changes when n = 3 ->
                let ratio =
                  effective_split_ratio_for_width ~total_w:br.w ~base:0.42 m
                in
                let left, right = split_h_ratio ~gap:gap_h br ratio in
                let l_top, l_bot = split_v_ratio ~gap:gap_v left 0.52 in
                [ l_top; l_bot; right ]
            | Nav.Infra_code ->
                let left_ratio =
                  effective_split_ratio_for_width ~total_w:br.w ~base:0.32 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.42 br in
                [ a; b ]
            | Nav.Infra_activity_logs ->
                let left_ratio =
                  effective_split_ratio_for_width ~total_w:br.w ~base:0.62 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.56 br in
                [ a; b ]
            | Nav.Infra_repos_changes ->
                let left_ratio =
                  effective_split_ratio_for_width ~total_w:br.w ~base:0.42 m
                in
                let a, b = split2 ~left_ratio ~top_ratio:0.46 br in
                [ a; b ]))

let active_focus_scope m =
  if is_too_small_viewport m.viewport then
    Nav.Overlay_focused (Nav.System_gate Nav.Micro_viewport)
  else
    match m.nav.overlay with
    | Some ov -> Nav.Overlay_focused ov
    | None ->
        if equal_breakpoint m.breakpoint Micro then
          Nav.Overlay_focused (Nav.System_gate Nav.Micro_viewport)
        else if Drafts.is_focused m.drafts then Nav.Composer_focused
        else if sidebar_has_focus m then Nav.Workspace_focused m.nav.workspace
        else (
          match active_inspector m with
          | Some insp -> Nav.Inspector_focused insp
          | None ->
              if
                Nav.equal_workspace m.nav.workspace Nav.Work
                && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
                && Work_store.equal_inbox_subview m.work.inbox_subview
                     Work_store.Inbox_queue
                && (m.nav.pane_index = 1 || focusable_pane_count m <= 1)
                &&
                if
                  not (Attention.is_empty m.attention)
                  || Option.is_some m.attention.selected_id
                then
                  match
                    Attention.current_filtered_item ~query:m.work.filter_query
                      m.attention
                  with
                  | Some { payload = Attention.Payload_ask _; id; _ } ->
                      not (Attention.is_in_flight ~id m.attention)
                  | Some
                      {
                        payload =
                          ( Attention.Payload_tool_approval _
                          | Attention.Payload_gate _
                          | Attention.Payload_goal_confirmation _ );
                        _;
                      }
                  | None ->
                      false
                else Option.is_some (Work_store.selected_open_ask m.work)
              then Nav.Ask_choice_focused
              else Nav.Workspace_focused m.nav.workspace)

let focus_scope_chain m =
  let micro_locked =
    is_too_small_viewport m.viewport || equal_breakpoint m.breakpoint Micro
  in
  let approval_strip_active =
    if sidebar_has_focus m then false
    else if
      (not micro_locked)
      && Option.is_none m.nav.overlay
      && Option.is_none m.nav.inspector
      && Nav.equal_workspace m.nav.workspace Nav.Work
      && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
    then
      if
        Work_store.equal_inbox_subview m.work.inbox_subview
          Work_store.Inbox_queue
      then
        match
          Attention.current_filtered_item ~query:m.work.filter_query m.attention
        with
        | Some e -> not (Attention.is_in_flight ~id:e.id m.attention)
        | None -> false
      else false
    else Option.is_some (fast_approval_strip_item m)
  in
  Keymap.scope_chain_of_focus ~approval_strip_active (active_focus_scope m)

(* Where the app routes keys. Whether the terminal window has focus does not
   move them. *)
let keys_reach_body m =
  (not (is_too_small_viewport m.viewport))
  && (not (equal_breakpoint m.breakpoint Micro))
  && Option.is_none m.nav.overlay
  && (not m.nav.filter_focused)
  && (not (sidebar_has_focus m))
  && not (Drafts.is_focused m.drafts)

let body_has_focus m = m.terminal_focused && keys_reach_body m

let pane_focused m idx = body_has_focus m && Int.equal m.nav.pane_index idx

let personal_memory_in_front m =
  match Personal_memory_store.view m.personal_memory with
  | Some view
    when Nav.equal_workspace m.nav.workspace Nav.Keepers
         && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
         && Option.equal String.equal (selected_keeper_name m)
              (Some view.keeper) ->
      Some view
  | Some _ | None -> None

let personal_memory_takes_keys m =
  if
    keys_reach_body m
    && Option.is_none (active_inspector m)
    && (m.nav.pane_index >= 1 || is_zoomed_active m)
  then personal_memory_in_front m
  else None

let personal_memory_focused m =
  if m.terminal_focused then personal_memory_takes_keys m else None

(* A paste can arrive while the terminal window is out of focus, and it
   belongs to the reason like any other. *)
let personal_memory_confirming m =
  match personal_memory_takes_keys m with
  | None -> false
  | Some view -> (
      match view.retraction with
      | Personal_memory_store.Confirming _ -> true
      | Idle | Withdrawn | Sending _ | Answered _ -> false)

let detail_pane_focused ~detail_index m =
  if is_zoomed_active m then body_has_focus m
  else pane_focused m detail_index

let active_focus_label m =
  let pane_prefix ~ko ~en =
    let n = focusable_pane_count m in
    if n > 1 then
      let idx = Int.min n (Int.max 1 (m.nav.pane_index + 1)) in
      let prefix = Int.to_string idx ^ "/" ^ Int.to_string n ^ " " in
      Say.make ~ko:(prefix ^ ko) ~en:(prefix ^ en)
    else Say.make ~ko ~en
  in
  if is_too_small_viewport m.viewport then
    Say.make ~ko:"화면 너무 작음" ~en:"VIEWPORT TOO SMALL"
  else
  match m.nav.overlay with
  | Some Nav.Help -> Say.make ~ko:"오버레이 · 도움말" ~en:"OVERLAY · Help"
  | Some Nav.Palette -> Say.make ~ko:"오버레이 · 팔레트" ~en:"OVERLAY · Palette"
  | Some Nav.Account ->
      if m.account.token_editor.active then
        Say.make ~ko:"계정 · 토큰 입력" ~en:"ACCOUNT · Token Entry"
      else Say.make ~ko:"오버레이 · 계정/세션" ~en:"OVERLAY · Account/Session"
  | Some (Nav.Settings _) ->
      if Config_store.is_two_pane_width ~cols:m.viewport.cols then
        if
          Config_store.equal_settings_pane m.config.settings_pane
            Config_store.Pane_tree
        then Say.make ~ko:"설정 · 트리" ~en:"SETTINGS · Tree"
        else Say.make ~ko:"설정 · 인스펙터" ~en:"SETTINGS · Inspector"
      else Say.make ~ko:"오버레이 · 설정" ~en:"OVERLAY · Settings"
  | Some Nav.Incidents ->
      Say.make ~ko:"오버레이 · 이력" ~en:"OVERLAY · Incidents"
  | Some (Nav.Queue_context _) ->
      Say.make ~ko:"오버레이 · 큐/컨텍스트" ~en:"OVERLAY · Queue/Ctx"
  | Some (Nav.Inline_action _) ->
      Say.make ~ko:"입력 모달" ~en:"MODAL"
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | Some modal when modal.editing_free_text ->
          Say.make ~ko:"질문 답변 · 직접 입력" ~en:"ASK · Free-text"
      | Some _ | None -> Say.make ~ko:"질문 답변" ~en:"ASK ANSWER")
  | Some (Nav.System_gate _) ->
      Say.make ~ko:"시스템 게이트" ~en:"SYSTEM GATE"
  | None -> (
      if equal_breakpoint m.breakpoint Micro then
        Say.make ~ko:"마이크로 (입력 잠금)" ~en:"MICRO (LOCKED)"
      else if m.nav.filter_focused then Say.make ~ko:"필터 입력" ~en:"FILTER"
      else if Drafts.is_focused m.drafts then
        let k =
          match m.drafts.active_keeper with
          | Some name when not (String.equal (String.trim name) "") ->
              " @" ^ name
          | Some _ | None -> ""
        in
        Say.make ~ko:("입력창" ^ k) ~en:("COMPOSER" ^ k)
      else if sidebar_has_focus m then
        Say.make ~ko:"메뉴" ~en:"MENU"
      else
        match active_inspector m with
        | Some (Nav.Verification_inspector _) -> (
            match dive_work_json_pane_index m with
            | Some j_idx when m.nav.pane_index = j_idx ->
                if focusable_pane_count m > 1 then
                  pane_prefix ~ko:"JSON 트리" ~en:"JSON Tree"
                else Say.make ~ko:"JSON 트리" ~en:"JSON TREE"
            | Some _ | None ->
                if focusable_pane_count m > 1 then
                  pane_prefix ~ko:"검증 상세" ~en:"Verification"
                else Say.make ~ko:"검증 상세" ~en:"VERIF DIVE")
        | Some (Nav.Tool_inspector name) ->
            if m.nav.pane_index = 1 then
              pane_prefix ~ko:(name ^ " · 시계열") ~en:(name ^ " · Series")
            else pane_prefix ~ko:("도구 · " ^ name) ~en:("Tool · " ^ name)
        | Some (Nav.Skill_inspector ref_s) ->
            Say.make ~ko:("스킬 · " ^ ref_s) ~en:("SKILL · " ^ ref_s)
        | Some (Nav.Exact_run_inspector run_id) ->
            Say.make ~ko:("실행 · " ^ run_id) ~en:("RUN · " ^ run_id)
        | Some (Nav.File_inspector peek) ->
            Say.make ~ko:("파일 · " ^ peek.path) ~en:("FILE · " ^ peek.path)
        | None -> (
            match m.nav.workspace with
            | Nav.Pulse -> (
                match active_pulse_pane m with
                | Pulse_attention -> pane_prefix ~ko:"확인 대기" ~en:"Attention"
                | Pulse_companies -> pane_prefix ~ko:"조직" ~en:"Companies"
                | Pulse_goals -> pane_prefix ~ko:"목표" ~en:"Goals"
                | Pulse_world -> pane_prefix ~ko:"월드 펄스" ~en:"World")
            | Nav.Work -> (
                let zoomed = is_zoomed_active m in
                match m.work.active_tab with
                | Nav.Work_pipeline -> (
                    if zoomed then
                      match dive_work_json_pane_index m with
                      | Some j_idx when m.nav.pane_index = j_idx ->
                          if focusable_pane_count m > 1 then
                            pane_prefix ~ko:"JSON 트리" ~en:"JSON Tree"
                          else Say.make ~ko:"JSON 트리" ~en:"JSON TREE"
                      | Some _ | None ->
                          if focusable_pane_count m > 1 then
                            if m.nav.pane_index = 1 then
                              pane_prefix ~ko:"검증 실행" ~en:"Verifier Runs"
                            else pane_prefix ~ko:"연결 작업" ~en:"Linked Tasks"
                          else
                            Say.make ~ko:"확대 · 목표 상세"
                              ~en:"ZOOM · Goal Detail"
                    else
                      match m.nav.pane_index with
                      | 0 -> pane_prefix ~ko:"목표" ~en:"Goals"
                      | 1 when work_pipeline_has_linked_card m ->
                          pane_prefix ~ko:"검증" ~en:"Verifs"
                      | _ -> pane_prefix ~ko:"목표 상세" ~en:"Detail")
                | Nav.Work_tasks ->
                    if zoomed then (
                      match dive_work_json_pane_index m with
                      | Some j_idx when m.nav.pane_index = j_idx ->
                          if focusable_pane_count m > 1 then
                            pane_prefix ~ko:"JSON 트리" ~en:"JSON Tree"
                          else Say.make ~ko:"JSON 트리" ~en:"JSON TREE"
                      | Some _ | None -> (
                          match Work_store.selected_task m.work with
                          | Some tk when task_dive_has_two_main_panes m tk.id ->
                              if m.nav.pane_index = 1 then
                                pane_prefix ~ko:"검증 증거" ~en:"Verification"
                              else pane_prefix ~ko:"작업 설명" ~en:"Description"
                          | Some _ | None ->
                              if focusable_pane_count m > 1 then
                                pane_prefix ~ko:"작업 상세" ~en:"Task Detail"
                              else
                                Say.make ~ko:"확대 · 작업 상세"
                                  ~en:"ZOOM · Task Detail"))
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"작업 상세" ~en:"Task Detail"
                    else pane_prefix ~ko:"작업 목록" ~en:"Tasks"
                | Nav.Work_schedules ->
                    if zoomed then Say.make ~ko:"확대 · 일정 상세" ~en:"ZOOM · Schedule"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"일정 상세" ~en:"Schedule Detail"
                    else pane_prefix ~ko:"예약 일정" ~en:"Schedules"
                | Nav.Work_inbox ->
                    if zoomed then Say.make ~ko:"확대 · 인스펙터" ~en:"ZOOM · Inspector"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"인스펙터" ~en:"Inspector"
                    else pane_prefix ~ko:"수신함" ~en:"Inbox"
                | Nav.Work_candle_scorecard ->
                    if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"원장 이벤트" ~en:"Ledger Events"
                    else pane_prefix ~ko:"키퍼 잔액" ~en:"Balances"
                | Nav.Work_harness ->
                    if zoomed then Say.make ~ko:"확대 · 하네스 상세" ~en:"ZOOM · Run Detail"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"하네스 상세" ~en:"Run Detail"
                    else pane_prefix ~ko:"하네스 실행" ~en:"Harness")
            | Nav.Knowledge -> (
                let zoomed = is_zoomed_active m in
                match m.knowledge.active_tab with
                | Nav.Knowledge_board ->
                    if zoomed then Say.make ~ko:"확대 · 타래 보기" ~en:"ZOOM · Thread"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"타래 보기" ~en:"Thread"
                    else pane_prefix ~ko:"보드" ~en:"Board"
                | Nav.Knowledge_wiki ->
                    if zoomed then Say.make ~ko:"확대 · 위키 보기" ~en:"ZOOM · Wiki View"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"위키 보기" ~en:"Wiki View"
                    else pane_prefix ~ko:"위키 트리" ~en:"Wiki Tree"
                | Nav.Knowledge_artifacts ->
                    if zoomed then Say.make ~ko:"확대 · 산출물 상세" ~en:"ZOOM · Artifact"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"산출물 상세" ~en:"Artifact"
                    else pane_prefix ~ko:"산출물 목록" ~en:"Artifacts"
                | Nav.Knowledge_memory ->
                    if zoomed then Say.make ~ko:"확대 · 기억 탐색" ~en:"ZOOM · Explorer"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"기억 탐색" ~en:"Explorer"
                    else pane_prefix ~ko:"기억 범위" ~en:"Memory Scope")
            | Nav.Keepers ->
                if is_personal_keepers_mode m then
                  if m.nav.pane_index = 1 then
                    pane_prefix ~ko:"개인 대화" ~en:"Conversation"
                  else pane_prefix ~ko:"개인 키퍼" ~en:"Personal Keepers"
                else
                let board_recovery_active =
                  Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_work_sandbox
                  &&
                  match selected_keeper_name m with
                  | Some name ->
                      Board_recovery.shown ~keeper:name
                        m.knowledge.board_recovery
                  | None -> false
                in
                let active_trace_section =
                  match selected_keeper_name m with
                  | Some name ->
                      Some
                        (Keeper_context_store.get_keeper ~keeper:name
                           m.keeper_context)
                          .trace_section
                  | None -> None
                in
                let prompt_blocks_shown =
                  match selected_keeper_name m with
                  | Some name -> (
                      match
                        (Keeper_context_store.get_keeper ~keeper:name
                           m.keeper_context)
                          .subtab
                      with
                      | Keeper_context_store.Ctx_prompt_blocks -> true
                      | Keeper_context_store.Ctx_composition
                      | Keeper_context_store.Ctx_flow
                      | Keeper_context_store.Ctx_exact_input
                      | Keeper_context_store.Ctx_input_map
                      | Keeper_context_store.Ctx_response ->
                          false)
                  | None -> false
                in
                if is_zoomed_active m then
                  if board_recovery_active then
                    Say.make ~ko:"확대 · 격리 복구" ~en:"ZOOM · Quarantine"
                  else if keeper_preview_has_inner_split m then
                    match (m.fleet.keeper_dive_tab, active_trace_section) with
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_tool_calls ->
                        if m.nav.pane_index = 1 then
                          pane_prefix ~ko:"확대 · 상세" ~en:"ZOOM · Detail"
                        else pane_prefix ~ko:"확대 · 호출" ~en:"ZOOM · Calls"
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_context ->
                        if prompt_blocks_shown then
                          if m.nav.pane_index = 1 then
                            pane_prefix ~ko:"확대 · 블록 본문" ~en:"ZOOM · Block Text"
                          else pane_prefix ~ko:"확대 · 블록" ~en:"ZOOM · Blocks"
                        else if m.nav.pane_index = 1 then
                          pane_prefix ~ko:"확대 · 원문" ~en:"ZOOM · Prompt"
                        else pane_prefix ~ko:"확대 · 섹션" ~en:"ZOOM · Sections"
                    | ( Nav.Keeper_trace
                      , ( Some
                            ( Keeper_context_store.Trace_metrics_logs
                            | Keeper_context_store.Trace_runtime )
                        | None ) )
                    | ( ( Nav.Keeper_chat
                        | Nav.Keeper_memory
                        | Nav.Keeper_work_sandbox
                        | Nav.Keeper_config
                        | Nav.Keeper_identity )
                      , (Some _ | None) ) ->
                        let tab_lbl = Nav.keeper_tab_label m.fleet.keeper_dive_tab in
                        Say.make
                          ~ko:("확대 · " ^ Say.resolve Say.Lang_ko tab_lbl)
                          ~en:("ZOOM · " ^ Say.resolve Say.Lang_en tab_lbl)
                  else
                    let tab_lbl = Nav.keeper_tab_label m.fleet.keeper_dive_tab in
                    Say.make
                      ~ko:("확대 · " ^ Say.resolve Say.Lang_ko tab_lbl)
                      ~en:("ZOOM · " ^ Say.resolve Say.Lang_en tab_lbl)
                else if m.nav.pane_index = 2 && keeper_preview_has_inner_split m
                then
                  match (m.fleet.keeper_dive_tab, active_trace_section) with
                  | Nav.Keeper_trace, Some Keeper_context_store.Trace_tool_calls ->
                      pane_prefix ~ko:"도구 상세" ~en:"Call Detail"
                  | Nav.Keeper_trace, Some Keeper_context_store.Trace_context ->
                      if prompt_blocks_shown then
                        pane_prefix ~ko:"블록 본문" ~en:"Block Text"
                      else pane_prefix ~ko:"원문 상세" ~en:"Prompt Detail"
                  | ( Nav.Keeper_trace
                    , ( Some
                          ( Keeper_context_store.Trace_metrics_logs
                          | Keeper_context_store.Trace_runtime )
                      | None ) )
                  | ( ( Nav.Keeper_chat
                      | Nav.Keeper_memory
                      | Nav.Keeper_work_sandbox
                      | Nav.Keeper_config
                      | Nav.Keeper_identity )
                    , (Some _ | None) ) ->
                      pane_prefix ~ko:"키퍼 프리뷰" ~en:"Preview"
                else if m.nav.pane_index = 1 then
                  if board_recovery_active then
                    pane_prefix ~ko:"격리 복구" ~en:"Quarantine"
                  else if keeper_preview_has_inner_split m then
                    match (m.fleet.keeper_dive_tab, active_trace_section) with
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_tool_calls ->
                        pane_prefix ~ko:"도구 호출" ~en:"Tool Calls"
                    | Nav.Keeper_trace, Some Keeper_context_store.Trace_context ->
                        if prompt_blocks_shown then
                          pane_prefix ~ko:"프롬프트 블록" ~en:"Prompt Blocks"
                        else pane_prefix ~ko:"컨텍스트 파트" ~en:"Prompt Parts"
                    | ( Nav.Keeper_trace
                      , ( Some
                            ( Keeper_context_store.Trace_metrics_logs
                            | Keeper_context_store.Trace_runtime )
                        | None ) )
                    | ( ( Nav.Keeper_chat
                        | Nav.Keeper_memory
                        | Nav.Keeper_work_sandbox
                        | Nav.Keeper_config
                        | Nav.Keeper_identity )
                      , (Some _ | None) ) ->
                        pane_prefix ~ko:"키퍼 프리뷰" ~en:"Preview"
                  else pane_prefix ~ko:"키퍼 프리뷰" ~en:"Preview"
                else pane_prefix ~ko:"키퍼 목록" ~en:"Fleet"
            | Nav.Runtime -> (
                let zoomed = is_zoomed_active m in
                match m.runtime.active_tab with
                | Nav.Runtime_quotas_credits ->
                    if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"크레딧" ~en:"Credits"
                    else pane_prefix ~ko:"할당량" ~en:"Quotas"
                | Nav.Runtime_efficiency_spend ->
                    Say.make ~ko:"효율 · 지출" ~en:"Efficiency"
                | Nav.Runtime_failover_lanes ->
                    if zoomed then Say.make ~ko:"확대 · 레인 상세" ~en:"ZOOM · Lane Health"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"레인 상세" ~en:"Lane Health"
                    else pane_prefix ~ko:"페일오버" ~en:"Lanes"
                | Nav.Runtime_fusion ->
                    if zoomed then Say.make ~ko:"확대 · 퓨전 상세" ~en:"ZOOM · Fusion Detail"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"퓨전 상세" ~en:"Fusion Detail"
                    else pane_prefix ~ko:"퓨전 실행" ~en:"Fusion"
                | Nav.Runtime_tools_usage ->
                    if zoomed then Say.make ~ko:"확대 · 도구 상세" ~en:"ZOOM · Tool Detail"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"도구 상세" ~en:"Tool Detail"
                    else pane_prefix ~ko:"도구·사용량" ~en:"Tools"
                | Nav.Runtime_connectors ->
                    if m.nav.pane_index = 2 then
                      pane_prefix ~ko:"MCP·브라우저" ~en:"MCP & Browser"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"바인딩" ~en:"Bindings"
                    else pane_prefix ~ko:"커넥터" ~en:"Connectors"
                | Nav.Runtime_addons_browser ->
                    if m.runtime.addon_catalog_mode then
                      if zoomed then
                        Say.make ~ko:"확대 · 패키지 미리보기" ~en:"ZOOM · Pkg Preview"
                      else if m.nav.pane_index = 1 then
                        pane_prefix ~ko:"패키지 미리보기" ~en:"Pkg Preview"
                      else pane_prefix ~ko:"애드온 카탈로그" ~en:"Addon Catalog"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"브라우저·탭" ~en:"Browser"
                    else pane_prefix ~ko:"애드온 레인" ~en:"Addons")
            | Nav.Infra -> (
                let zoomed = is_zoomed_active m in
                match m.infra.active_tab with
                | Nav.Infra_sandboxes ->
                    if zoomed then Say.make ~ko:"확대 · 샌드박스 상세" ~en:"ZOOM · Inspector"
                    else if m.nav.pane_index = 1 then
                      pane_prefix ~ko:"샌드박스 상세" ~en:"Inspector"
                    else pane_prefix ~ko:"샌드박스" ~en:"Sandboxes"
                | Nav.Infra_repos_changes -> (
                    if zoomed then Say.make ~ko:"확대 · 변경 미리보기" ~en:"ZOOM · Diff"
                    else
                    match m.nav.pane_index with
                    | 0 -> pane_prefix ~ko:"저장소" ~en:"Repos"
                    | 1 when Infra_store.repo_changes m.infra <> [] ->
                        pane_prefix ~ko:"파일 변경" ~en:"Changes"
                    | _ -> pane_prefix ~ko:"Diff" ~en:"Diff")
                | Nav.Infra_activity_logs -> (
                    if zoomed then Say.make ~ko:"확대 · 로그 상세" ~en:"ZOOM · Detail"
                    else
                    match m.nav.pane_index with
                    | 1 -> pane_prefix ~ko:"로그 상세" ~en:"Detail"
                    | 2 -> pane_prefix ~ko:"실행 중" ~en:"Acting"
                    | _ -> pane_prefix ~ko:"활동·로그" ~en:"Logs")
                | Nav.Infra_code ->
                    if zoomed then
                      let mode_lbl =
                        Infra_store.code_right_mode_label m.infra.code.right_mode
                      in
                      Say.make
                        ~ko:("확대 · " ^ Say.resolve Say.Lang_ko mode_lbl)
                        ~en:("ZOOM · " ^ Say.resolve Say.Lang_en mode_lbl)
                    else if m.nav.pane_index = 1 then
                      let mode_lbl =
                        Infra_store.code_right_mode_label m.infra.code.right_mode
                      in
                      pane_prefix
                        ~ko:(Say.resolve Say.Lang_ko mode_lbl)
                        ~en:(Say.resolve Say.Lang_en mode_lbl)
                    else pane_prefix ~ko:"파일 트리" ~en:"Files")))

let is_board_detail_active m =
  Option.is_none m.nav.overlay
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
  && (m.nav.pane_index >= 1 || (is_zoomed_active m))

let is_wiki_detail_active m =
  Option.is_none m.nav.overlay
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_wiki
  && (m.nav.pane_index >= 1 || is_zoomed_active m)

let is_artifact_doc_search_active m =
  Option.is_none m.nav.overlay
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_artifacts
  && (m.nav.pane_index >= 1 || (is_zoomed_active m))

let is_keeper_config_active m =
  (not (is_personal_keepers_mode m))
  && Option.is_none m.nav.overlay
  &&
  match active_inspector m with
  | Some _ -> false
  | None ->
      Nav.equal_workspace m.nav.workspace Nav.Keepers
      && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_config
      && (m.nav.pane_index = 1 || (is_zoomed_active m))

let is_text_capture_active m =
  if m.nav.filter_focused || Drafts.is_focused m.drafts then true
  else
    match m.nav.overlay with
    | Some Nav.Palette | Some (Nav.Inline_action _) -> true
    | Some Nav.Ask_answer -> (
        match m.ask_modal with
        | Some modal -> modal.editing_free_text
        | None -> false)
    | Some (Nav.Settings _) -> Config_store.is_editing_field m.config
    | Some Nav.Account -> m.account.token_editor.active
    | Some (Nav.System_gate Nav.Auth_gate) -> m.account.token_editor.active
    | Some
        ( Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate
            (Nav.Server_offline | Nav.Micro_viewport | Nav.Media_viewer) ) ->
        false
    | None ->
        (is_keeper_config_active m && Config_store.is_editing_field m.config)
        || personal_memory_confirming m

(* A text field takes typed keys now. A form that was submitted and waits for
   its reply is open and takes none, and neither does an [Inline_action]
   overlay whose modal is gone. Closing those loses no text. *)
let is_typing_text m =
  is_text_capture_active m
  &&
  match m.nav.overlay with
  | Some (Nav.Inline_action _) -> (
      match m.inline_modal with
      | Some (modal : inline_modal_state) -> not modal.submitting
      | None -> false)
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | Some (modal : ask_modal) -> not modal.submitting
      | None -> false)
  | Some
      ( Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Help
      | Nav.System_gate _ )
  | None ->
      true

let is_keeper_lifecycle_surface m =
  (not (is_personal_keepers_mode m))
  && Option.is_none m.nav.overlay
  && (not (is_too_small_viewport m.viewport))
  && (not (equal_breakpoint m.breakpoint Micro))
  && (not (is_text_capture_active m))
  && (not (sidebar_has_focus m))
  &&
  match active_inspector m with
  | Some _ -> false
  | None -> Nav.equal_workspace m.nav.workspace Nav.Keepers

let memory_prompt_captures ~keeper m =
  (Keeper_context_store.get_keeper ~keeper m.keeper_context).prompt_captures

let is_memory_explorer_surface m =
  Option.is_none m.nav.overlay
  &&
  match active_inspector m with
  | Some _ -> false
  | None ->
      (Nav.equal_workspace m.nav.workspace Nav.Knowledge
      && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory)
      || ((not (is_personal_keepers_mode m))
         && Nav.equal_workspace m.nav.workspace Nav.Keepers
         && (m.nav.pane_index >= 1 || is_zoomed_active m)
         && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory)

let is_memory_diff_pin_surface m =
  is_memory_explorer_surface m
  &&
  match active_inspector m with
  | Some _ -> false
  | None ->
      if Nav.equal_workspace m.nav.workspace Nav.Knowledge then
        Knowledge_store.equal_memory_subview m.knowledge.memory_subview
          Knowledge_store.Mem_diff_flow
      else
        Knowledge_store.equal_keeper_memory_subview
          m.knowledge.keeper_memory_subview Knowledge_store.Kmem_diff_flow

let is_artifact_dive_search_active m =
  is_artifact_doc_search_active m
  && (not (Drafts.is_focused m.drafts))
  && (not m.nav.filter_focused)
  && (not (sidebar_has_focus m))
  && not (String.equal (String.trim m.knowledge.artifact_search_query) "")

let inline_modal_for kind =
  let fields =
    match kind with
    | Nav.Btw_query ->
        [
          {
            key = "prompt";
            label = Say.make ~ko:"임시 질문 (/btw)" ~en:"Side query (/btw)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Gate_reject _ ->
        [
          {
            key = "reason";
            label = Say.make ~ko:"거절 사유" ~en:"Rejection reason";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Verification_reject _ ->
        [
          {
            key = "reason";
            label = Say.make ~ko:"검증 거절 사유" ~en:"Verification rejection reason";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "notes";
            label = Say.make ~ko:"추가 메모" ~en:"Notes";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Harness_overrule _ ->
        [
          {
            key = "verdict";
            label = Say.make ~ko:"판정 (approve/reject)" ~en:"Verdict (approve/reject)";
            value = "approve";
            required = true;
            secret = false;
          };
          {
            key = "reason";
            label = Say.make ~ko:"판정 재정의 사유" ~en:"Overrule reason";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Task_cancel _ ->
        [
          {
            key = "reason";
            label = Say.make ~ko:"취소 사유" ~en:"Cancellation reason";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Goal_drop _ ->
        [
          {
            key = "note";
            label = Say.make ~ko:"목표 중단(Drop) 사유" ~en:"Goal drop reason";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Schedule_form ->
        [
          {
            key = "keeper";
            label = Say.make ~ko:"대상 키퍼" ~en:"Target keeper";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "recurrence";
            label =
              Say.make ~ko:"반복 (once 또는 every 1h)"
                ~en:"Repeat (once or every 1h)";
            value = "every 1h";
            required = true;
            secret = false;
          };
          {
            key = "first_run_in";
            label =
              Say.make ~ko:"첫 실행까지 (예: 10m)" ~en:"First run in (e.g. 10m)";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "prompt";
            label = Say.make ~ko:"실행 지시" ~en:"Prompt";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Connector_form ->
        [
          {
            key = "connector";
            label = Say.make ~ko:"커넥터 이름" ~en:"Connector";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "kind";
            label =
              Say.make ~ko:"대상 종류 (서버 전체는 Discord)"
                ~en:"Target kind (servers on Discord)";
            value = "channel";
            required = false;
            secret = false;
          };
          {
            key = "channel";
            label = Say.make ~ko:"채널/서버 ID" ~en:"Channel or server ID";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "keeper";
            label = Say.make ~ko:"연결할 키퍼" ~en:"Keeper to bind";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "trigger";
            label =
              Say.make ~ko:"트리거 (Discord, 비우면 커넥터 정책)"
                ~en:"Trigger (Discord, blank follows the connector)";
            value = "";
            required = false;
            secret = false;
          };
          {
            key = "unmentioned";
            label =
              Say.make ~ko:"안 부른 글 (Discord, passive·wake·ignore, 비우면 passive)"
                ~en:"Unmentioned messages (Discord: passive, wake or ignore; blank is passive)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Repo_add_form ->
        [
          {
            key = "url";
            label = Say.make ~ko:"저장소 URL" ~en:"Repository URL";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "branch";
            label = Say.make ~ko:"기본 브랜치" ~en:"Default branch";
            value = "main";
            required = false;
            secret = false;
          };
        ]
    | Nav.Board_new_post ->
        [
          {
            key = "title";
            label = Say.make ~ko:"제목" ~en:"Title";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "body";
            label = Say.make ~ko:"내용" ~en:"Body";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "hearth";
            label = Say.make ~ko:"서브보드 (선택)" ~en:"Sub-board (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Board_goal_proposal ->
        [
          {
            key = "proposal_title";
            label = Say.make ~ko:"제안 제목" ~en:"Proposal title";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "proposal_measure";
            label = Say.make ~ko:"검증 기준 (Measure)" ~en:"Measure";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "proposal_procedure";
            label = Say.make ~ko:"절차 (선택)" ~en:"Procedure (optional)";
            value = "";
            required = false;
            secret = false;
          };
          {
            key = "proposal_priority";
            label = Say.make ~ko:"우선순위 (1-5)" ~en:"Priority (1-5)";
            value = "2";
            required = false;
            secret = false;
          };
        ]
    | Nav.Goal_confirmation_proof
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Fusion_launch_form
    | Nav.Runtime_assign_form
    | Nav.Setup_account_key_form
    | Nav.Setup_login_start_form ->
        []
    | Nav.Ma_provider_login_form ->
        [
          {
            key = "ma_login_integration";
            label =
              Say.make ~ko:"연동 ID (claude | codex)"
                ~en:"Integration ID (claude | codex)";
            value = "claude";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_provider_key_add_form ->
        [
          {
            key = "ma_key_integration";
            label = Say.make ~ko:"연동 ID" ~en:"Integration ID";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "ma_key_secret";
            label = Say.make ~ko:"API 키" ~en:"API key";
            value = "";
            required = true;
            secret = true;
          };
        ]
    | Nav.Ma_provider_key_replace_form _ ->
        [
          {
            key = "ma_key_secret";
            label = Say.make ~ko:"새 API 키" ~en:"New API key";
            value = "";
            required = true;
            secret = true;
          };
        ]
    | Nav.Ma_provider_key_remove_confirm _ ->
        [
          {
            key = "confirm_provider_account_id";
            label =
              Say.make ~ko:"확인: provider_account_id 입력"
                ~en:"Confirm: type provider_account_id";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_provider_verify_form _ ->
        [
          {
            key = "ma_verify_model";
            label = Say.make ~ko:"검증할 모델" ~en:"Model to verify";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_keeper_create_form ->
        [
          {
            key = "ma_keeper_id";
            label = Say.make ~ko:"개인 키퍼 ID" ~en:"Personal keeper ID";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_keeper_assign_form _ ->
        [
          {
            key = "ma_runtime_id";
            label = Say.make ~ko:"본인 런타임 ID" ~en:"Owned runtime ID";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Ma_keeper_turn_form _ ->
        [
          {
            key = "ma_turn_message";
            label = Say.make ~ko:"메시지 (최대 4096바이트)" ~en:"Message (max 4096 bytes)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Board_comment _ ->
        [
          {
            key = "content";
            label = Say.make ~ko:"댓글 내용" ~en:"Comment";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Github_token_form _ ->
        [
          {
            key = "token";
            label = Say.make ~ko:"GitHub PAT" ~en:"GitHub PAT";
            value = "";
            required = true;
            secret = true;
          };
          {
            key = "hostname";
            label = Say.make ~ko:"호스트명" ~en:"Hostname";
            value = "github.com";
            required = false;
            secret = false;
          };
        ]
    | Nav.Code_finder_form ->
        [
          {
            key = "query";
            label = Say.make ~ko:"파일 경로" ~en:"File path";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Code_search_form ->
        [
          {
            key = "query";
            label = Say.make ~ko:"코드 검색어" ~en:"Search query";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Runtime_lane_create ->
        [
          {
            key = "lane_id";
            label = Say.make ~ko:"레인 ID" ~en:"Lane ID";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "lane_kind";
            label =
              Say.make ~ko:"종류 (failover|exact_output)"
                ~en:"Kind (failover|exact_output)";
            value = "failover";
            required = true;
            secret = false;
          };
          {
            key = "lane_candidates";
            label =
              Say.make ~ko:"후보 런타임 ID (쉼표/줄바꿈)"
                ~en:"Candidate runtime IDs (comma/line)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Runtime_lane_edit _ ->
        [
          {
            key = "lane_candidates";
            label =
              Say.make ~ko:"후보 런타임 ID 순서 (쉼표/줄바꿈)"
                ~en:"Candidate runtime IDs order (comma/line)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Runtime_lane_delete { lane_id; _ } ->
        [
          {
            key = "confirm_lane_id";
            label =
              Say.make
                ~ko:(Printf.sprintf "삭제 확인 ('%s' 입력)" lane_id)
                ~en:(Printf.sprintf "Confirm delete (type '%s')" lane_id);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Task_create_form ->
        [
          {
            key = "task_title";
            label = Say.make ~ko:"작업 제목" ~en:"Task title";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "task_priority";
            label = Say.make ~ko:"우선순위 (1-5)" ~en:"Priority (1-5)";
            value = "3";
            required = false;
            secret = false;
          };
          {
            key = "task_goal_id";
            label = Say.make ~ko:"연결 목표 ID (선택)" ~en:"Goal ID (optional)";
            value = "";
            required = false;
            secret = false;
          };
          {
            key = "task_description";
            label = Say.make ~ko:"설명 (선택)" ~en:"Description (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Task_transition_form _ ->
        [
          {
            key = "task_action";
            label =
              Say.make ~ko:"전환 액션" ~en:"Transition action";
            value = "claim";
            required = true;
            secret = false;
          };
          {
            key = "task_notes";
            label = Say.make ~ko:"메모 (선택)" ~en:"Notes (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Task_link_goal _ ->
        [
          {
            key = "link_goal_id";
            label = Say.make ~ko:"연결할 목표 ID" ~en:"Target Goal ID";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Goal_upsert_form id_opt ->
        let is_edit = Option.is_some id_opt in
        [
          {
            key = "goal_title";
            label = Say.make ~ko:"목표 제목" ~en:"Goal title";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "goal_measure_kind";
            label =
              (if is_edit then
                 Say.make ~ko:"측정 형식 변경 (비워두면 유지)"
                   ~en:"Replace measure kind (blank keeps stored)"
               else Say.make ~ko:"측정 형식" ~en:"Measure kind");
            value = (if is_edit then "" else "done_when");
            required = not is_edit;
            secret = false;
          };
          {
            key = "goal_measure_spec";
            label =
              (if is_edit then
                 Say.make ~ko:"성공 기준 변경 (비워두면 유지)"
                   ~en:"Replace measure (blank keeps stored)"
               else Say.make ~ko:"성공 기준 (Measure)" ~en:"Success measure");
            value = "";
            required = not is_edit;
            secret = false;
          };
          {
            key = "goal_procedure";
            label = Say.make ~ko:"검증 절차 (Procedure)" ~en:"Procedure (required)";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "goal_priority";
            label = Say.make ~ko:"우선순위 (1-5)" ~en:"Priority (1-5)";
            value = "2";
            required = false;
            secret = false;
          };
          {
            key = "goal_due_date";
            label = Say.make ~ko:"마감일 (선택)" ~en:"Due date (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Board_delete_post { post_id; _ } ->
        [
          {
            key = "confirm_post_delete";
            label =
              Say.make
                ~ko:(Printf.sprintf "삭제 확인 ('delete' 또는 '%s')" post_id)
                ~en:(Printf.sprintf "Confirm delete ('delete' or '%s')" post_id);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Keeper_lifecycle_form { keeper } ->
        [
          {
            key = "lifecycle_action";
            label =
              Say.make ~ko:"라이프사이클 액션" ~en:"Lifecycle action";
            value = "pause";
            required = true;
            secret = false;
          };
          {
            key = "confirm_keeper";
            label =
              Say.make
                ~ko:(Printf.sprintf "파괴적 작업 확인 (shutdown/reset 시 '%s')" keeper)
                ~en:(Printf.sprintf "Confirm destructive ('%s' for shutdown/reset)" keeper);
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Keeper_purge_confirm { keeper } ->
        [
          {
            key = "confirm_purge_keeper";
            label =
              Say.make
                ~ko:(Printf.sprintf "영구 삭제 확인 ('%s' 입력)" keeper)
                ~en:(Printf.sprintf "Confirm purge (type '%s')" keeper);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_attach_form ->
        [
          {
            key = "addon_manifest_path";
            label = Say.make ~ko:"매니페스트 경로" ~en:"Manifest path";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "addon_run_id";
            label = Say.make ~ko:"실행 ID (run_id)" ~en:"Run ID";
            value = "tui-run";
            required = true;
            secret = false;
          };
          {
            key = "addon_binding_json";
            label = Say.make ~ko:"바인딩 JSON 객체" ~en:"Binding JSON object";
            value = "{}";
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_detach_confirm { instance_id; _ } ->
        [
          {
            key = "confirm_addon_detach";
            label =
              Say.make
                ~ko:(Printf.sprintf "분리 확인: %s 입력" instance_id)
                ~en:(Printf.sprintf "Confirm detach: type %s" instance_id);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_invoke_action { action_names; _ } ->
        let first_action =
          match action_names with a :: _ -> a | [] -> ""
        in
        [
          {
            key = "addon_action_name";
            label =
              Say.make ~ko:"애드온 액션 이름 (비워두면 JSON 그대로 전송)"
                ~en:"Addon action name (blank sends raw JSON)";
            value = first_action;
            required = false;
            secret = false;
          };
          {
            key = "addon_action_payload";
            label =
              Say.make ~ko:"액션 JSON 인자 객체" ~en:"Action payload JSON object";
            value = "{}";
            required = true;
            secret = false;
          };
        ]
    | Nav.Setup_login_input_form _ ->
        [
          {
            key = "setup_login_input";
            label =
              Say.make ~ko:"인증 코드 / CLI 입력 (빈 값=Enter)"
                ~en:"Auth code / CLI input (blank=Enter)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Keeper_control_confirm { keeper; action } -> (
        let base_confirm =
          {
            key = "confirm";
            label =
              Say.make
                ~ko:(Printf.sprintf "확인: 키퍼 이름(%s)을 정확히 입력" keeper)
                ~en:(Printf.sprintf "Confirm: type keeper name (%s)" keeper);
            value = "";
            required = true;
            secret = false;
          }
        in
        match action with
        | Nav.Keeper_act_delete_history ->
            [
              {
                key = "snapshot_ids";
                label =
                  Say.make ~ko:"삭제할 스냅샷 ID (쉼표 구분)"
                    ~en:"Snapshot IDs to delete (comma-separated)";
                value = "";
                required = true;
                secret = false;
              };
              base_confirm;
            ]
        | Nav.Keeper_act_shutdown
        | Nav.Keeper_act_reset
        | Nav.Keeper_act_apply_purge ->
            [ base_confirm ])
    | Nav.Keeper_clear_form keeper ->
        [
          {
            key = "reason";
            label =
              Say.make ~ko:"초기화 사유 (감사 기록 필수)"
                ~en:"Clear reason (required for audit trail)";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "preserve_system_prompt";
            label =
              Say.make ~ko:"시스템 프롬프트 유지 (true/false)"
                ~en:"Preserve system prompt (true/false)";
            value = "true";
            required = true;
            secret = false;
          };
          {
            key = "confirm";
            label =
              Say.make
                ~ko:(Printf.sprintf "확인: 키퍼 이름(%s)을 정확히 입력" keeper)
                ~en:(Printf.sprintf "Confirm: type keeper name (%s)" keeper);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Discord_reply_form _ ->
        [ { key = Discord_reply_store.field_key Discord_reply_store.Content;
            label = Say.make ~ko:"Discord 답장" ~en:"Discord reply";
            value = ""; required = false; secret = false };
          { key = Discord_reply_store.field_key Discord_reply_store.Delivery;
            label = Say.make ~ko:"첨부 보내기 (←→)" ~en:"Send attachments as (←→)";
            value = Discord_reply_store.delivery_value Wire_discord_reply.As_files;
            required = false; secret = false } ]
    | Nav.Keeper_operator_note_form _ ->
        [
          {
            key = "text";
            label =
              Say.make ~ko:"다음 턴 운영자 노트 (최대 4KB)"
                ~en:"Next-turn operator note (max 4KB)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Tool_execute_form { tool_name; args_json } ->
        let name_fields =
          match tool_name with
          | Some _ -> []
          | None ->
              [
                {
                  key = "tool_name";
                  label = Say.make ~ko:"MCP 도구 이름" ~en:"MCP Tool Name";
                  value = "masc_status";
                  required = true;
                  secret = false;
                };
              ]
        in
        name_fields @ [
          {
            key = "args_json";
            label =
              Say.make ~ko:"인자 JSON (선택)" ~en:"Arguments JSON (optional)";
            value = args_json;
            required = false;
            secret = false;
          };
        ]
    | Nav.Skill_create_form ->
        [
          {
            key = "source_id";
            label = Say.make ~ko:"소스 ID (쓰기 가능 소스)" ~en:"Source ID (writable source)";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "package_id";
            label = Say.make ~ko:"패키지 ID (디렉토리명)" ~en:"Package ID (directory slug)";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "kind";
            label = Say.make ~ko:"종류 (instruction)" ~en:"Kind (instruction)";
            value = "instruction";
            required = true;
            secret = false;
          };
          {
            key = "source_text";
            label = Say.make ~ko:"SKILL.md 본문" ~en:"SKILL.md source";
            value = "---\nname: new-skill\ndescription: Skill summary\n---\n# Instructions\n";
            required = true;
            secret = false;
          };
        ]
    | Nav.Skill_edit_form _ ->
        [
          {
            key = "source_text";
            label = Say.make ~ko:"SKILL.md 본문" ~en:"SKILL.md source";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Skill_delete_confirm { reference } ->
        [
          {
            key = "confirm";
            label =
              Say.make
                ~ko:(Printf.sprintf "삭제 확인: DELETE 입력 (%s)" reference)
                ~en:(Printf.sprintf "Type DELETE to confirm (%s)" reference);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Prompt_override_form _ ->
        [
          {
            key = "value";
            label = Say.make ~ko:"프롬프트 본문" ~en:"Prompt text";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Preset_create_form ->
        [
          {
            key = "name";
            label = Say.make ~ko:"프리셋 이름 ([A-Za-z0-9._-]+)" ~en:"Preset Name ([A-Za-z0-9._-]+)";
            value = "";
            required = true;
            secret = false;
          };
          {
            key = "description";
            label = Say.make ~ko:"설명 (선택)" ~en:"Description (optional)";
            value = "";
            required = false;
            secret = false;
          };
        ]
    | Nav.Runtime_param_set_form { param_key } ->
        [
          {
            key = "value";
            label =
              Say.make
                ~ko:(Printf.sprintf "파라미터 값 JSON/문자열 (%s)" param_key)
                ~en:(Printf.sprintf "Parameter JSON or scalar value (%s)" param_key);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Default_route_edit ->
        [
          {
            key = "runtime_ids";
            label = Say.make ~ko:"기본 런타임 ID (하나)" ~en:"Default runtime ID (one)";
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Lane_rename_form { lane } ->
        [
          {
            key = "to_lane";
            label =
              Say.make
                ~ko:(Printf.sprintf "새 레인 이름 (현재: %s)" lane)
                ~en:(Printf.sprintf "New lane name (current: %s)" lane);
            value = "";
            required = true;
            secret = false;
          };
        ]
    | Nav.Addon_decl_form { file_name; mode; _ } -> (
        match mode with
        | `Create ->
            [
              {
                key = "file_name";
                label =
                  Say.make ~ko:"선언 파일명 (*.toml · create)"
                    ~en:"Declaration filename (*.toml · create)";
                value = file_name;
                required = true;
                secret = false;
              };
              {
                key = "source_text";
                label = Say.make ~ko:"TOML 본문" ~en:"TOML source";
                value = "";
                required = true;
                secret = false;
              };
            ]
        | `Save ->
            [
              {
                key = "source_text";
                label = Say.make ~ko:"TOML 본문" ~en:"TOML source";
                value = "";
                required = true;
                secret = false;
              };
            ])
    | Nav.Addon_act_form { instance_id; _ } ->
        [
          {
            key = "action";
            label =
              Say.make
                ~ko:(Printf.sprintf "애드온 액션 JSON 객체 (%s)" instance_id)
                ~en:(Printf.sprintf "Addon action JSON object (%s)" instance_id);
            value = "{}";
            required = true;
            secret = false;
          };
        ]
    | Nav.Browser_interact_form { tab_id; _ } ->
        [
          {
            key = "action";
            label =
              Say.make
                ~ko:(Printf.sprintf "동작 (click|fill|scroll|hover|double_click · #%d)" tab_id)
                ~en:(Printf.sprintf "Action (click|fill|scroll|hover|double_click · #%d)" tab_id);
            value = "click";
            required = true;
            secret = false;
          };
          {
            key = "selector";
            label = Say.make ~ko:"CSS 선택자 (selector)" ~en:"CSS selector";
            value = "";
            required = false;
            secret = false;
          };
          {
            key = "text";
            label = Say.make ~ko:"입력 텍스트 (fill 용)" ~en:"Text (for fill)";
            value = "";
            required = false;
            secret = false;
          };
          {
            key = "y";
            label = Say.make ~ko:"스크롤 Y px (scroll 용)" ~en:"Scroll delta Y px (for scroll)";
            value = "";
            required = false;
            secret = false;
          };
        ]
  in
  let active_field =
    match kind with
    | Nav.Harness_overrule _ -> 1
    | Nav.Btw_query
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Task_cancel _
    | Nav.Goal_drop _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Goal_confirmation_proof
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Fusion_launch_form
    | Nav.Runtime_assign_form
    | Nav.Setup_account_key_form
    | Nav.Setup_login_start_form
    | Nav.Ma_provider_login_form
    | Nav.Ma_provider_key_add_form
    | Nav.Ma_provider_key_replace_form _
    | Nav.Ma_provider_key_remove_confirm _
    | Nav.Ma_provider_verify_form _
    | Nav.Ma_keeper_create_form
    | Nav.Ma_keeper_assign_form _
    | Nav.Ma_keeper_turn_form _
    | Nav.Board_comment _
    | Nav.Github_token_form _
    | Nav.Code_finder_form
    | Nav.Code_search_form
    | Nav.Keeper_control_confirm _
    | Nav.Keeper_clear_form _
    | Nav.Keeper_operator_note_form _
    | Nav.Discord_reply_form _
    | Nav.Tool_execute_form _
    | Nav.Skill_create_form
    | Nav.Skill_edit_form _
    | Nav.Skill_delete_confirm _
    | Nav.Prompt_override_form _
    | Nav.Preset_create_form
    | Nav.Runtime_param_set_form _
    | Nav.Default_route_edit
    | Nav.Lane_rename_form _
    | Nav.Addon_decl_form _
    | Nav.Addon_act_form _
    | Nav.Browser_interact_form _
    | Nav.Runtime_lane_create
    | Nav.Runtime_lane_edit _
    | Nav.Runtime_lane_delete _
    | Nav.Task_create_form
    | Nav.Task_transition_form _
    | Nav.Task_link_goal _
    | Nav.Goal_upsert_form _
    | Nav.Board_delete_post _
    | Nav.Keeper_lifecycle_form _
    | Nav.Keeper_purge_confirm _
    | Nav.Addon_attach_form
    | Nav.Addon_detach_confirm _
    | Nav.Addon_invoke_action _
    | Nav.Setup_login_input_form _ ->
        0
  in
  {
    kind;
    fields;
    active_field;
    submitting = false;
    submission_id = 0;
    board_attachments = Drafts.empty_board_attachments;
    setup_key_scope_id = None;
    note_prefill_id = None;
    error = None;
  }

let modal_field_raw_value ~key modal =
  match
    List.find_opt (fun (f : modal_form_field) -> String.equal f.key key) modal.fields
  with
  | Some f -> f.value
  | None -> ""

let modal_active_field_value modal =
  match List.nth_opt modal.fields modal.active_field with
  | Some f -> f.value
  | None -> ""

let modal_field_multiline (field : modal_form_field) =
  not field.secret
  &&
  match field.key with
  | "prompt" | "reason" | "notes" | "note" | "body" | "content" | "text"
  | "task_description" | "task_notes" | "goal_procedure" | "proposal_procedure"
  | "wiki_summary" | "wiki_body" | "wiki_note"
  | "description" | "source_text" | "value" | "args_json" | "addon_binding_json"
  | "goal_measure_spec"
  | "ma_turn_message"
  | "addon_action_payload" -> true
  | key -> (
      match Discord_reply_store.field_of_key key with
      | Some Discord_reply_store.Content -> true
      | Some Discord_reply_store.Delivery | None -> false)

let modal_field_help ~key =
  match key with
  | "memory_act" ->
      Some
        (Say.make
           ~ko:"허용: resume | adopt | restart_reading | skip_item | skip_line"
           ~en:"Allowed: resume | adopt | restart_reading | skip_item | skip_line")
  | "memory_arg" ->
      Some
        (Say.make
           ~ko:"선택 인자: observed / turn_log:line / offset"
           ~en:"Optional arg: observed / turn_log:line / offset")
  | "fusion_topology" ->
      Some
        (Say.make
           ~ko:"선택: simple | refine | conditional | judge_of_judges"
           ~en:"Optional: simple | refine | conditional | judge_of_judges")
  | "assign_keeper" ->
      Some
        (Say.make
           ~ko:"비우거나 default 입력 시 기본 경로 변경"
           ~en:"Leave blank or 'default' to change the default route")
  | "assign_runtime_id" ->
      Some
        (Say.make
           ~ko:"런타임/레인 ID (키퍼 배정 해제 시 비움)"
           ~en:"Runtime or lane ID (leave blank to clear assignment)")
  | "lane_id" ->
      Some
        (Say.make
           ~ko:"페일오버 레인 이름 또는 exact ID (verifier_exact, librarian_exact 등)"
           ~en:"Failover lane name or exact lane ID (verifier_exact, librarian_exact, ...)")
  | "lane_kind" ->
      Some
        (Say.make
           ~ko:"허용: failover | exact_output ([←→] 전환)"
           ~en:"Allowed: failover | exact_output ([←→] cycle)")
  | "lane_candidates" ->
      Some
        (Say.make
           ~ko:"페일오버 순서대로 쉼표·세미콜론·줄바꿈 구분 입력"
           ~en:"Ordered failover candidate runtime IDs (comma, semicolon, or newline)")
  | "confirm_lane_id" ->
      Some
        (Say.make
           ~ko:"레인 ID를 정확히 입력하고 Enter (CAS 리비전 검증 후 삭제)"
           ~en:"Type exact lane ID + Enter to delete (CAS revision verified)")
  | "task_priority" | "goal_priority" ->
      Some
        (Say.make ~ko:"1 (최고) ~ 5 (최저)" ~en:"Integer 1 (highest) to 5 (lowest)")
  | "task_action" ->
      Some
        (Say.make
           ~ko:"허용: claim | start | release | submit_for_verification ([←→] 전환)"
           ~en:"Allowed: claim | start | release | submit_for_verification ([←→] cycle)")
  | "link_goal_id" ->
      Some
        (Say.make
           ~ko:"목표 미연결 작업에 1회만 연결 가능 (이미 연결된 작업은 변경 불가)"
           ~en:"One-time link for goalless tasks (already-linked tasks cannot be re-linked)")
  | "goal_measure_kind" ->
      Some
        (Say.make
           ~ko:"허용: done_when | count | quantity ([←→] 전환)"
           ~en:"Allowed: done_when | count | quantity ([←→] cycle)")
  | "goal_measure_spec" ->
      Some
        (Say.make
           ~ko:"done_when: 조건 문장 | count: '14 개' | quantity: '<= 100 ms'"
           ~en:"done_when: condition | count: '14 files' | quantity: '<= 100 ms'")
  | "goal_procedure" ->
      Some
        (Say.make
           ~ko:"필수: 기준을 어떻게 측정·확인할지 (URL, board:<id>, fusion:<id> 등)"
           ~en:"Required: how to observe/verify the measure (URL, board:<id>, etc.)")
  | "confirm_post_delete" ->
      Some
        (Say.make
           ~ko:"'delete' 또는 글 ID를 입력 후 Enter (영구 삭제)"
           ~en:"Type 'delete' or post ID + Enter to delete post")
  | "lifecycle_action" ->
      Some
        (Say.make
           ~ko:"허용: boot | pause | resume | shutdown | reset ([←→] 전환)"
           ~en:"Allowed: boot | pause | resume | shutdown | reset ([←→] cycle)")
  | "confirm_keeper" ->
      Some
        (Say.make
           ~ko:"boot/pause/resume은 비워도 됨 · shutdown/reset 시 키퍼 이름 입력 필수"
           ~en:"Blank OK for boot/pause/resume · type keeper name for shutdown/reset")
  | "confirm_purge_keeper" ->
      Some
        (Say.make
           ~ko:"키퍼 이름을 정확히 입력하고 Enter (설정·런타임 영구 제거)"
           ~en:"Type exact keeper name + Enter to permanently purge keeper")
  | "addon_manifest_path" ->
      Some
        (Say.make
           ~ko:"패키지 매니페스트 경로 (카탈로그 모드에서 [n] 누르면 자동 입력)"
           ~en:"Manifest path (auto-seeded when pressing [n] in Catalog mode)")
  | "addon_binding_json" | "addon_action_payload" ->
      Some
        (Say.make
           ~ko:"유효한 JSON 객체 입력 (예: {})"
           ~en:"Valid JSON object (e.g. {})")
  | "addon_action_name" ->
      Some
        (Say.make
           ~ko:"선언된 애드온 액션 이름 ([←→] 전환)"
           ~en:"Declared addon action name ([←→] cycle)")
  | "confirm_addon_detach" ->
      Some
        (Say.make
           ~ko:"인스턴스 ID 입력 후 Enter"
           ~en:"Type the instance ID, then press Enter to detach")
  | "setup_login_input" ->
      Some
        (Say.make
           ~ko:"CLI가 입력을 기다리는 중: 코드 붙여넣기 또는 빈 칸 Enter (key:enter / key:eof)"
           ~en:"CLI awaits input: paste code or press Enter (blank sends key:enter)")
  | "ma_login_integration" ->
      Some
        (Say.make
           ~ko:"다중 계정 CLI 로그인 대상: claude 또는 codex (account_ref 미사용)"
           ~en:"Multi-Account CLI login integration: claude or codex (account_ref omitted)")
  | "ma_key_integration" ->
      Some
        (Say.make
           ~ko:"연동 목록에서 key 연결을 지원하는 연동 ID (예: anthropic, openai, gemini)"
           ~en:"Integration ID supporting key connect (e.g. anthropic, openai, gemini)")
  | "ma_key_secret" ->
      Some
        (Say.make
           ~ko:"마스킹 입력 · 제출 후 메모리에서 즉시 제거되며 화면·로그에 평문 미표시"
           ~en:"Masked input · cleared immediately on submit, never logged or rendered in plaintext")
  | "confirm_provider_account_id" ->
      Some
        (Say.make
           ~ko:"삭제할 provider_account_id를 정확히 입력하고 Enter"
           ~en:"Type the exact provider_account_id and press Enter to remove")
  | "ma_verify_model" ->
      Some
        (Say.make
           ~ko:"연동이 허용하는 모델 이름 (서버 검증 최대 120초 소요)"
           ~en:"Allowed model name for this integration (verification may take up to 120s)")
  | "ma_keeper_id" ->
      Some
        (Say.make
           ~ko:"소문자 영문·숫자·'.'·'_'·'-' 조합 (1~128자, 대문자·'.'/'..' 및 예약어 불가)"
           ~en:"Lowercase letters, digits, '.', '_', '-' ([a-z0-9._-], 1..128 chars, no uppercase or reserved)")
  | "ma_runtime_id" ->
      Some
        (Say.make
           ~ko:"본인 프로바이더 계정의 runtime_id 입력 또는 [←→]로 순환 선택"
           ~en:"Owned runtime_id from your provider accounts ([←→] to cycle)")
  | "ma_turn_message" ->
      Some
        (Say.make
           ~ko:"개인 키퍼로 보낼 메시지 (UTF-8 최대 4096바이트 · 응답 최대 120초)"
           ~en:"Message to personal keeper (UTF-8 max 4096 bytes · up to 120s)")
  | "setup_key_integration" ->
      Some
        (Say.make
           ~ko:"예: anthropic, openai, gemini, openrouter"
           ~en:"e.g. anthropic, openai, gemini, openrouter")
  | "setup_login_integration" ->
      Some
        (Say.make
           ~ko:"예: claude-code, codex, vibe_acp, kimi_acp"
           ~en:"e.g. claude-code, codex, vibe_acp, kimi_acp")
  | "confirm_request_id" ->
      Some
        (Say.make
           ~ko:"GET /goals/confirmation 에서 서버가 발급한 request_id"
           ~en:"Server-issued request_id from GET /goals/confirmation")
  | "confirm_verification_run_id" ->
      Some
        (Say.make
           ~ko:"서버가 발급한 verification_run_id"
           ~en:"Server-issued verification_run_id")
  | "confirm_operator_id" ->
      Some
        (Say.make
           ~ko:"expected_operator_id 값"
           ~en:"Expected operator ID (expected_operator_id)")
  | "connector" ->
      Some
        (Say.make
           ~ko:"예: discord, slack, telegram (←→ 로 순환)"
           ~en:"e.g. discord, slack, telegram (←→ to cycle)")
  | "verdict" ->
      Some
        (Say.make ~ko:"허용: approve | reject" ~en:"Allowed: approve | reject")
  | "notes_hash" ->
      Some
        (Say.make
           ~ko:"64자리 소문자 16진수 해시"
           ~en:"64 lowercase hex characters")
  | "recurrence" ->
      Some
        (Say.make
           ~ko:"예: once, every 30m, every 2h, daily"
           ~en:"e.g. once, every 30m, every 2h, daily")
  | "first_run_in" ->
      Some
        (Say.make
           ~ko:"예: now, 5m, 1h, 300s"
           ~en:"e.g. now, 5m, 1h, 300s")
  | "query" ->
      Some
        (Say.make
           ~ko:"검색어 입력 (코드 검색은 2..200바이트)"
           ~en:"Enter query (ripgrep search: 2..200 bytes)")
  | "token" ->
      Some
        (Say.make
           ~ko:"마스킹 처리됨 — 화면·로그에 평문 미노출"
           ~en:"Masked input — never echoed in plain text")
  | key -> (
      match Discord_reply_store.field_of_key key with
      | Some Discord_reply_store.Delivery ->
          Some
            (Say.make
               ~ko:"files: 파일로 첨부 | voice: 음성 파일 1개를 음성 메시지로(글 없음)"
               ~en:"files: attach as files | voice: one sound file as a voice message, no text")
      | Some Discord_reply_store.Content | None -> None)

let modal_field_value ~key modal = String.trim (modal_field_raw_value ~key modal)

let connector_form_allows_server modal =
  String.equal (modal_field_value ~key:"connector" modal) "discord"

let connector_form_requested_scope modal =
  match String.lowercase_ascii (modal_field_value ~key:"kind" modal) with
  | "" | "channel" -> Some Wire_runtime.Channel_names
  | "server" -> Some Wire_runtime.Server_names
  | _ -> None

let connector_form_names_scope modal =
  match connector_form_requested_scope modal with
  | Some Wire_runtime.Server_names as scope ->
      if connector_form_allows_server modal then scope else None
  | (Some (Wire_runtime.Channel_names | Wire_runtime.Person_names) | None) as scope -> scope

let modal_update_active_field f modal =
  let fields =
    List.mapi
      (fun idx (fld : modal_form_field) ->
        if Int.equal idx modal.active_field then { fld with value = f fld.value }
        else fld)
      modal.fields
  in
  let next = { modal with fields; note_prefill_id = None; error = None } in
  if Nav.equal_inline_action_kind modal.kind Nav.Connector_form
     && connector_form_requested_scope modal <> connector_form_requested_scope next then
    { next with fields = List.map
        (fun (fld : modal_form_field) ->
          if String.equal fld.key "channel" then { fld with value = "" } else fld)
        fields }
  else next

let modal_cycle_field ~delta modal =
  let len = List.length modal.fields in
  if len <= 0 then modal
  else
    let next = (modal.active_field + delta) mod len in
    let active_field = if next < 0 then next + len else next in
    { modal with active_field }

let tool_approval_markdown ~lang (approval : Wire_work.held_tool_approval) =
  match approval.because with
  | Some reason when not (String.equal (String.trim reason) "") ->
      let label = Say.resolve lang (Say.make ~ko:"요청 사유" ~en:"Reason") in
      approval.question ^ "\n\n**" ^ label ^ "**\n\n" ^ reason
  | Some _ | None -> approval.question

let equal_ask_answer_mode a b =
  match a, b with
  | Ask_mode_unanswered, Ask_mode_unanswered
  | Ask_mode_choices, Ask_mode_choices
  | Ask_mode_free_text, Ask_mode_free_text
  | Ask_mode_skipped, Ask_mode_skipped ->
      true
  | Ask_mode_unanswered, (Ask_mode_choices | Ask_mode_free_text | Ask_mode_skipped)
  | Ask_mode_choices, (Ask_mode_unanswered | Ask_mode_free_text | Ask_mode_skipped)
  | Ask_mode_free_text, (Ask_mode_unanswered | Ask_mode_choices | Ask_mode_skipped)
  | Ask_mode_skipped, (Ask_mode_unanswered | Ask_mode_choices | Ask_mode_free_text) ->
      false

let equal_ask_live_status a b =
  match a, b with
  | Ask_live_open, Ask_live_open
  | Ask_live_in_flight, Ask_live_in_flight
  | Ask_live_closed, Ask_live_closed ->
      true
  | Ask_live_open, (Ask_live_in_flight | Ask_live_closed)
  | Ask_live_in_flight, (Ask_live_open | Ask_live_closed)
  | Ask_live_closed, (Ask_live_open | Ask_live_in_flight) ->
      false

let ask_choice_letters = "abcdefhlmnopqrstuvwxyz"

let ask_choice_hotkey_char idx =
  if idx >= 0 && idx < String.length ask_choice_letters then
    Some ask_choice_letters.[idx]
  else None

let ask_choice_index_of_char ch =
  let len = String.length ask_choice_letters in
  let rec find i =
    if i >= len then None
    else if Char.equal ask_choice_letters.[i] ch then Some i
    else find (i + 1)
  in
  find 0

let empty_ask_question_draft : ask_question_draft =
  {
    choice_ids = [];
    free_text = "";
    free_text_cursor = 0;
    mode = Ask_mode_unanswered;
  }

let ask_modal_rows (q : Wire_work.ask_question) : ask_modal_row list =
  let choices = List.mapi (fun i ch -> Ask_row_choice (i, ch)) q.choices in
  let free = if q.allow_free_text then [ Ask_row_free_text ] else [] in
  choices @ free @ [ Ask_row_skip ]

let ask_modal_current_question (modal : ask_modal) : Wire_work.ask_question option =
  let n = List.length modal.ask.questions in
  if n <= 0 then None
  else List.nth_opt modal.ask.questions (Store_scroll.clamp_index n modal.question_idx)

let ask_modal_current_row (modal : ask_modal) : ask_modal_row option =
  match ask_modal_current_question modal with
  | None -> None
  | Some q ->
      let rows = ask_modal_rows q in
      List.nth_opt rows (Store_scroll.clamp_index (List.length rows) modal.cursor)

let ask_question_draft_for (modal : ask_modal) (q : Wire_work.ask_question) :
    ask_question_draft =
  match Ask_draft_map.find_opt (modal.ask.ask_id, q.question_id) modal.per_question with
  | Some d -> d
  | None -> empty_ask_question_draft

let ask_question_response (modal : ask_modal) (q : Wire_work.ask_question) :
    Wire_work.ask_response option =
  let d = ask_question_draft_for modal q in
  match d.mode with
  | Ask_mode_choices ->
      if d.choice_ids = [] then None
      else Some (Wire_work.Ask_chose d.choice_ids)
  | Ask_mode_free_text ->
      let trimmed = String.trim d.free_text in
      if String.equal trimmed "" then None
      else Some (Wire_work.Ask_wrote trimmed)
  | Ask_mode_skipped -> Some Wire_work.Ask_skipped
  | Ask_mode_unanswered -> None

let ask_modal_all_answered (modal : ask_modal) =
  modal.ask.questions <> []
  && List.for_all
       (fun q -> Option.is_some (ask_question_response modal q))
       modal.ask.questions

let ask_modal_build_answers (modal : ask_modal) =
  let rec loop idx acc = function
    | [] ->
        if acc = [] then Error 0 else Ok (List.rev acc)
    | (q : Wire_work.ask_question) :: rest -> (
        match ask_question_response modal q with
        | Some resp -> loop (idx + 1) ((q.question_id, resp) :: acc) rest
        | None -> Error idx)
  in
  loop 0 [] modal.ask.questions

let ask_live_status (m : t) (ask_id : string) : ask_live_status =
  let attn_id = "ask:" ^ ask_id in
  if Attention.is_in_flight ~id:attn_id m.attention then Ask_live_in_flight
  else
    let open_in_attention =
      List.exists
        (fun (e : Attention.entry) ->
          match e.payload with
          | Attention.Payload_ask a -> (
              String.equal a.ask_id ask_id
              &&
              match a.resolution with
              | Wire_work.Ask_open -> true
              | Wire_work.Ask_answered _ | Wire_work.Ask_withdrawn _ -> false)
          | Attention.Payload_tool_approval _
          | Attention.Payload_gate _
          | Attention.Payload_goal_confirmation _ ->
              false)
        m.attention.items
    in
    let open_in_lane_addons =
      List.exists
        (fun (row : Wire_runtime.lane_addon_ask_row) ->
          String.equal row.ask_id ask_id)
        (Runtime_store.open_lane_addon_asks m.runtime)
    in
    if open_in_attention || open_in_lane_addons then Ask_live_open
    else Ask_live_closed

let ask_modal_for ?preselect_choice_1based (ask : Wire_work.ask_row) : ask_modal =
  let per_question, cursor =
    match preselect_choice_1based, ask.questions with
    | Some n, q :: _ when n >= 1 -> (
        match List.nth_opt q.choices (n - 1) with
        | Some ch ->
            let draft =
              {
                empty_ask_question_draft with
                choice_ids = [ ch.choice_id ];
                mode = Ask_mode_choices;
              }
            in
            ( Ask_draft_map.singleton (ask.ask_id, q.question_id) draft
            , n - 1 )
        | None -> (Ask_draft_map.empty, 0))
    | Some _, _ | None, _ -> (Ask_draft_map.empty, 0)
  in
  {
    ask;
    lane_addon_declaration_id = None;
    question_idx = 0;
    cursor;
    prompt_scroll = 0;
    per_question;
    editing_free_text = false;
    submitting = false;
    error = None;
  }

let ask_modal_for_lane_addon (row : Wire_runtime.lane_addon_ask_row) : ask_modal =
  let label =
    if String.equal (String.trim row.title) "" then row.declaration_id
    else row.title
  in
  let ask : Wire_work.ask_row =
    {
      ask_id = row.ask_id;
      keeper = label;
      asked_at = row.asked_at;
      context = row.context;
      questions = row.questions;
      resolution = row.resolution;
    }
  in
  { (ask_modal_for ask) with lane_addon_declaration_id = Some row.declaration_id }

let with_current_ask_draft f (modal : ask_modal) : ask_modal =
  match ask_modal_current_question modal with
  | None -> modal
  | Some q ->
      let key = (modal.ask.ask_id, q.question_id) in
      let prev = ask_question_draft_for modal q in
      let next = f q prev in
      {
        modal with
        per_question = Ask_draft_map.add key next modal.per_question;
      }

let ask_modal_set_cursor idx (modal : ask_modal) : ask_modal =
  match ask_modal_current_question modal with
  | None -> modal
  | Some q ->
      let rows = ask_modal_rows q in
      let clamped = Store_scroll.clamp_index (List.length rows) idx in
      let editing_free_text =
        modal.editing_free_text
        &&
        match List.nth_opt rows clamped with
        | Some Ask_row_free_text -> q.allow_free_text
        | Some (Ask_row_choice _ | Ask_row_skip) | None -> false
      in
      { modal with cursor = clamped; editing_free_text }

let ask_modal_move_cursor ~delta (modal : ask_modal) : ask_modal =
  ask_modal_set_cursor (modal.cursor + delta) modal

let ask_modal_scroll_prompt ?max_scroll ~delta (modal : ask_modal) : ask_modal =
  let raw = Int.max 0 (modal.prompt_scroll + delta) in
  let prompt_scroll =
    match max_scroll with
    | Some hi -> Int.min (Int.max 0 hi) raw
    | None -> raw
  in
  { modal with prompt_scroll }

let ask_modal_prompt_markdown ~compact (ask : Wire_work.ask_row)
    (q : Wire_work.ask_question) : string =
  let ctx_opt =
    match ask.context with
    | Some c ->
        let t = String.trim c in
        if String.equal t "" then None else Some t
    | None -> None
  in
  let hdr = String.trim q.header in
  let pr = String.trim q.prompt in
  if compact then
    let head_line =
      if String.equal hdr "" then pr
      else if String.equal pr "" then Printf.sprintf "**%s**" hdr
      else Printf.sprintf "**%s** — %s" hdr pr
    in
    match ctx_opt with
    | Some c -> head_line ^ "\n" ^ c
    | None -> head_line
  else
    let main =
      if String.equal hdr "" then pr
      else if String.equal pr "" then Printf.sprintf "**%s**" hdr
      else Printf.sprintf "**%s**\n%s" hdr pr
    in
    match ctx_opt with
    | Some c -> main ^ "\n\n> " ^ c
    | None -> main

let ask_modal_select_question idx (modal : ask_modal) : ask_modal =
  let n = List.length modal.ask.questions in
  if n <= 0 then modal
  else
    let question_idx = Store_scroll.clamp_index n idx in
    let cursor =
      match List.nth_opt modal.ask.questions question_idx with
      | None -> 0
      | Some q -> (
          let d = ask_question_draft_for modal q in
          match d.mode with
          | Ask_mode_choices -> (
              match d.choice_ids with
              | first_id :: _ ->
                  let rec find i = function
                    | [] -> 0
                    | (ch : Wire_work.ask_choice) :: rest ->
                        if String.equal ch.choice_id first_id then i
                        else find (i + 1) rest
                  in
                  find 0 q.choices
              | [] -> 0)
          | Ask_mode_free_text when q.allow_free_text -> List.length q.choices
          | Ask_mode_free_text -> 0
          | Ask_mode_skipped ->
              List.length q.choices + if q.allow_free_text then 1 else 0
          | Ask_mode_unanswered -> 0)
    in
    {
      modal with
      question_idx;
      cursor;
      prompt_scroll = 0;
      editing_free_text = false;
    }

let ask_modal_step_question ~delta (modal : ask_modal) : ask_modal =
  let n = List.length modal.ask.questions in
  if n <= 1 then modal
  else
    let raw = (modal.question_idx + delta) mod n in
    let idx = if raw < 0 then raw + n else raw in
    ask_modal_select_question idx modal

let ask_modal_set_editing_free_text editing (modal : ask_modal) : ask_modal =
  if not editing then { modal with editing_free_text = false }
  else
    match ask_modal_current_question modal with
    | Some q when q.allow_free_text ->
        let free_idx = List.length q.choices in
        { modal with cursor = free_idx; editing_free_text = true }
    | Some _ | None -> { modal with editing_free_text = false }

let ask_modal_enter_free_text (modal : ask_modal) : ask_modal =
  ask_modal_set_editing_free_text true modal

let ask_modal_toggle_or_select_choice choice_idx (modal : ask_modal) : ask_modal =
  match ask_modal_current_question modal with
  | None -> modal
  | Some q -> (
      match List.nth_opt q.choices choice_idx with
      | None -> modal
      | Some ch ->
          let modal1 =
            { modal with cursor = choice_idx; editing_free_text = false }
          in
          with_current_ask_draft
            (fun (q : Wire_work.ask_question) d ->
              match q.mode with
              | Wire_work.Ask_single ->
                  {
                    d with
                    choice_ids = [ ch.choice_id ];
                    mode = Ask_mode_choices;
                  }
              | Wire_work.Ask_multi ->
                  let already =
                    List.exists (String.equal ch.choice_id) d.choice_ids
                  in
                  let next_set =
                    if already then
                      List.filter
                        (fun id -> not (String.equal id ch.choice_id))
                        d.choice_ids
                    else ch.choice_id :: d.choice_ids
                  in
                  (* Keep canonical choice order from q.choices *)
                  let choice_ids =
                    List.filter_map
                      (fun (c : Wire_work.ask_choice) ->
                        if List.exists (String.equal c.choice_id) next_set then
                          Some c.choice_id
                        else None)
                      q.choices
                  in
                  let mode =
                    if choice_ids <> [] then Ask_mode_choices
                    else if not (String.equal (String.trim d.free_text) "") then
                      Ask_mode_free_text
                    else Ask_mode_unanswered
                  in
                  { d with choice_ids; mode })
            modal1)

let ask_modal_toggle_skip (modal : ask_modal) : ask_modal =
  with_current_ask_draft
    (fun _q d ->
      if equal_ask_answer_mode d.mode Ask_mode_skipped then
        let mode =
          if d.choice_ids <> [] then Ask_mode_choices
          else if not (String.equal (String.trim d.free_text) "") then
            Ask_mode_free_text
          else Ask_mode_unanswered
        in
        { d with mode }
      else { d with mode = Ask_mode_skipped })
    { modal with editing_free_text = false }

let ask_modal_set_skipped (modal : ask_modal) : ask_modal =
  with_current_ask_draft
    (fun _q d -> { d with mode = Ask_mode_skipped })
    { modal with editing_free_text = false }

let grapheme_boundaries_of s =
  let text, clusters = Masc_tui_term.Grapheme.segment s in
  let ends =
    List.map (fun (c : Masc_tui_term.Grapheme.cluster) -> c.end_offset) clusters
  in
  (text, 0 :: ends)

let clamp_grapheme_cursor text bounds off =
  let len = String.length text in
  let target = Int.max 0 (Int.min len off) in
  List.fold_left
    (fun best b -> if b <= target then b else best)
    0 bounds

let prev_grapheme_boundary bounds cursor =
  List.fold_left
    (fun best b -> if b < cursor then b else best)
    0 bounds

let next_grapheme_boundary text bounds cursor =
  let len = String.length text in
  match List.find_opt (fun b -> b > cursor) bounds with
  | Some b -> b
  | None -> len

let ask_modal_insert_free_text raw (modal : ask_modal) : ask_modal =
  if not modal.editing_free_text then modal
  else
    let flat =
      raw
      |> String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c)
      |> Masc_tui_term.Grapheme.sanitize_controls
    in
    if String.equal flat "" then modal
    else
      with_current_ask_draft
        (fun _q d ->
          let text, bounds = grapheme_boundaries_of d.free_text in
          let cur = clamp_grapheme_cursor text bounds d.free_text_cursor in
          let prefix = String.sub text 0 cur in
          let suffix = String.sub text cur (String.length text - cur) in
          let free_text = prefix ^ flat ^ suffix in
          let free_text_cursor = cur + String.length flat in
          let mode =
            if not (String.equal (String.trim free_text) "") then
              Ask_mode_free_text
            else d.mode
          in
          { d with free_text; free_text_cursor; mode })
        modal

let ask_modal_backspace_free_text (modal : ask_modal) : ask_modal =
  if not modal.editing_free_text then modal
  else
    with_current_ask_draft
      (fun _q d ->
        let text, bounds = grapheme_boundaries_of d.free_text in
        let cur = clamp_grapheme_cursor text bounds d.free_text_cursor in
        if cur <= 0 then { d with free_text = text; free_text_cursor = 0 }
        else
          let prev = prev_grapheme_boundary bounds cur in
          let prefix = String.sub text 0 prev in
          let suffix = String.sub text cur (String.length text - cur) in
          let free_text = prefix ^ suffix in
          let mode =
            if not (String.equal (String.trim free_text) "") then
              Ask_mode_free_text
            else if d.choice_ids <> [] then Ask_mode_choices
            else Ask_mode_unanswered
          in
          { d with free_text; free_text_cursor = prev; mode })
      modal

let ask_modal_delete_free_text (modal : ask_modal) : ask_modal =
  if not modal.editing_free_text then modal
  else
    with_current_ask_draft
      (fun _q d ->
        let text, bounds = grapheme_boundaries_of d.free_text in
        let len = String.length text in
        let cur = clamp_grapheme_cursor text bounds d.free_text_cursor in
        if cur >= len then { d with free_text = text; free_text_cursor = len }
        else
          let next = next_grapheme_boundary text bounds cur in
          let prefix = String.sub text 0 cur in
          let suffix = String.sub text next (len - next) in
          let free_text = prefix ^ suffix in
          let mode =
            if not (String.equal (String.trim free_text) "") then
              Ask_mode_free_text
            else if d.choice_ids <> [] then Ask_mode_choices
            else Ask_mode_unanswered
          in
          { d with free_text; free_text_cursor = cur; mode })
      modal

let ask_modal_move_free_text_cursor dir (modal : ask_modal) : ask_modal =
  if not modal.editing_free_text then modal
  else
    with_current_ask_draft
      (fun _q d ->
        let text, bounds = grapheme_boundaries_of d.free_text in
        let len = String.length text in
        let cur = clamp_grapheme_cursor text bounds d.free_text_cursor in
        let next_cur =
          match dir with
          | `Left -> prev_grapheme_boundary bounds cur
          | `Right -> next_grapheme_boundary text bounds cur
          | `Home -> 0
          | `End -> len
        in
        { d with free_text = text; free_text_cursor = next_cur })
      modal

let ask_modal_kill_free_text_start (modal : ask_modal) : ask_modal =
  if not modal.editing_free_text then modal
  else
    with_current_ask_draft
      (fun _q d ->
        let text, bounds = grapheme_boundaries_of d.free_text in
        let len = String.length text in
        let cur = clamp_grapheme_cursor text bounds d.free_text_cursor in
        let free_text = String.sub text cur (len - cur) in
        let mode =
          if not (String.equal (String.trim free_text) "") then
            Ask_mode_free_text
          else if d.choice_ids <> [] then Ask_mode_choices
          else Ask_mode_unanswered
        in
        { d with free_text; free_text_cursor = 0; mode })
      modal

let ask_modal_confirm_free_text (modal : ask_modal) : ask_modal * bool =
  match ask_modal_current_question modal with
  | None -> ({ modal with editing_free_text = false }, false)
  | Some q ->
      let d = ask_question_draft_for modal q in
      let trimmed = String.trim d.free_text in
      let has_text = not (String.equal trimmed "") in
      let next_modal =
        with_current_ask_draft
          (fun _q d ->
            if has_text then
              { d with mode = Ask_mode_free_text }
            else
              let mode =
                if d.choice_ids <> [] then Ask_mode_choices
                else Ask_mode_unanswered
              in
              { d with mode })
          { modal with editing_free_text = false }
      in
      (next_modal, has_text)

let is_viewing_wiki_slug ~slug m =
  Option.is_none m.nav.overlay
  && Option.is_none m.inline_modal
  && (not (sidebar_has_focus m))
  && (not m.nav.filter_focused)
  && (not (Drafts.is_focused m.drafts))
  &&
  match active_inspector m with
  | Some _ -> false
  | None -> (
      Nav.equal_workspace m.nav.workspace Nav.Knowledge
      && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_wiki
      &&
      Option.equal String.equal
        (Knowledge_store.selected_wiki_slug m.knowledge) (Some slug))

let open_wiki_edit_modal_for_detail (d : Wire_knowledge.wiki_page_detail) m =
  let modal : inline_modal_state =
    {
      kind = Nav.Wiki_edit_form;
      fields =
        [
          {
            key = "wiki_slug";
            label = Say.make ~ko:"위키 슬러그" ~en:"Wiki slug";
            value = d.slug;
            required = true;
            secret = false;
          };
          {
            key = "wiki_title";
            label = Say.make ~ko:"제목" ~en:"Title";
            value = d.frontmatter.title;
            required = true;
            secret = false;
          };
          {
            key = "wiki_summary";
            label = Say.make ~ko:"요약" ~en:"Summary";
            value = d.frontmatter.summary;
            required = false;
            secret = false;
          };
          {
            key = "wiki_body";
            label = Say.make ~ko:"본문 (Markdown)" ~en:"Body (Markdown)";
            value = d.body_markdown;
            required = true;
            secret = false;
          };
          {
            key = "wiki_note";
            label = Say.make ~ko:"변경 메모" ~en:"Edit note";
            value = "";
            required = false;
            secret = false;
          };
        ];
      active_field = 0;
      submitting = false;
      submission_id = 0;
      board_attachments = Drafts.empty_board_attachments;
      setup_key_scope_id = None;
      note_prefill_id = None;
      error = None;
    }
  in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action Nav.Wiki_edit_form);
      return_overlay = None;
      filter_focused = false;
      modal_edit_cursor = String.length (modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let knowledge = Knowledge_store.begin_wiki_edit d m.knowledge in
  { m with nav; drafts; knowledge; inline_modal = Some modal }

let with_toast ~now ?duration_s ?(tag = Toast_generic) ~level message m =
  let eff_duration =
    match duration_s with
    | Some d -> d
    | None -> (
        match level with
        | Toast_error -> 7.0
        | Toast_info | Toast_success | Toast_warning -> 4.0)
  in
  (* Do not let a transient Toast_info silently clobber an active, unexpired
     Toast_error so critical failure notices remain readable. *)
  let keep_existing_error =
    match m.toast, level with
    | Some existing, Toast_info ->
        (match existing.level with
         | Toast_error -> Clock.Mono.compare now existing.expires_at < 0
         | Toast_info | Toast_success | Toast_warning -> false)
    | Some _, (Toast_success | Toast_warning | Toast_error) | None, _ -> false
  in
  if keep_existing_error then m
  else
    let expires_at = Clock.Mono.after_s now eff_duration in
    { m with toast = Some { message; level; tag; expires_at } }

let with_incident ~source ~summary ~detail ~status m =
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source ~summary
      ~detail ~status m.incidents
  in
  { m with incidents }

let expire_toast ~now m =
  match m.toast with
  | None -> m
  | Some t ->
      if Clock.Mono.compare now t.expires_at >= 0 then { m with toast = None }
      else m

let rebuild_attention m =
  let attention =
    Attention.rebuild
      ~asks:(Work_store.asks_list m.work)
      ~tool_approvals:(Work_store.tool_approvals_list m.work)
      ~gate_pending:(Work_store.gate_pending_list m.work)
      ~goals:(Work_store.awaiting_confirmation_goals m.work)
      m.attention
  in
  let attention =
    if
      Option.is_none m.nav.inspector
      && Nav.equal_workspace m.nav.workspace Nav.Work
      && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
    then Attention.sync_selection ~query:m.work.filter_query attention
    else attention
  in
  { m with attention }

let mark_all_domains_stale m =
  {
    m with
    fleet = Fleet_store.mark_stale_all m.fleet;
    keeper_context = Keeper_context_store.mark_stale_all m.keeper_context;
    work = Work_store.mark_stale_all m.work;
    knowledge = Knowledge_store.mark_stale_all m.knowledge;
    runtime = Runtime_store.mark_stale_all m.runtime;
    infra = Infra_store.mark_stale_all m.infra;
    config = Config_store.mark_stale_all m.config;
    account = Account_store.mark_stale m.account;
    personal_keepers = Personal_keepers_store.mark_stale m.personal_keepers;
  }

let sandboxes_from_roster ~now m =
  let keepers =
    if Observed.is_stale m.fleet.keepers then []
    else Option.value ~default:[] (Observed.to_option m.fleet.keepers)
  in
  let tool_series_totals =
    if Observed.is_stale m.runtime.tool_series then None
    else Runtime_store.tool_series_totals m.runtime
  in
  Infra_store.apply_sandboxes_fallback ~observed_at:now
    ~wall_unix:m.freshness.last_wall_unix ~keepers
    ~sandbox_profiles:(Fleet_store.String_map.bindings m.fleet.sandbox_profiles)
    ~tool_series_totals m.infra

type pulse_hero_metrics = {
  running_keepers : int;
  total_keepers : int;
  company_count : int;
  turns_24h : int Observed.t;
  tool_calls_24h : int Observed.t;
  tool_error_rate_pct : float Observed.t;
  p95_latency_ms : float Observed.t;
  cache_hit_pct : float Observed.t;
  spend_24h_usd : float Observed.t;
  microvm_count : int;
  ssh_count : int;
  docker_count : int;
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  active_goals_count : int;
  verifications_passed : int;
  verifications_rejected : int;
  verifications_awaiting : int;
  candle_circulating_milli : string option;
}

let empty_scorecard : Wire_fleet.daily_scorecard =
  {
    tasks_done_24h = Observed.unreported;
    tasks_done_total = Observed.unreported;
    tasks_in_progress = Observed.unreported;
    tasks_claimed = Observed.unreported;
    tasks_awaiting_verification = Observed.unreported;
    tasks_todo = Observed.unreported;
    tasks_cancelled = Observed.unreported;
    goals_completed_24h = Observed.unreported;
    verifications_passed_24h = Observed.unreported;
    verifications_rejected_24h = Observed.unreported;
    board_posts_24h = Observed.unreported;
    turns_24h = Observed.unreported;
    cost_24h_usd = Observed.unreported;
  }

let or_observed primary fallback =
  if Observed.is_value primary then primary else fallback

let effective_scorecard m : Wire_fleet.daily_scorecard =
  let base, obs_at =
    match m.fleet.shell with
    | Observed.Value { data; observed_at; _ } ->
        let raw =
          match m.fleet.raw_shell_scorecard with
          | Some r -> r
          | None -> data.scorecard_24h
        in
        (raw, observed_at)
    | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
        (empty_scorecard, Clock.Mono.zero)
  in
  let backlog_opt = Work_store.effective_task_counts m.work in
  let from_backlog f =
    match backlog_opt with
    | Some c -> Observed.known ~observed_at:obs_at (f c)
    | None -> Observed.unreported
  in
  let turns_24h =
    let shell_turns = Observed.bind m.fleet.shell (fun _ -> base.turns_24h) in
    if Observed.is_value shell_turns then shell_turns
    else
      match
        Fleet_store.total_turns_24h ~now_unix:m.freshness.last_wall_unix m.fleet
      with
      | Some n -> Observed.known ~observed_at:obs_at n
      | None -> shell_turns
  in
  let spend_from_rt = Runtime_store.effective_spend_24h_usd m.runtime in
  let board_posts_fb =
    match Observed.to_option m.knowledge.board with
    | None -> Observed.unreported
    | Some feed ->
        let now_u = m.freshness.last_wall_unix in
        let n =
          if now_u > 0.0 then
            List.fold_left
              (fun acc (p : Wire_knowledge.board_post) ->
                if p.is_signal && p.created_at_unix >= now_u -. 86400.0 then
                  acc + 1
                else acc)
              0 feed.posts
          else
            List.fold_left
              (fun acc (p : Wire_knowledge.board_post) ->
                if p.is_signal then acc + 1 else acc)
              0 feed.posts
        in
        Observed.known ~observed_at:obs_at n
  in
  {
    tasks_done_24h = base.tasks_done_24h;
    tasks_done_total =
      or_observed base.tasks_done_total
        (from_backlog (fun c -> c.Wire_work.done_total));
    tasks_in_progress =
      or_observed base.tasks_in_progress
        (from_backlog (fun c -> c.Wire_work.in_progress));
    tasks_claimed =
      or_observed base.tasks_claimed
        (from_backlog (fun c -> c.Wire_work.claimed));
    tasks_awaiting_verification =
      or_observed base.tasks_awaiting_verification
        (from_backlog (fun c -> c.Wire_work.awaiting_verification));
    tasks_todo =
      or_observed base.tasks_todo (from_backlog (fun c -> c.Wire_work.todo));
    tasks_cancelled =
      or_observed base.tasks_cancelled
        (from_backlog (fun c -> c.Wire_work.cancelled));
    goals_completed_24h = base.goals_completed_24h;
    verifications_passed_24h = base.verifications_passed_24h;
    verifications_rejected_24h = base.verifications_rejected_24h;
    board_posts_24h = or_observed base.board_posts_24h board_posts_fb;
    turns_24h;
    cost_24h_usd = or_observed base.cost_24h_usd spend_from_rt;
  }

let pulse_hero_metrics_with ?company_count ?scorecard m =
  let sc = match scorecard with Some s -> s | None -> effective_scorecard m in
  let obs_at =
    match m.fleet.shell with
    | Observed.Value { observed_at; _ } -> observed_at
    | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
        Clock.Mono.zero
  in
  let keepers =
    match Observed.to_option m.fleet.keepers with Some ks -> ks | None -> []
  in
  let running_keepers, total_keepers =
    match Observed.to_option m.fleet.fleet_reading with
    | Some fr -> (fr.running_count, max fr.executable_count (List.length keepers))
    | None ->
        let run =
          List.fold_left
            (fun acc (k : Wire_fleet.keeper_summary) ->
              if k.keepalive_running && not k.paused then acc + 1 else acc)
            0 keepers
        in
        (run, List.length keepers)
  in
  let company_count =
    match company_count with
    | Some n -> n
    | None -> Fleet_store.company_count m.fleet
  in
  let tool_calls_24h, tool_error_rate_pct, p95_latency_ms =
    match Runtime_store.tool_series_totals m.runtime with
    | Some (calls, fails, p95_opt) when calls > 0 ->
        let err_pct = 100.0 *. Float.of_int fails /. Float.of_int calls in
        let p95 =
          match p95_opt with
          | Some ms -> Observed.known ~observed_at:obs_at ms
          | None -> Observed.unreported
        in
        ( Observed.known ~observed_at:obs_at calls
        , Observed.known ~observed_at:obs_at err_pct
        , p95 )
    | Some _ | None -> (
        match Observed.to_option m.infra.sandboxes with
        | Some sb when sb.fleet_metrics_24h.calls > 0 ->
            let calls = sb.fleet_metrics_24h.calls in
            let fails = sb.fleet_metrics_24h.failures in
            let err_pct = 100.0 *. Float.of_int fails /. Float.of_int calls in
            ( Observed.known ~observed_at:obs_at calls
            , Observed.known ~observed_at:obs_at err_pct
            , sb.fleet_metrics_24h.p95_ms )
        | Some _ | None -> (
            match Observed.to_option m.runtime.models_metrics with
            | Some mm when mm.total_entries > 0 ->
                let err_pct =
                  100.0
                  *. Float.of_int mm.total_error_entries
                  /. Float.of_int mm.total_entries
                in
                let p95 =
                  match mm.fleet_p95_latency_ms with
                  | Some ms -> Observed.known ~observed_at:obs_at ms
                  | None -> Observed.unreported
                in
                ( Observed.known ~observed_at:obs_at mm.total_entries
                , Observed.known ~observed_at:obs_at err_pct
                , p95 )
            | Some _ | None ->
                (Observed.unreported, Observed.unreported, Observed.unreported)))
  in
  let microvm_count, ssh_count, docker_count =
    match Observed.to_option m.infra.sandboxes with
    | Some sb ->
        (sb.microvm_declared, sb.ssh_keepers_count, sb.docker_keepers_count)
    | None -> Fleet_store.fleet_infra_counts m.fleet
  in
  let active_goals_count =
    List.fold_left
      (fun acc (g : Wire_work.goal) ->
        match g.phase with
        | Wire_work.Executing | Wire_work.Verifying
        | Wire_work.Awaiting_confirmation ->
            acc + 1
        | Wire_work.Completed | Wire_work.Dropped | Wire_work.Paused _
        | Wire_work.Blocked _ ->
            acc)
      0 (Work_store.goals m.work)
  in
  let {
    Work_store.passed = verifications_passed;
    rejected = verifications_rejected;
    pending = verifications_awaiting;
    without_verdict = _;
    superseded = _;
  } =
    Work_store.verification_pass_summary m.work
  in
  let candle_circulating_milli =
    match Observed.to_option m.work.candle_ledger with
    | Some l -> Some l.circulating_milli
    | None -> (
        match m.fleet.candle_summary_fallback with
        | Some (Wire_fleet.Candle_ready supply) -> Some supply.circulating_milli
        | Some (Wire_fleet.Candle_off | Wire_fleet.Candle_disabled _) | None ->
            None)
  in
  {
    running_keepers;
    total_keepers;
    company_count;
    turns_24h = sc.turns_24h;
    tool_calls_24h;
    tool_error_rate_pct;
    p95_latency_ms;
    cache_hit_pct = Runtime_store.effective_cache_hit_pct m.runtime;
    spend_24h_usd = Runtime_store.effective_spend_24h_usd m.runtime;
    microvm_count;
    ssh_count;
    docker_count;
    tasks_done_24h = sc.tasks_done_24h;
    tasks_done_total = sc.tasks_done_total;
    tasks_in_progress = sc.tasks_in_progress;
    active_goals_count;
    verifications_passed;
    verifications_rejected;
    verifications_awaiting;
    candle_circulating_milli;
  }

let pulse_hero_metrics m = pulse_hero_metrics_with m

let sync_effective_scorecard ~now:_ m =
  let eff = effective_scorecard m in
  let fleet = Fleet_store.enrich_scorecard (fun _ -> eff) m.fleet in
  { m with fleet }

let observed_at_opt = function
  | Observed.Value { observed_at; _ } -> Some observed_at
  | Observed.Loading _
  | Observed.Absent
  | Observed.Unreported
  | Observed.Failed _ ->
      None

let latest_observed_at xs =
  List.fold_left
    (fun acc ts_opt ->
      match acc, ts_opt with
      | None, Some t -> Some t
      | Some a, Some b -> Some (Clock.Mono.max a b)
      | (Some _ | None), None -> acc)
    None xs

let is_freshness_live = function
  | Health.Live _ -> true
  | Health.Connecting
  | Health.Reconnecting _
  | Health.Stale _
  | Health.Disconnected _
  | Health.Workspace_mismatch _ ->
      false

let freshness_severity = function
  | Health.Live _ -> 0
  | Health.Connecting -> 1
  | Health.Stale _ -> 2
  | Health.Reconnecting _ -> 3
  | Health.Disconnected _ -> 4
  | Health.Workspace_mismatch _ -> 5

let worse_freshness a b =
  if freshness_severity b > freshness_severity a then b else a

let rest_live_view_observed_at m =
  match m.nav.workspace with
  | Nav.Pulse ->
      latest_observed_at
        [
          observed_at_opt m.fleet.shell;
          observed_at_opt m.work.planning;
          observed_at_opt (Work_store.goals_read m.work);
        ]
  | Nav.Keepers ->
      if is_personal_keepers_mode m then
        latest_observed_at
          [
            observed_at_opt m.personal_keepers.keepers;
            observed_at_opt m.personal_keepers.conversation;
          ]
      else observed_at_opt m.fleet.keepers
  | Nav.Runtime -> (
      match m.runtime.active_tab with
      | Nav.Runtime_efficiency_spend ->
          latest_observed_at
            [
              observed_at_opt m.runtime.models_metrics;
              observed_at_opt m.runtime.efficiency;
              observed_at_opt m.runtime.usage_history;
            ]
      | Nav.Runtime_tools_usage ->
          latest_observed_at
            [
              observed_at_opt m.runtime.tools_dashboard;
              observed_at_opt m.runtime.tool_series;
              observed_at_opt m.runtime.tool_series_summary;
            ]
      | Nav.Runtime_quotas_credits
      | Nav.Runtime_failover_lanes
      | Nav.Runtime_fusion
      | Nav.Runtime_connectors
      | Nav.Runtime_addons_browser ->
          None)
  | Nav.Infra | Nav.Work | Nav.Knowledge -> None

let active_view_ssot_mode m =
  let observer_allowed = Rbac.is_allowed m.auth_session Rbac.Observer_sse in
  let fleet_allowed =
    Rbac.is_allowed m.auth_session Rbac.Workspace_read
  in
  let blocked =
    m.freshness.server_offline
    || (match m.server_identity.mismatch_state with
       | Mismatch_none -> false
       | Mismatch_recovering | Mismatch_halted -> true)
    ||
    match m.nav.overlay with
    | Some (Nav.System_gate (Nav.Auth_gate | Nav.Server_offline)) -> true
    | Some
        ( Nav.System_gate (Nav.Micro_viewport | Nav.Media_viewer)
        | Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help )
    | None ->
        false
  in
  let view_stream_allowed =
    match active_inspector m with
    | Some _ -> false
    | None -> (
        match m.nav.workspace with
        | Nav.Runtime -> (
            match m.runtime.active_tab with
            | Nav.Runtime_efficiency_spend | Nav.Runtime_tools_usage ->
                fleet_allowed
            | Nav.Runtime_quotas_credits
            | Nav.Runtime_failover_lanes
            | Nav.Runtime_fusion
            | Nav.Runtime_connectors
            | Nav.Runtime_addons_browser ->
                false)
        | Nav.Infra -> (
            match m.infra.active_tab with
            | Nav.Infra_activity_logs ->
                Rbac.is_allowed m.auth_session Rbac.Infra_operator_read
            | Nav.Infra_sandboxes | Nav.Infra_repos_changes | Nav.Infra_code ->
                false)
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers -> false)
  in
  let planned_count =
    if blocked then 0
    else
      (if observer_allowed then 1 else 0)
      + (if fleet_allowed then 1 else 0)
      + if view_stream_allowed then 1 else 0
  in
  let live_count =
    if blocked then 0
    else
      (if observer_allowed && is_freshness_live m.freshness.observer then 1
       else 0)
      + (if fleet_allowed && is_freshness_live m.freshness.fleet then
           1
         else 0)
      +
      if
        view_stream_allowed
        && Option.fold ~none:false ~some:is_freshness_live m.freshness.view_stream
      then 1
      else 0
  in
  let view_or_connecting =
    match m.freshness.view_stream with
    | Some f -> f
    | None -> Health.Connecting
  in
  let live_view ~allowed ~stream_name ~freshness =
    if allowed || not (Rbac.is_authenticated m.auth_session) then
      Live_sse { stream_name; freshness; live_count; planned_count }
    else Snapshot_only { observed_at = rest_live_view_observed_at m }
  in
  let base_mode =
    match active_inspector m with
    | Some (Nav.Verification_inspector _) ->
      Synced_snapshot
        {
          observer = m.freshness.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.work.planning;
                observed_at_opt m.work.verifications;
              ];
        }
  | Some (Nav.Tool_inspector _) ->
      Synced_snapshot
        {
          observer = m.freshness.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.runtime.tool_detail_series;
                observed_at_opt m.runtime.tools_dashboard;
              ];
        }
  | Some (Nav.Skill_inspector _) ->
      Synced_snapshot
        {
          observer = m.freshness.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.runtime.skill_editor_loaded;
                observed_at_opt m.runtime.skills;
              ];
        }
  | Some (Nav.Exact_run_inspector _) ->
      Synced_snapshot
        {
          observer = m.freshness.observer;
          observed_at =
            latest_observed_at
              [
                observed_at_opt m.runtime.exact_run_detail;
                observed_at_opt m.runtime.exact_lane_runs;
              ];
        }
  | Some (Nav.File_inspector peek) ->
      Synced_snapshot
        {
          observer = m.freshness.observer;
          observed_at =
            observed_at_opt
              (Infra_store.file_peek_state ~keeper:peek.keeper ~path:peek.path m.infra);
        }
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse ->
          let stream_name, freshness =
            if fleet_allowed then
              ("fleet+observer", worse_freshness m.freshness.observer m.freshness.fleet)
            else ("observer", m.freshness.observer)
          in
          live_view ~allowed:observer_allowed ~stream_name ~freshness
      | Nav.Keepers -> (
          match
            if m.nav.pane_index >= 1 || is_zoomed_active m then selected_keeper_name m
            else None
          with
          | Some name -> (
              match m.fleet.keeper_dive_tab with
              | Nav.Keeper_chat ->
                  live_view ~allowed:fleet_allowed ~stream_name:"fleet/stream"
                    ~freshness:m.freshness.fleet
              | Nav.Keeper_trace -> (
                  let ks =
                    Keeper_context_store.get_keeper ~keeper:name
                      m.keeper_context
                  in
                  match ks.trace_section with
                  | Keeper_context_store.Trace_context ->
                      Synced_snapshot
                        {
                          observer = m.freshness.observer;
                          observed_at =
                            latest_observed_at
                              [
                                observed_at_opt ks.turn_records;
                                observed_at_opt ks.next_request;
                                observed_at_opt ks.cache_outcome;
                              ];
                        }
                  | Keeper_context_store.Trace_tool_calls ->
                      Synced_snapshot
                        {
                          observer = m.freshness.observer;
                          observed_at =
                            latest_observed_at
                              [
                                observed_at_opt ks.tool_stats;
                                observed_at_opt ks.tool_calls;
                              ];
                        }
                  | Keeper_context_store.Trace_metrics_logs ->
                      Synced_snapshot
                        {
                          observer = m.freshness.observer;
                          observed_at =
                            latest_observed_at
                              [
                                observed_at_opt ks.metrics;
                                observed_at_opt ks.sandbox_logs;
                              ];
                        }
                  | Keeper_context_store.Trace_runtime ->
                      Synced_snapshot
                        {
                          observer = m.freshness.observer;
                          observed_at = observed_at_opt m.infra.runtime_trace;
                        })
              | Nav.Keeper_memory ->
                  Synced_snapshot
                    {
                      observer = m.freshness.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt
                              (Knowledge_store.memory_diff_for
                                 ~keeper:(Some name)
                                 ~window:m.knowledge.memory_diff_window
                                 m.knowledge);
                            observed_at_opt
                              (Knowledge_store.memory_os_internals_for
                                 ~keeper:name m.knowledge);
                          ];
                    }
              | Nav.Keeper_work_sandbox ->
                  Synced_snapshot
                    {
                      observer = m.freshness.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt m.work.planning;
                            observed_at_opt m.work.candle_ledger;
                            Infra_store.keeper_sandbox_read_for ~keeper:name m.infra
                            |> Infra_store.keeper_sandbox_detail |> Option.map snd;
                            observed_at_opt m.infra.sandboxes;
                          ];
                    }
              | Nav.Keeper_config ->
                  Synced_snapshot
                    {
                      observer = m.freshness.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt m.runtime.runtime_config_raw;
                            observed_at_opt m.config.schema;
                          ];
                    }
              | Nav.Keeper_identity ->
                  let ks =
                    Keeper_context_store.get_keeper ~keeper:name
                      m.keeper_context
                  in
                  Synced_snapshot
                    {
                      observer = m.freshness.observer;
                      observed_at =
                        latest_observed_at
                          [
                            observed_at_opt m.keeper_context.oauth_providers;
                            observed_at_opt ks.oauth_attached;
                            observed_at_opt ks.github_identity;
                          ];
                    })
          | None ->
              live_view ~allowed:fleet_allowed ~stream_name:"fleet/stream"
                ~freshness:m.freshness.fleet)
      | Nav.Work ->
          let observed_at =
            match m.work.active_tab with
            | Nav.Work_pipeline ->
                latest_observed_at
                  [
                    observed_at_opt (Work_store.goals_read m.work);
                    observed_at_opt m.work.planning;
                    observed_at_opt m.work.verifications;
                  ]
            | Nav.Work_tasks -> observed_at_opt m.work.planning
            | Nav.Work_schedules ->
                if is_zoomed_active m then
                  Option.bind m.work.schedule_history (fun (_, _, view) -> observed_at_opt view)
                else observed_at_opt m.work.schedule_page
            | Nav.Work_inbox ->
                latest_observed_at
                  [
                    observed_at_opt (Work_store.goals_read m.work);
                    observed_at_opt m.work.asks;
                    observed_at_opt m.work.tool_approvals;
                    observed_at_opt m.work.gate_pending;
                  ]
            | Nav.Work_candle_scorecard ->
                observed_at_opt m.work.candle_ledger
            | Nav.Work_harness -> observed_at_opt m.work.harness_health
          in
          Synced_snapshot { observer = m.freshness.observer; observed_at }
      | Nav.Knowledge -> (
          match m.knowledge.active_tab with
          | Nav.Knowledge_board ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.knowledge.active_thread;
                        observed_at_opt m.knowledge.board;
                      ];
                }
          | Nav.Knowledge_wiki ->
              let page_obs =
                Option.bind (Knowledge_store.selected_wiki_slug m.knowledge)
                  (fun slug ->
                    observed_at_opt (Knowledge_store.wiki_page_for ~slug m.knowledge))
              in
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [ observed_at_opt m.knowledge.wiki_index; page_obs ];
                }
          | Nav.Knowledge_artifacts ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.knowledge.artifacts;
                        observed_at_opt m.knowledge.active_artifact_detail;
                      ];
                }
          | Nav.Knowledge_memory ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.knowledge.world_memory;
                        observed_at_opt
                          (Knowledge_store.current_memory_diff m.knowledge);
                      ];
                })
      | Nav.Runtime -> (
          match m.runtime.active_tab with
          | Nav.Runtime_efficiency_spend ->
              live_view ~allowed:view_stream_allowed ~stream_name:"models/metrics"
                ~freshness:view_or_connecting
          | Nav.Runtime_tools_usage ->
              live_view ~allowed:view_stream_allowed ~stream_name:"tool-metrics"
                ~freshness:view_or_connecting
          | Nav.Runtime_quotas_credits ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.runtime.usage_history;
                        observed_at_opt m.runtime.usage_windows;
                        observed_at_opt m.runtime.runtime_resolved;
                      ];
                }
          | Nav.Runtime_failover_lanes ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.runtime.runtime_resolved;
                        observed_at_opt m.runtime.runtime_probe;
                      ];
                }
          | Nav.Runtime_fusion ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.runtime.fusion_runs;
                        observed_at_opt m.runtime.exact_lane_runs;
                      ];
                }
          | Nav.Runtime_connectors ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.runtime.connectors;
                        observed_at_opt m.runtime.mcp_clients;
                      ];
                }
          | Nav.Runtime_addons_browser ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.runtime.lane_addons;
                        observed_at_opt m.runtime.browser_lane;
                      ];
                })
      | Nav.Infra -> (
          match m.infra.active_tab with
          | Nav.Infra_activity_logs ->
              live_view ~allowed:view_stream_allowed ~stream_name:"logs/stream"
                ~freshness:view_or_connecting
          | Nav.Infra_sandboxes ->
              Synced_snapshot
                {
                  observer = m.freshness.observer;
                  observed_at = observed_at_opt m.infra.sandboxes;
                }
          | Nav.Infra_code ->
              Snapshot_only
                {
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.infra.code.open_file;
                        observed_at_opt m.infra.code.git_status;
                      ];
                }
          | Nav.Infra_repos_changes ->
              Snapshot_only
                {
                  observed_at =
                    latest_observed_at
                      [
                        observed_at_opt m.infra.repositories;
                        Option.bind m.infra.repo_activity
                          (fun (a : Infra_store.repo_activity) ->
                            observed_at_opt a.activity);
                      ];
                }))
  in
  if (not observer_allowed) && Rbac.is_authenticated m.auth_session then
    match base_mode with
    | Synced_snapshot { observed_at; _ } -> Snapshot_only { observed_at }
    | (Live_sse _ | Snapshot_only _) as mode -> mode
  else base_mode

let trimmed_nonempty_opt = function
  | None -> None
  | Some s ->
      let t = String.trim s in
      if String.equal t "" then None else Some t

let short_commit_opt commit_opt =
  match trimmed_nonempty_opt commit_opt with
  | None -> None
  | Some t ->
      if String.length t <= 8 then Some t else Some (String.sub t 0 8)

let format_version_tag raw_ver =
  let v = String.trim raw_ver in
  let len = String.length v in
  if len = 0 then ""
  else if Char.equal v.[0] 'v' || Char.equal v.[0] 'V' then v
  else "v" ^ v

let format_build_label ~version ~commit =
  let ver_tag = format_version_tag version in
  match (ver_tag, short_commit_opt commit) with
  | "", None -> ""
  | "", Some short -> short
  | v, None -> v
  | v, Some short -> Printf.sprintf "%s (%s)" v short

let effective_server_build (m : t) =
  let ver =
    match trimmed_nonempty_opt m.server_identity.observer_version with
    | Some _ as v -> v
    | None -> (
        match m.server_identity.health with
        | Some h -> trimmed_nonempty_opt (Some h.version)
        | None -> None)
  in
  let commit =
    match trimmed_nonempty_opt m.server_identity.observer_commit with
    | Some _ as c -> c
    | None -> (
        match m.server_identity.health with
        | Some h -> trimmed_nonempty_opt h.binary_commit
        | None -> None)
  in
  (ver, commit)

let tui_build_label m =
  format_build_label ~version:m.tui_version ~commit:m.tui_commit

let server_build_label m =
  let ver_opt, commit_opt = effective_server_build m in
  let version = match ver_opt with Some v -> v | None -> "" in
  let label = format_build_label ~version ~commit:commit_opt in
  if String.equal label "" then None else Some label

let build_commit_mismatch m =
  let _, server_commit = effective_server_build m in
  match (trimmed_nonempty_opt m.tui_commit, server_commit) with
  | Some tc, Some sc ->
      let a = String.lowercase_ascii tc in
      let b = String.lowercase_ascii sc in
      let la = String.length a in
      let lb = String.length b in
      if Int.equal la lb then not (String.equal a b)
      else
        let n = Int.min la lb in
        not (String.equal (String.sub a 0 n) (String.sub b 0 n))
  | (Some _ | None), (Some _ | None) -> false

let focused_artifact m = Knowledge_store.selected_artifact m.knowledge

type keeper_banner_row = {
  tone : Theme.status_token;
  glyph : Glyph.t;
  text : string;
}

let format_signed_due ~lang ~now_unix ts =
  if (not (Float.is_finite ts)) || ts <= 0.0 then
    Glyph.to_utf8 Glyph.Missing_absent
  else
    let delta = ts -. now_unix in
    if delta >= 0.0 then
      let dur = Format_val.format_duration_s delta in
      Say.resolve lang (Say.make ~ko:(dur ^ " 뒤") ~en:("in " ^ dur))
    else
      let dur = Format_val.format_duration_s (-.delta) in
      Say.resolve lang (Say.make ~ko:(dur ^ " 늦음") ~en:(dur ^ " late"))

let format_elapsed_age ~lang ~now_unix ts =
  if (not (Float.is_finite ts)) || ts <= 0.0 then
    Glyph.to_utf8 Glyph.Missing_absent
  else
    let dur = Format_val.format_duration_s (Float.max 0.0 (now_unix -. ts)) in
    Say.resolve lang (Say.make ~ko:(dur ^ " 전") ~en:(dur ^ " ago"))

(* The diagnostics of a keeper the roster says is failing. The server sends
   [failing_since] and [turn_failure_streak] only while a Running keeper has
   a failure observation, which is when its health reads failing. The roster
   health decides as the banner's "최근 실패" does, so a reading left over
   from a keeper that is paused or healthy again names nothing. *)
let failing_keeper_diagnostics ~name (m : t) =
  match Fleet_store.find_keeper ~name m.fleet with
  | None -> None
  | Some k -> (
      match (k.paused, k.health) with
      | ( false,
          ( Wire_fleet.Keeper_failing | Wire_fleet.Keeper_degraded
          | Wire_fleet.Keeper_recovering ) ) ->
          Fleet_store.diagnostics_for ~keeper:name m.fleet
      | ( true,
          ( Wire_fleet.Keeper_failing | Wire_fleet.Keeper_degraded
          | Wire_fleet.Keeper_recovering ) )
      | ( (true | false),
          ( Wire_fleet.Keeper_healthy | Wire_fleet.Keeper_working
          | Wire_fleet.Keeper_idle | Wire_fleet.Keeper_paused
          | Wire_fleet.Keeper_offline | Wire_fleet.Keeper_booting ) ) ->
          None)

let keeper_failing_since ~name (m : t) =
  Option.bind (failing_keeper_diagnostics ~name m)
    (fun (d : Wire_fleet.keeper_diagnostics) -> d.failing_since_unix)

(* The run of failed turns, read under the rule of [keeper_failing_since]. *)
let keeper_turn_failure_streak ~name (m : t) =
  Option.bind (failing_keeper_diagnostics ~name m)
    (fun (d : Wire_fleet.keeper_diagnostics) -> d.turn_failure_streak)

let keeper_diagnostic_banner ~name (m : t) : keeper_banner_row list =
  let lang = m.lang in
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let now_unix = m.freshness.last_wall_unix in
  let keeper_opt = Fleet_store.find_keeper ~name m.fleet in
  let is_runnable, is_unhealthy =
    match keeper_opt with
    | None -> (true, false)
    | Some k ->
        let runnable =
          (not k.paused)
          &&
          match k.health with
          | Wire_fleet.Keeper_paused | Wire_fleet.Keeper_offline -> false
          | Wire_fleet.Keeper_healthy
          | Wire_fleet.Keeper_working
          | Wire_fleet.Keeper_idle
          | Wire_fleet.Keeper_degraded
          | Wire_fleet.Keeper_recovering
          | Wire_fleet.Keeper_failing
          | Wire_fleet.Keeper_booting ->
              true
        in
        let unhealthy =
          runnable
          &&
          match k.health with
          | Wire_fleet.Keeper_failing
          | Wire_fleet.Keeper_degraded
          | Wire_fleet.Keeper_recovering ->
              true
          | Wire_fleet.Keeper_healthy
          | Wire_fleet.Keeper_working
          | Wire_fleet.Keeper_idle
          | Wire_fleet.Keeper_paused
          | Wire_fleet.Keeper_offline
          | Wire_fleet.Keeper_booting ->
              false
        in
        (runnable, unhealthy)
  in
  let diag = Fleet_store.diagnostics_for ~keeper:name m.fleet in
  let path_rest =
    Option.bind keeper_opt (fun k -> Fleet_store.path_rest_for ~keeper:k m.fleet)
  in
  let waiting_inv =
    Runtime_store.keeper_waiting_inventory_for ~keeper:name m.runtime
  in
  let line1_opt =
    match diag with
    | Some d when is_runnable -> (
        let blocker_parts =
          List.filter_map Fun.id
            [
              (* How long and how many times come first: the line is cut at
                 the pane's width, and the blocker summary after them can
                 carry a whole provider error message. *)
              Option.map
                (fun (streak : Wire_fleet.turn_failure_streak) ->
                  let turns =
                    say
                      ~ko:(Printf.sprintf "연속 실패 %d회" streak.count)
                      ~en:(Printf.sprintf "failed turns in a row: %d" streak.count)
                  in
                  match streak.since_unix with
                  | Some _ -> turns
                  (* A streak restored when the keeper was registered again:
                     the times beside it are not how long it has been
                     failing. *)
                  | None ->
                      turns ^ say ~ko:" (시작 시각 모름)" ~en:" (start not known)")
                (keeper_turn_failure_streak ~name m);
              Option.map
                (fun ts ->
                  say ~ko:"실패 시작 " ~en:"failing since "
                  ^ format_elapsed_age ~lang ~now_unix ts)
                (keeper_failing_since ~name m);
              Option.map
                (fun s ->
                  let sig_part =
                    match d.runtime_blocker_signature with
                    | Some sg -> " [" ^ sg ^ "]"
                    | None -> ""
                  in
                  say ~ko:"차단: " ~en:"Blocker: " ^ s ^ sig_part)
                d.runtime_blocker_summary;
              (if is_unhealthy then
                 Option.map
                   (fun c ->
                     let ago =
                       match d.last_failure_at_unix with
                       | Some ts ->
                           " (" ^ format_elapsed_age ~lang ~now_unix ts ^ ")"
                       | None -> ""
                     in
                     say ~ko:"최근 실패: " ~en:"Last fault: " ^ c ^ ago)
                   d.last_failure_cause
               else None);
              (if is_unhealthy then
                 match d.lane_failures with
                 | [] -> None
                 | first :: _ as xs ->
                     Some
                       (Printf.sprintf "%s %d (%s: %s)"
                          (say ~ko:"레인 실패" ~en:"Walk failures")
                          (List.length xs) first.runtime_id first.summary)
               else None);
            ]
        in
        match blocker_parts with
        | _ :: _ ->
            Some
              {
                tone = Theme.Status_critical;
                glyph = Glyph.Live_failing;
                text = String.concat " · " blocker_parts;
              }
        | [] -> None)
    | Some _ | None -> None
  in
  let line2_opt =
    let rest_part =
      match path_rest with
      | Some r ->
          let eta =
            match r.release_at_unix with
            | Some ts -> " (" ^ format_signed_due ~lang ~now_unix ts ^ ")"
            | None -> ""
          in
          Some
            (Printf.sprintf "%s %s%s"
               (say ~ko:"경로 휴식:" ~en:"Path rest:")
               r.runtime_id eta)
      | None -> None
    in
    let disp_part =
      match diag with
      | Some d when is_runnable -> (
          let actionable_disp =
            match d.operator_disposition with
            | Some (Wire_fleet.Disp_pass | Wire_fleet.Disp_skipped | Wire_fleet.Disp_user_cancelled)
            | None ->
                None
            | Some (Wire_fleet.Disp_actionable disp) ->
                let reason =
                  match d.operator_disposition_reason with
                  | Some r -> ": " ^ r
                  | None -> ""
                in
                Some (disp ^ reason)
          in
          match actionable_disp with
          | Some _ as a -> a
          | None -> (
              match d.next_action with
              | Some (Wire_fleet.Action_none | Wire_fleet.Action_direct_message)
              | None ->
                  None
              | Some (Wire_fleet.Action_other act) -> Some act))
      | Some _ | None -> None
    in
    let wait_part =
      match waiting_inv with
      | Some inv when inv.row_count > 0 ->
          let head =
            match inv.rows with
            | r :: _ ->
                let due =
                  match r.due_at with
                  | Some ts -> " " ^ format_signed_due ~lang ~now_unix ts
                  | None -> ""
                in
                Printf.sprintf " (%s: %s%s)" r.waiting_on r.what due
            | [] -> ""
          in
          Some
            (Printf.sprintf "%s %d%s" (say ~ko:"대기 큐" ~en:"Waiting")
               inv.row_count head)
      | Some _ | None -> None
    in
    let hitl_part =
      let keeper_attn =
        List.filter
          (fun (e : Attention.entry) ->
            Option.equal String.equal e.keeper (Some name))
          m.attention.items
      in
      match keeper_attn with
      | [] -> None
      | first :: _ as xs ->
          let short_title =
            Masc_tui_term.Grapheme.truncate_to_width ~max_width:24 first.title
          in
          Some
            (Printf.sprintf "%s %d (%s)"
               (say ~ko:"운영자 승인 대기" ~en:"HITL pending")
               (List.length xs) short_title)
    in
    let verif_part =
      let active_tasks =
        List.filter
          (fun (tk : Wire_work.task) ->
            match tk.status with
            | Wire_work.Claimed { assignee; _ }
            | Wire_work.InProgress { assignee; _ }
            | Wire_work.AwaitingVerification { assignee; _ } ->
                String.equal assignee name
            | Wire_work.Todo | Wire_work.Done _ | Wire_work.Cancelled _ -> false)
          (Work_store.tasks m.work)
      in
      let awaiting_n =
        List.fold_left
          (fun acc (tk : Wire_work.task) ->
            match tk.status with
            | Wire_work.AwaitingVerification _ -> acc + 1
            | Wire_work.Todo | Wire_work.Claimed _ | Wire_work.InProgress _
            | Wire_work.Done _ | Wire_work.Cancelled _ ->
                acc)
          0 active_tasks
      in
      let closed_task_ids =
        List.filter_map
          (fun (tk : Wire_work.task) ->
            match tk.status with
            | Wire_work.Done _ | Wire_work.Cancelled _ -> Some tk.id
            | Wire_work.Todo | Wire_work.Claimed _ | Wire_work.InProgress _
            | Wire_work.AwaitingVerification _ ->
                None)
          (Work_store.tasks m.work)
      in
      let active_task_ids =
        List.map (fun (tk : Wire_work.task) -> tk.id) active_tasks
      in
      let rejected_n =
        List.fold_left
          (fun acc (v : Wire_work.verification_request) ->
            let relevant =
              (not (List.exists (String.equal v.task_id) closed_task_ids))
              && (List.exists (String.equal v.task_id) active_task_ids
                  || String.equal v.submitted_by name)
            in
            if relevant && Wire_work.verification_outcome v = Verification_rejected
            then acc + 1 else acc)
          0 (match m.work.verifications with
             | Observed.Value { freshness = Observed.Fresh; data = { requests; coverage = { backlog_issue = None; _ } }; _ } ->
                 requests
             | Observed.Value { freshness = Observed.Fresh | Observed.Stale; _ } | Observed.Loading _ | Observed.Absent
             | Observed.Unreported | Observed.Failed _ -> [])
      in
      match (rejected_n, awaiting_n) with
      | r, a when r > 0 && a > 0 ->
          Some
            (say
               ~ko:(Printf.sprintf "검증 반려 %d · 대기 %d" r a)
               ~en:(Printf.sprintf "%d verify rejected · %d awaiting" r a))
      | r, _ when r > 0 ->
          Some
            (say ~ko:(Printf.sprintf "검증 반려 %d" r)
               ~en:(Printf.sprintf "%d verify rejected" r))
      | _, a when a > 0 ->
          Some
            (say ~ko:(Printf.sprintf "검증 대기 %d" a)
               ~en:(Printf.sprintf "%d awaiting verify" a))
      | _ -> None
    in
    let parts =
      List.filter_map Fun.id
        [ hitl_part; verif_part; rest_part; wait_part; disp_part ]
    in
    match parts with
    | [] -> None
    | _ :: _ ->
        Some
          {
            tone = Theme.Status_attention;
            glyph = Glyph.Live_paused;
            text = String.concat " · " parts;
          }
  in
  List.filter_map Fun.id [ line1_opt; line2_opt ]

let keeper_hero_height ~embedded ~tab ~has_keeper ~inner_h =
  if not has_keeper then 0
  else
    match tab with
    | Nav.Keeper_chat | Nav.Keeper_memory -> 0
    | Nav.Keeper_trace
    | Nav.Keeper_work_sandbox
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        if embedded then if inner_h >= 10 then 1 else 0
        else if inner_h >= 22 then 5
        else 0

let keeper_diagnostic_banner_height ~name ~avail_h (m : t) =
  if avail_h < 6 then 0
  else
    match keeper_diagnostic_banner ~name m with
    | [] -> 0
    | rows -> Int.min (List.length rows) (Int.max 1 (avail_h - 4))
