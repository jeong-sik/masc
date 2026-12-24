module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

type point2d = {
  x : float;
  y : float;
}

type snap_thresholds = {
  acquire_radius : float;
  release_radius : float;
  switch_margin : float;
}

let validate_thresholds ~acquire_radius ~release_radius ~switch_margin =
  if
    not
      (Float.is_finite acquire_radius
      && Float.is_finite release_radius
      && Float.is_finite switch_margin)
  then
    Error "snap thresholds must be finite floats"
  else if acquire_radius <= 0.0 then
    Error "acquire_radius must be strictly positive"
  else if release_radius < acquire_radius then
    Error "release_radius must be >= acquire_radius"
  else if switch_margin <= 0.0 then
    Error "switch_margin must be strictly positive"
  else if switch_margin > release_radius then
    Error "switch_margin must be <= release_radius"
  else
    Ok { acquire_radius; release_radius; switch_margin }

let distance_2d (a : point2d) (b : point2d) =
  Float.hypot (a.x -. b.x) (a.y -. b.y)

type utility_decl = {
  id : FC.slug;
  kind : FC.utility_kind;
  gate_expr : string option;
}

type walk_decl = { walk_id : FC.slug }

type addon_catalog_entry = {
  run_id : string;
  installation_id : string;
  outputs : string list;
  actions : string list;
  supports_refresh : bool;
}

type patch_context = {
  patch_id : string;
  is_admin : bool;
  operator_authority : bool;
  utilities : utility_decl list;
  walks : walk_decl list;
  mounted : FC.module_addr list;
  bays : BL.bay_pin list;
  cables : BL.cable_edge list;
  peer_patches : FC.patch_edges list;
  addon_catalog : addon_catalog_entry list;
  known_keepers : string list;
  known_groups : FC.slug list;
  known_goals : string list;
  known_fusions : FC.slug list;
  known_sub_boards : FC.slug list;
  known_schedules : string list;
  known_tools : string list;
}

type module_template =
  | Tpl_keeper
  | Tpl_group
  | Tpl_goal
  | Tpl_fusion
  | Tpl_board
  | Tpl_schedule
  | Tpl_addon
  | Tpl_tool
  | Tpl_utility_gate
  | Tpl_utility_switch

let module_template_to_string = function
  | Tpl_keeper -> "keeper"
  | Tpl_group -> "group"
  | Tpl_goal -> "goal"
  | Tpl_fusion -> "fusion"
  | Tpl_board -> "board"
  | Tpl_schedule -> "schedule"
  | Tpl_addon -> "addon"
  | Tpl_tool -> "tool"
  | Tpl_utility_gate -> "utility_gate"
  | Tpl_utility_switch -> "utility_switch"

let template_is_output_only = function
  | Tpl_goal | Tpl_board | Tpl_schedule | Tpl_tool -> true
  | Tpl_keeper
  | Tpl_group
  | Tpl_fusion
  | Tpl_addon
  | Tpl_utility_gate
  | Tpl_utility_switch ->
      false

type drag_subject =
  | Drag_module_bound of FC.module_addr
  | Drag_module_template of module_template
  | Drag_cable_from_jack of FC.out_jack
  | Drag_cable_from_card of FC.module_addr

type snap_target =
  | Snap_bay_gap of { insert_index : int }
  | Snap_bay_slot of { bay_index : int; slot_index : int }
  | Snap_cable_splice of { cable_id : string }
  | Snap_in_jack of FC.in_jack
  | Snap_in_card of FC.module_addr

let snap_target_key = function
  | Snap_bay_gap { insert_index } -> Printf.sprintf "gap:%d" insert_index
  | Snap_bay_slot { bay_index; slot_index } ->
      Printf.sprintf "slot:%d:%d" bay_index slot_index
  | Snap_cable_splice { cable_id } ->
      Printf.sprintf "splice:%d:%s" (String.length cable_id) cable_id
  | Snap_in_jack j -> "in_jack:" ^ FC.in_jack_to_string j
  | Snap_in_card a -> "in_card:" ^ FC.module_addr_to_string a

let equal_snap_target a b =
  String.equal (snap_target_key a) (snap_target_key b)

type refusal_reason =
  | Refuse_output_only_target of string
  | Refuse_no_compatible_ports of string
  | Refuse_incompatible_payload_refs of string
  | Refuse_operator_authority_required of string
  | Refuse_turnless_cycle of FC.cycle_error list
  | Refuse_out_of_bounds_dock of string
  | Refuse_invalid_patch_layout of BL.layout_error
  | Refuse_cable_not_found of string
  | Refuse_duplicate_cable of string
  | Refuse_invalid_subject_target_pair of string

let refusal_reason_to_string = function
  | Refuse_output_only_target detail -> "output-only target: " ^ detail
  | Refuse_no_compatible_ports detail -> "no compatible ports: " ^ detail
  | Refuse_incompatible_payload_refs detail ->
      "incompatible payload refs: " ^ detail
  | Refuse_operator_authority_required detail ->
      "operator authority required: " ^ detail
  | Refuse_turnless_cycle errs ->
      "turnless cycle: "
      ^ String.concat "; " (List.map FC.cycle_error_to_string errs)
  | Refuse_out_of_bounds_dock detail -> "out-of-bounds dock: " ^ detail
  | Refuse_invalid_patch_layout err ->
      "invalid patch layout: " ^ BL.layout_error_to_string err
  | Refuse_cable_not_found id -> Printf.sprintf "cable '%s' not found" id
  | Refuse_duplicate_cable detail -> "duplicate cable: " ^ detail
  | Refuse_invalid_subject_target_pair detail ->
      "invalid drag target: " ^ detail

type snap_candidate = {
  target : snap_target;
  anchor : point2d;
}

type sticky_latch = {
  target : snap_target;
  anchor : point2d;
  distance : float;
}

type snap_resolution =
  | Snap_free
  | Snap_latched of sticky_latch
  | Snap_near_refused of {
      target : snap_target;
      distance : float;
      reason : refusal_reason;
    }

type intake_option = {
  key : string;
  label : string;
}

type intake_question_kind =
  | Q_ident of { placeholder : string; suggestions : string list }
  | Q_slug of { placeholder : string; suggestions : string list }
  | Q_select_one of { options : intake_option list; default_key : string option }
  | Q_positive_int of { min_value : int; default_value : int }
  | Q_string_list of { min_items : int; default_items : string list }
  | Q_bool of { default_value : bool }
  | Q_confirm_operator_authority of { detail : string }

type intake_question = {
  field_id : string;
  prompt_ko : string;
  required : bool;
  kind : intake_question_kind;
}

type intake_answer =
  | Ans_string of string
  | Ans_int of int
  | Ans_bool of bool
  | Ans_string_list of string list

type committed_cable_meta = {
  cable : BL.cable_edge;
  wake : FC.wake_mode;
  exclude_actor : bool;
}

type dock_commit = {
  operator_authority : bool;
  utilities : utility_decl list;
  mounted : FC.module_addr list;
  bays : BL.bay_pin list;
  cables : BL.cable_edge list;
  added_cables : committed_cable_meta list;
  removed_cable_ids : string list;
  focus_module : FC.module_addr option;
  layout : BL.rack_layout;
}

type intake_error =
  | Missing_required_answer of string
  | Invalid_answer of { field_id : string; detail : string }
  | Commit_refused of refusal_reason
  | Layout_failed of BL.layout_error
  | No_active_intake_session
  | No_latched_target

let intake_error_to_string = function
  | Missing_required_answer fid ->
      Printf.sprintf "missing required answer for '%s'" fid
  | Invalid_answer { field_id; detail } ->
      Printf.sprintf "invalid answer for '%s': %s" field_id detail
  | Commit_refused reason -> refusal_reason_to_string reason
  | Layout_failed err -> BL.layout_error_to_string err
  | No_active_intake_session -> "no active sticky intake session"
  | No_latched_target -> "no sticky latched target to drop onto"

type session_state =
  | Session_idle
  | Session_dragging of {
      subject : drag_subject;
      latch : sticky_latch option;
      last_refused : (snap_target * float * refusal_reason) option;
    }
  | Session_awaiting_intake of {
      subject : drag_subject;
      latch : sticky_latch;
      questions : intake_question list;
      draft_answers : (string * intake_answer) list;
    }

type drop_outcome =
  | Drop_no_target
  | Drop_committed of dock_commit
  | Drop_awaiting_intake of {
      latch : sticky_latch;
      questions : intake_question list;
    }

(* ------------------------------------------------------------------------- *)
(* Internal catalog, cycle, feedback & port option helpers                   *)
(* ------------------------------------------------------------------------- *)

let utility_pairs_of (utilities : utility_decl list) =
  List.map (fun (u : utility_decl) -> (u.id, u.kind)) utilities

let find_utility_decl (utilities : utility_decl list) (uid : FC.slug) =
  List.find_opt (fun (u : utility_decl) -> FC.equal_slug u.id uid) utilities

let walk_ids_of (walks : walk_decl list) =
  List.map (fun (w : walk_decl) -> w.walk_id) walks

let declares_walk (ctx : patch_context) (wid : FC.slug) =
  List.exists (fun (w : walk_decl) -> FC.equal_slug w.walk_id wid) ctx.walks

let find_addon_entry (ctx : patch_context) ~run_id ~installation_id =
  List.find_opt
    (fun (e : addon_catalog_entry) ->
      String.equal e.run_id run_id
      && String.equal e.installation_id installation_id)
    ctx.addon_catalog

let find_cable (cables : BL.cable_edge list) cable_id =
  List.find_opt
    (fun (c : BL.cable_edge) -> String.equal c.BL.id cable_id)
    cables

let can_use_operator_ports (ctx : patch_context) = ctx.is_admin

(* The dock does not know whose Keeper a card is, so a port that takes a
   vouching patch is an operator port here: an operator's patch vouches for
   every Keeper. *)
let is_operator_port port =
  match FC.port_authority port with
  | FC.Vouching_patch | FC.Operator_patch -> true
  | FC.Any_patch -> false

(* Where a card sits on the cable its jacks are offered for. *)
type cable_place =
  | In_a_splice
      (** The card is put into a cable it neither starts nor ends: the cable
          wakes it, and it passes on the end of that turn. *)
  | At_an_end_facing of FC.module_addr
      (** A cable is drawn between the card and this module, the one at the
          cable's other end. *)

(* A Keeper's connector path: its connector messages to its own connector turn, and the
   turn's answers to its own guests (RFC
   connector-requests-and-human-approval §3.1, §3.2). So a guest
   jack is offered only on a cable from a Keeper card back to the same card.
   Both inputs are operator ports here ([is_operator_port]), so a patch the
   caller cannot give operator authority is offered none of the four jacks.
   A connector path opens no turn that a splice could pass on. Which of the four
   a cable pairs is judged when the patch is saved. *)
let offers_connector_path ~(place : cable_place) (ctx : patch_context)
    (keeper_card : FC.module_addr) =
  match place with
  | In_a_splice -> false
  | At_an_end_facing other ->
      FC.equal_module_addr other keeper_card && can_use_operator_ports ctx

let default_wake_of_in_port = function
  | FC.In_group_broadcast -> FC.Wake_at_tick
  | FC.In_keeper_inbox
  | FC.In_group_dispatch_one
  | FC.In_group_route_owner
  | FC.In_group_quorum _
  | FC.In_fusion_deliberate
  | FC.In_addon_refresh
  | FC.In_addon_act _
  | FC.In_utility_trigger
  | FC.In_walk_run
  | FC.In_connector_turn | FC.In_connector_reply ->
      FC.Wake_now

let default_exclude_of_in_port ~is_feedback = function
  | FC.In_group_dispatch_one -> true
  | FC.In_keeper_inbox
  | FC.In_group_route_owner
  | FC.In_group_broadcast
  | FC.In_group_quorum _
  | FC.In_fusion_deliberate
  | FC.In_addon_refresh
  | FC.In_addon_act _
  | FC.In_utility_trigger
  | FC.In_walk_run
  | FC.In_connector_turn | FC.In_connector_reply ->
      is_feedback

let is_undeclared_switch_branch = function
  | FC.Undeclared_switch_branch _ -> true
  | FC.Empty_identifier _
  | FC.Invalid_identifier _
  | FC.Incompatible_module_port _
  | FC.Invalid_quorum _
  | FC.Undeclared_utility _
  | FC.Undeclared_walk _
  | FC.Disjoint_payload_refs _ ->
      false

let check_cycles_with_edges (ctx : patch_context) candidate_edges =
  let current_entry : FC.patch_edges =
    { FC.patch_id = ctx.patch_id; FC.edges = candidate_edges }
  in
  let peers =
    List.filter
      (fun (p : FC.patch_edges) -> not (String.equal p.FC.patch_id ctx.patch_id))
      ctx.peer_patches
  in
  match FC.validate_turnless_cycles (current_entry :: peers) with
  | Ok () -> Ok ()
  | Error errs -> Error (Refuse_turnless_cycle errs)

let check_payload_refs (from_j : FC.out_jack) (to_j : FC.in_jack) =
  match FC.validate_cable_payload_refs from_j to_j with
  | Ok () -> Ok ()
  | Error err ->
      Error (Refuse_incompatible_payload_refs (FC.jack_error_to_string err))

let validate_cable_jacks ~utilities ~walks (from_j : FC.out_jack)
    (to_j : FC.in_jack) =
  match FC.validate_out_jack ~utilities ~walks from_j with
  | Error errs ->
      Error
        (Refuse_no_compatible_ports
           (String.concat "; " (List.map FC.jack_error_to_string errs)))
  | Ok () -> (
      match FC.validate_in_jack ~utilities ~walks to_j with
      | Error errs ->
          Error
            (Refuse_no_compatible_ports
               (String.concat "; " (List.map FC.jack_error_to_string errs)))
      | Ok () -> check_payload_refs from_j to_j)

let module_edges_of_cables (cables : BL.cable_edge list) =
  List.map
    (fun (c : BL.cable_edge) ->
      (c.BL.from_jack.FC.owner, c.BL.to_jack.FC.target))
    cables

let has_directed_path ~(cables : BL.cable_edge list) ~start ~goal =
  if FC.equal_module_addr start goal then
    true
  else
    let visited = ref [ start ] in
    let is_visited a = List.exists (FC.equal_module_addr a) !visited in
    let q : FC.module_addr Queue.t = Queue.create () in
    Queue.push start q;
    let found = ref false in
    while (not !found) && not (Queue.is_empty q) do
      let cur = Queue.take q in
      List.iter
        (fun (c : BL.cable_edge) ->
          if FC.equal_module_addr c.BL.from_jack.FC.owner cur then
            let nxt = c.BL.to_jack.FC.target in
            if FC.equal_module_addr nxt goal then
              found := true
            else if not (is_visited nxt) then (
              visited := nxt :: !visited;
              Queue.push nxt q))
        cables
    done;
    !found

(* A drawn cable names no reviewer, so the ports are compared as written: a
   reviewed answer cable is already the cable between its two jacks. *)
let cable_exists (cables : BL.cable_edge list) (from_j : FC.out_jack)
    (to_j : FC.in_jack) =
  let from_port = FC.port_as_written from_j.FC.port in
  List.exists
    (fun (c : BL.cable_edge) ->
      FC.equal_module_addr c.BL.from_jack.FC.owner from_j.FC.owner
      && FC.equal_out_port
           (FC.port_as_written c.BL.from_jack.FC.port)
           from_port
      && FC.equal_module_addr c.BL.to_jack.FC.target to_j.FC.target
      && FC.equal_in_port c.BL.to_jack.FC.port to_j.FC.port)
    cables

let check_out_options : intake_option list =
  let opt p label = { key = FC.out_port_to_string p; label } in
  [
    opt FC.Out_check_passed "검사 통과 (check_passed)";
    opt FC.Out_check_failed "검사 실패 (check_failed)";
    opt FC.Out_check_stopped "검사 멈춤 (check_stopped)";
    opt FC.Out_check_invalid "검사 판정 없음 (check_invalid)";
  ]

let group_out_options : intake_option list =
  let opt p label = { key = FC.out_port_to_string p; label } in
  [
    opt FC.Out_task_submitted "작업 제출 (task_submitted)";
    opt FC.Out_task_created "작업 생성 (task_created)";
    opt FC.Out_verdict_approved "검증 승인 (verdict_approved)";
    opt FC.Out_verdict_rejected "검증 반려 (verdict_rejected)";
    opt FC.Out_verdict_stopped "결함이 줄지 않은 반려 (verdict_stopped)";
    opt FC.Out_turn_closed "턴 종료 (turn_closed)";
    opt FC.Out_approval_requested "도구 승인 요청 (approval_requested)";
    opt FC.Out_approval_approved "도구 승인 허용 (approval_approved)";
    opt FC.Out_approval_rejected "도구 승인 거절 (approval_rejected)";
    opt FC.Out_group_all_idle "전원 대기 (all_idle)";
  ]
  @ check_out_options

(* The parser and layout still accept a saved wire from a tool's call port.
   Nothing produces that event: a tool run is heard at its result. *)
let legacy_output ({ owner; port } : FC.out_jack) =
  match owner with
  | FC.Mod_tool _ -> FC.equal_out_port port FC.Out_tool_called
  | FC.Mod_board _ | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _
  | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_schedule _
  | FC.Mod_addon _ | FC.Mod_utility _ | FC.Mod_walk _ -> false

let candidate_out_options ~(place : cable_place) (ctx : patch_context)
    (addr : FC.module_addr) : intake_option list =
  let opt p label = { key = FC.out_port_to_string p; label } in
  match addr with
  | FC.Mod_keeper (_ : string) -> (
      match place with
      | In_a_splice -> [ opt FC.Out_turn_closed "턴 종료 (turn_closed)" ]
      | At_an_end_facing (_ : FC.module_addr) ->
        [
          opt FC.Out_turn_closed "턴 종료 (turn_closed)";
          opt FC.Out_task_submitted "작업 제출 (task_submitted)";
          opt FC.Out_task_created "작업 생성 (task_created)";
          opt FC.Out_verdict_approved "검증 승인 (verdict_approved)";
          opt FC.Out_verdict_rejected "검증 반려 (verdict_rejected)";
          opt FC.Out_verdict_stopped "결함이 줄지 않은 반려 (verdict_stopped)";
          opt FC.Out_approval_requested "도구 승인 요청 (approval_requested)";
          opt FC.Out_approval_approved "도구 승인 허용 (approval_approved)";
          opt FC.Out_approval_rejected "도구 승인 거절 (approval_rejected)";
        ]
        @ check_out_options
        (* Last, so the output a Keeper card offers first stays the end of
           its turn. *)
        @
        if offers_connector_path ~place ctx addr then
          [
            opt FC.Out_connector_message "손님 메시지 (connector_message)";
            opt FC.Out_owner_mention "주인을 부른 채널 글 (owner_mention)";
            opt (FC.Out_connector_answer { review = None }) "손님 답 (connector_answer)";
          ]
        else [])
  | FC.Mod_group _ -> group_out_options
  | FC.Mod_goal _ ->
      [
        opt FC.Out_goal_phase_changed "단계 변경 (phase_changed)";
        opt FC.Out_goal_executing "실행으로 돌아옴 (executing)";
        opt FC.Out_goal_verifying "검증 진입 (verifying)";
        opt FC.Out_goal_awaiting_confirmation "사람 확인 대기 (awaiting_confirmation)";
        opt FC.Out_goal_completed "목표 완료 (completed)";
        opt FC.Out_goal_blocked "차단 (blocked)";
        opt FC.Out_goal_paused "일시정지 (paused)";
        opt FC.Out_goal_dropped "취소 (dropped)";
        opt FC.Out_goal_criterion_reviewed "성공조건 심사 (criterion_reviewed)";
      ]
  | FC.Mod_tasks ->
      [
        opt FC.Out_task_submitted "작업 제출 (task_submitted)";
        opt FC.Out_task_created "작업 생성 (task_created)";
        opt FC.Out_task_claimed "작업 맡음 (task_claimed)";
        opt FC.Out_task_started "작업 시작 (task_started)";
        opt FC.Out_task_done "작업 완료 (task_done)";
        opt FC.Out_task_cancelled "작업 취소 (task_cancelled)";
      ]
  | FC.Mod_verifier ->
      [
        opt FC.Out_verdict_approved "검증 승인 (verdict_approved)";
        opt FC.Out_verdict_rejected "검증 반려 (verdict_rejected)";
        opt FC.Out_verdict_stopped "결함이 줄지 않은 반려 (verdict_stopped)";
      ]
  | FC.Mod_fusion _ -> (
      match place with
      | In_a_splice -> [ opt FC.Out_fusion_settled "심의 확정 (settled)" ]
      | At_an_end_facing (_ : FC.module_addr) ->
        [
          opt FC.Out_fusion_settled "심의 확정 (settled)";
          opt FC.Out_fusion_degraded "심의 저하 (degraded)";
        ])
  | FC.Mod_board _ ->
      [
        opt FC.Out_board_post_published "게시글 발행 (post_published)";
        opt FC.Out_board_comment_published "댓글 발행 (comment_published)";
        opt FC.Out_board_upvoted "추천 (upvoted)";
      ]
  | FC.Mod_schedule _ ->
      [
        opt FC.Out_schedule_tick "스케줄 틱 (tick)";
        opt FC.Out_all "전체 출력 (all)";
      ]
  | FC.Mod_addon { run_id; installation_id } -> (
      match find_addon_entry ctx ~run_id ~installation_id with
      | None -> [ opt FC.Out_all "전체 출력 (all)" ]
      | Some entry ->
          let outs =
            List.map (fun o -> opt (FC.Out_addon_output o) ("출력: " ^ o)) entry.outputs
          in
          let acts =
            List.map
              (fun a ->
                opt (FC.Out_addon_action_completed a) ("액션 완료: " ^ a))
              entry.actions
          in
          (match outs @ acts with
          | [] -> [ opt FC.Out_all "전체 출력 (all)" ]
          | xs -> xs))
  | FC.Mod_tool _ ->
      [
        opt FC.Out_tool_succeeded "호출 성공 (succeeded)";
        opt FC.Out_tool_failed "호출 실패 (failed)";
      ]
  | FC.Mod_utility uid -> (
      match find_utility_decl ctx.utilities uid with
      | None -> []
      | Some { kind = FC.Util_gate | FC.Util_fusion_seat; _ } ->
          [ opt FC.Out_utility_fire "통과 (fire)" ]
      | Some { kind = FC.Util_switch branches; _ } ->
          List.map
            (fun br -> opt (FC.Out_switch_branch br) ("분기: " ^ br))
            branches)
  | FC.Mod_walk wid ->
      if declares_walk ctx wid then
        [
          opt FC.Out_walk_answered "답함 (answered)";
          opt FC.Out_walk_blocked "검토에서 막힘 (blocked)";
          opt FC.Out_walk_failed "실패 (failed)";
        ]
      else []


type in_candidates_result =
  | In_output_only
  | In_blocked_by_authority
  | In_empty
  | In_available of {
      options : intake_option list;
      default_key : string option;
      has_operator_option : bool;
      is_group : bool;
    }

let candidate_in_options ~(place : cable_place) (ctx : patch_context)
    (addr : FC.module_addr) =
  let in_opt p label = { key = FC.in_port_to_string p; label } in
  match addr with
  | FC.Mod_keeper (_ : string) ->
      let connector_path =
        if offers_connector_path ~place ctx addr then
          [
            in_opt FC.In_connector_turn "손님 턴 (connector_turn)";
            in_opt FC.In_connector_reply "손님에게 답장 (connector_reply)";
          ]
        else []
      in
      In_available
        {
          options = { key = "inbox"; label = "받은함 (inbox)" } :: connector_path;
          default_key = Some "inbox";
          has_operator_option = not (List.is_empty connector_path);
          is_group = false;
        }
  | FC.Mod_group _ ->
      In_available
        {
          options =
            [
              { key = "dispatch_one"; label = "구성원 1명 (dispatch_one)" };
              { key = "route_owner"; label = "원 작성자 (route_owner)" };
              { key = "broadcast"; label = "그룹 전체 (broadcast)" };
              { key = "quorum"; label = "k명 합동 (quorum:k)" };
            ];
          default_key = Some "dispatch_one";
          has_operator_option = false;
          is_group = true;
        }
  | FC.Mod_fusion _ ->
      if can_use_operator_ports ctx then
        In_available
          {
            options =
              [ { key = "deliberate"; label = "패널+심판 심의 (deliberate)" } ];
            default_key = Some "deliberate";
            has_operator_option = true;
            is_group = false;
          }
      else
        In_blocked_by_authority
  | FC.Mod_addon { run_id; installation_id } -> (
      let entry = find_addon_entry ctx ~run_id ~installation_id in
      let include_refresh =
        match entry with
        | None -> true
        | Some e -> e.supports_refresh
      in
      let base =
        if include_refresh then
          [ { key = "refresh"; label = "관측 새로고침 (refresh)" } ]
        else []
      in
      let declared_acts =
        match entry with
        | None -> []
        | Some e -> e.actions
      in
      let act_opts =
        if can_use_operator_ports ctx then
          List.map
            (fun a -> { key = "act:" ^ a; label = "액션 실행: " ^ a })
            declared_acts
        else []
      in
      match base @ act_opts with
      | [] ->
          if (not (can_use_operator_ports ctx)) && declared_acts <> [] then
            In_blocked_by_authority
          else In_empty
      | first :: _ as options ->
          In_available
            {
              options;
              default_key = Some first.key;
              has_operator_option = act_opts <> [];
              is_group = false;
            })
  | FC.Mod_utility uid -> (
      match find_utility_decl ctx.utilities uid with
      | None -> In_empty
      | Some { kind = FC.Util_gate | FC.Util_switch _ | FC.Util_fusion_seat; _ } ->
          In_available
            {
              options = [ { key = "trigger"; label = "입력 (trigger)" } ];
              default_key = Some "trigger";
              has_operator_option = false;
              is_group = false;
            })
  | FC.Mod_walk wid ->
      if not (declares_walk ctx wid) then In_empty
      else if can_use_operator_ports ctx then
        In_available
          {
            options = [ in_opt FC.In_walk_run "실행 (run)" ];
            default_key = Some (FC.in_port_to_string FC.In_walk_run);
            has_operator_option = true;
            is_group = false;
          }
      else In_blocked_by_authority
  | FC.Mod_goal _
  | FC.Mod_tasks
  | FC.Mod_verifier
  | FC.Mod_board _
  | FC.Mod_schedule _
  | FC.Mod_tool _ ->
      In_output_only

let baseline_layout (ctx : patch_context) =
  BL.compute ~mounted:ctx.mounted ~bays:ctx.bays ~cables:ctx.cables ()

let concrete_out_jacks ~(place : cable_place) (ctx : patch_context)
    (src_addr : FC.module_addr) : FC.out_jack list =
  candidate_out_options ~place ctx src_addr
  |> List.filter_map (fun (o : intake_option) ->
         match
           FC.parse_out_jack
             (Printf.sprintf "%s.out.%s"
                (FC.module_addr_to_string src_addr)
                o.key)
         with
         | Ok j -> Some j
         | Error _ -> None)

type card_in_jacks =
  | Card_in_polyphonic_group
  | Card_in_finite of FC.in_jack list

let concrete_card_in_jacks ~(place : cable_place) (ctx : patch_context)
    (dst_addr : FC.module_addr) : card_in_jacks =
  match dst_addr with
  | FC.Mod_group _ -> Card_in_polyphonic_group
  | FC.Mod_keeper (_ : string) ->
      let connector_path =
        if offers_connector_path ~place ctx dst_addr then
          [
            { FC.target = dst_addr; FC.port = FC.In_connector_turn };
            { FC.target = dst_addr; FC.port = FC.In_connector_reply };
          ]
        else []
      in
      Card_in_finite
        ({ FC.target = dst_addr; FC.port = FC.In_keeper_inbox } :: connector_path)
  | FC.Mod_fusion _ ->
      if can_use_operator_ports ctx then
        Card_in_finite
          [ { FC.target = dst_addr; FC.port = FC.In_fusion_deliberate } ]
      else
        Card_in_finite []
  | FC.Mod_addon { run_id; installation_id } ->
      let entry = find_addon_entry ctx ~run_id ~installation_id in
      let include_refresh =
        match entry with
        | None -> true
        | Some e -> e.supports_refresh
      in
      let base =
        if include_refresh then [ { FC.target = dst_addr; FC.port = FC.In_addon_refresh } ]
        else []
      in
      let acts =
        if can_use_operator_ports ctx then
          match entry with
          | None -> []
          | Some e ->
              List.map
                (fun a -> { FC.target = dst_addr; FC.port = FC.In_addon_act a })
                e.actions
        else
          []
      in
      Card_in_finite (base @ acts)
  | FC.Mod_utility uid -> (
      match find_utility_decl ctx.utilities uid with
      | None -> Card_in_finite []
      | Some { kind = FC.Util_gate | FC.Util_switch _ | FC.Util_fusion_seat; _ } ->
          Card_in_finite
            [ { FC.target = dst_addr; FC.port = FC.In_utility_trigger } ])
  | FC.Mod_walk wid ->
      if declares_walk ctx wid && can_use_operator_ports ctx then
        Card_in_finite [ { FC.target = dst_addr; FC.port = FC.In_walk_run } ]
      else Card_in_finite []
  | FC.Mod_goal _
  | FC.Mod_tasks
  | FC.Mod_verifier
  | FC.Mod_board _
  | FC.Mod_schedule _
  | FC.Mod_tool _ ->
      Card_in_finite []

(* Group cards and unbound splice templates have no concrete input jack
   yet, so check the schedule's destination before opening their intake. *)
let keeper_inbox_required =
  Refuse_no_compatible_ports "connect a schedule output directly to its Keeper's inbox"

let check_candidate_cable_pairs ~(cables : BL.cable_edge list)
    ~(out_jacks : FC.out_jack list) ~(card_ins : card_in_jacks) :
    (unit, refusal_reason) result =
  match card_ins with
  | Card_in_polyphonic_group -> (
      match out_jacks with
      | [] -> Error (Refuse_no_compatible_ports "no output ports")
      | outputs when List.for_all FC.requires_keeper_inbox outputs -> Error keeper_inbox_required
      | _ :: _ -> Ok ())
  | Card_in_finite in_jacks -> (
      let pairs =
        List.concat_map
          (fun out_j -> List.map (fun in_j -> (out_j, in_j)) in_jacks)
          out_jacks
      in
      match pairs with
      | [] -> Error (Refuse_no_compatible_ports "no compatible port pairs")
      | (first_out, first_in) :: _ -> (
          let payload_ok =
            List.filter
              (fun (o, i) -> Result.is_ok (FC.validate_cable_payload_refs o i))
              pairs
          in
          match payload_ok with
          | [] -> (
              match check_payload_refs first_out first_in with
              | Error r -> Error r
              | Ok () ->
                  Error
                    (Refuse_incompatible_payload_refs "disjoint payload refs"))
          | (ok_out, ok_in) :: _ -> (
              let non_dup =
                List.filter
                  (fun (o, i) -> not (cable_exists cables o i))
                  payload_ok
              in
              match non_dup with
              | _ :: _ -> Ok ()
              | [] ->
                  Error
                    (Refuse_duplicate_cable
                       (Printf.sprintf "%s -> %s"
                          (FC.out_jack_to_string ok_out)
                          (FC.in_jack_to_string ok_in))))))

(* An option's key is the port name its card's jack parses from, so the port
   itself says whether it takes operator authority. A key that names no port
   alone (a group's [quorum], which needs its count) is no operator port. *)
let option_is_operator (dst_addr : FC.module_addr) (o : intake_option) =
  match
    FC.parse_in_jack
      (Printf.sprintf "%s.in.%s" (FC.module_addr_to_string dst_addr) o.key)
  with
  | Ok in_j -> is_operator_port in_j.FC.port
  | Error _ -> false

let filter_in_options_for_out ~(cables : BL.cable_edge list)
    (out_j : FC.out_jack) (dst_addr : FC.module_addr)
    (options : intake_option list) (default_key : string option) =
  let keep (o : intake_option) =
    if String.equal o.key "quorum" then
      true
    else
      let raw =
        Printf.sprintf "%s.in.%s" (FC.module_addr_to_string dst_addr) o.key
      in
      match FC.parse_in_jack raw with
      | Error _ -> false
      | Ok in_j ->
          Result.is_ok (FC.validate_cable_payload_refs out_j in_j)
          && not (cable_exists cables out_j in_j)
  in
  let filtered = List.filter keep options in
  let next_default =
    match default_key with
    | Some dk
      when List.exists
             (fun (o : intake_option) -> String.equal o.key dk)
             filtered ->
        Some dk
    | Some _ | None -> (
        match filtered with
        | first :: _ -> Some first.key
        | [] -> None)
  in
  (filtered, next_default)

let filter_out_options_for_in ~(cables : BL.cable_edge list)
    (src_addr : FC.module_addr) (in_j : FC.in_jack)
    (options : intake_option list) =
  let keep (o : intake_option) =
    let raw =
      Printf.sprintf "%s.out.%s" (FC.module_addr_to_string src_addr) o.key
    in
    match FC.parse_out_jack raw with
    | Error _ -> false
    | Ok out_j ->
        Result.is_ok (FC.validate_cable_payload_refs out_j in_j)
        && not (cable_exists cables out_j in_j)
  in
  List.filter keep options

let splice_feedback_flags ~(cables : BL.cable_edge list) ~cable_id
    ~(orig : BL.cable_edge) (addr : FC.module_addr) =
  let kept =
    List.filter
      (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
      cables
  in
  let dummy_out : BL.cable_edge =
    {
      BL.id = "__splice_out";
      BL.from_jack = { FC.owner = addr; FC.port = FC.Out_all };
      BL.to_jack = orig.BL.to_jack;
    }
  in
  let dummy_in : BL.cable_edge =
    {
      BL.id = "__splice_in";
      BL.from_jack = orig.BL.from_jack;
      BL.to_jack = { FC.target = addr; FC.port = FC.In_keeper_inbox };
    }
  in
  let in_fb =
    has_directed_path ~cables:(dummy_out :: kept) ~start:addr
      ~goal:orig.BL.from_jack.FC.owner
  in
  let out_fb =
    has_directed_path ~cables:(dummy_in :: kept)
      ~start:orig.BL.to_jack.FC.target ~goal:addr
  in
  (in_fb, out_fb)

let splice_feedback_default_wake ~(orig : BL.cable_edge) ~in_fb ~out_fb =
  if out_fb && not in_fb then
    default_wake_of_in_port orig.BL.to_jack.FC.port
  else
    FC.Wake_now

(* ------------------------------------------------------------------------- *)
(* Compatibility & Schmitt-trigger hysteresis snap resolution                *)
(* ------------------------------------------------------------------------- *)

(* The module a drag starts from; a template has none yet. *)
let drag_source = function
  | Drag_module_bound source | Drag_cable_from_card source
  | Drag_cable_from_jack { FC.owner = source; _ } ->
      Some source
  | Drag_module_template _ -> None

let schedule_subject_is_visible (ctx : patch_context) subject =
  match drag_source subject with
  | None -> true
  | Some source -> (
      match FC.schedule_id_of_module_addr source with
      | None -> true
      | Some id ->
          List.mem id ctx.known_schedules
          || List.exists (FC.equal_module_addr source) ctx.mounted
          || List.exists
               (fun (bay : BL.bay_pin) ->
                 List.exists (FC.equal_module_addr source) bay.modules)
               ctx.bays
          || List.exists
               (fun (c : BL.cable_edge) -> FC.equal_module_addr source c.BL.from_jack.FC.owner)
               ctx.cables)

let evaluate_target_compatibility ~(ctx : patch_context)
    ~(subject : drag_subject) (target : snap_target) =
  if ctx.operator_authority && not ctx.is_admin then
    Error
      (Refuse_operator_authority_required
         "modifying an operator_authority = true patch requires admin (CanAdmin)")
  else if not (schedule_subject_is_visible ctx subject) then
    Error (Refuse_invalid_subject_target_pair "schedule is unavailable")
  else
  let util_pairs = utility_pairs_of ctx.utilities in
  let walk_ids = walk_ids_of ctx.walks in
  match subject with
  | Drag_module_bound addr -> (
      match target with
      | Snap_bay_gap { insert_index } -> (
          match baseline_layout ctx with
          | Error err -> Error (Refuse_invalid_patch_layout err)
          | Ok layout ->
              let count = List.length layout.BL.bays in
              if insert_index >= 0 && insert_index <= count then
                Ok ()
              else
                Error
                  (Refuse_out_of_bounds_dock
                     (Printf.sprintf "bay gap %d outside 0..%d" insert_index
                        count)))
      | Snap_bay_slot { bay_index; slot_index } -> (
          match baseline_layout ctx with
          | Error err -> Error (Refuse_invalid_patch_layout err)
          | Ok layout -> (
              match List.nth_opt layout.BL.bays bay_index with
              | None ->
                  Error
                    (Refuse_out_of_bounds_dock
                       (Printf.sprintf "bay index %d out of range" bay_index))
              | Some bay ->
                  let mcount = List.length bay.BL.modules in
                  if slot_index >= 0 && slot_index <= mcount then
                    Ok ()
                  else
                    Error
                      (Refuse_out_of_bounds_dock
                         (Printf.sprintf "slot %d outside 0..%d in bay %d"
                            slot_index mcount bay_index))))
      | Snap_cable_splice { cable_id } -> (
          match find_cable ctx.cables cable_id with
          | None -> Error (Refuse_cable_not_found cable_id)
          | Some c ->
              if FC.is_output_only_addr addr then
                Error
                  (Refuse_output_only_target
                     (Printf.sprintf "%s cannot splice onto a cable (no In jack)"
                        (FC.module_addr_to_string addr)))
              else (
                match candidate_in_options ~place:In_a_splice ctx addr with
                | In_output_only ->
                    Error
                      (Refuse_output_only_target (FC.module_addr_to_string addr))
                | In_blocked_by_authority ->
                    Error
                      (Refuse_operator_authority_required
                         (Printf.sprintf "%s requires operator_authority = true"
                            (FC.module_addr_to_string addr)))
                | In_empty ->
                    Error
                      (Refuse_no_compatible_ports
                         (FC.module_addr_to_string addr))
                | In_available _ -> (
                    match candidate_out_options ~place:In_a_splice ctx addr with
                    | [] ->
                        Error
                          (Refuse_no_compatible_ports
                             (FC.module_addr_to_string addr))
                    | _ :: _ ->
                        let kept =
                          List.filter
                            (fun (e : BL.cable_edge) ->
                              not (String.equal e.BL.id cable_id))
                            ctx.cables
                        in
                        let card_ins =
                          concrete_card_in_jacks ~place:In_a_splice ctx addr
                        in
                        let splice_outs =
                          concrete_out_jacks ~place:In_a_splice ctx addr
                        in
                        Result.bind
                          (check_candidate_cable_pairs ~cables:kept
                             ~out_jacks:[ c.BL.from_jack ] ~card_ins)
                          (fun () ->
                            Result.bind
                              (check_candidate_cable_pairs ~cables:kept
                                 ~out_jacks:splice_outs
                                 ~card_ins:(Card_in_finite [ c.BL.to_jack ]))
                              (fun () ->
                                let single_self_dup =
                                  match card_ins with
                                  | Card_in_polyphonic_group -> false
                                  | Card_in_finite [ only_in ] -> (
                                      match splice_outs with
                                      | [ only_out ] ->
                                          let c_in_stub : BL.cable_edge =
                                            {
                                              BL.id = "__splice_in";
                                              BL.from_jack = c.BL.from_jack;
                                              BL.to_jack = only_in;
                                            }
                                          in
                                          cable_exists [ c_in_stub ] only_out
                                            c.BL.to_jack
                                      | [] | _ :: _ :: _ -> false)
                                  | Card_in_finite ([] | _ :: _ :: _) -> false
                                in
                                if single_self_dup then
                                  Error
                                    (Refuse_duplicate_cable
                                       (Printf.sprintf "%s -> %s"
                                          (FC.out_jack_to_string c.BL.from_jack)
                                          (FC.in_jack_to_string c.BL.to_jack)))
                                else
                                  let edges =
                                    (c.BL.from_jack.FC.owner, addr)
                                    :: (addr, c.BL.to_jack.FC.target)
                                    :: module_edges_of_cables kept
                                  in
                                  check_cycles_with_edges ctx edges)))))
      | Snap_in_jack _ | Snap_in_card _ ->
          Error
            (Refuse_invalid_subject_target_pair
               "module drag must target a bay gap, bay slot, or cable splice"))
  | Drag_module_template tpl -> (
      match target with
      | Snap_bay_gap { insert_index } -> (
          match baseline_layout ctx with
          | Error err -> Error (Refuse_invalid_patch_layout err)
          | Ok layout ->
              let count = List.length layout.BL.bays in
              if insert_index >= 0 && insert_index <= count then
                Ok ()
              else
                Error
                  (Refuse_out_of_bounds_dock
                     (Printf.sprintf "bay gap %d outside 0..%d" insert_index
                        count)))
      | Snap_bay_slot { bay_index; slot_index } -> (
          match baseline_layout ctx with
          | Error err -> Error (Refuse_invalid_patch_layout err)
          | Ok layout -> (
              match List.nth_opt layout.BL.bays bay_index with
              | None ->
                  Error
                    (Refuse_out_of_bounds_dock
                       (Printf.sprintf "bay index %d out of range" bay_index))
              | Some bay ->
                  let mcount = List.length bay.BL.modules in
                  if slot_index >= 0 && slot_index <= mcount then
                    Ok ()
                  else
                    Error
                      (Refuse_out_of_bounds_dock
                         (Printf.sprintf "slot %d outside 0..%d in bay %d"
                            slot_index mcount bay_index))))
      | Snap_cable_splice { cable_id } -> (
          match find_cable ctx.cables cable_id with
          | None -> Error (Refuse_cable_not_found cable_id)
          | Some cable ->
              if template_is_output_only tpl then
                Error
                  (Refuse_output_only_target
                     (Printf.sprintf "template '%s' is output-only"
                        (module_template_to_string tpl)))
              else if FC.requires_keeper_inbox cable.BL.from_jack && tpl <> Tpl_keeper then
                Error keeper_inbox_required
              else (
                match tpl with
                | Tpl_fusion when not (can_use_operator_ports ctx) ->
                    Error
                      (Refuse_operator_authority_required
                         "fusion deliberation requires operator_authority = true")
                | Tpl_fusion
                | Tpl_keeper
                | Tpl_group
                | Tpl_goal
                | Tpl_board
                | Tpl_schedule
                | Tpl_addon
                | Tpl_tool
                | Tpl_utility_gate
                | Tpl_utility_switch ->
                    Ok ()))
      | Snap_in_jack _ | Snap_in_card _ ->
          Error
            (Refuse_invalid_subject_target_pair
               "module template drag must target a bay gap, bay slot, or cable splice"))
  | Drag_cable_from_jack out_j when legacy_output out_j ->
      Error (Refuse_no_compatible_ports (FC.out_jack_to_string out_j))
  | Drag_cable_from_jack out_j -> (
      match
        FC.validate_out_jack ~utilities:util_pairs ~walks:walk_ids out_j
      with
      | Error errs ->
          Error
            (Refuse_no_compatible_ports
               (String.concat "; " (List.map FC.jack_error_to_string errs)))
      | Ok () -> (
          match target with
          | Snap_in_jack in_j -> (
              if FC.is_output_only_addr in_j.FC.target then
                Error
                  (Refuse_output_only_target
                     (FC.module_addr_to_string in_j.FC.target))
              else
                match
                  FC.validate_in_jack ~utilities:util_pairs ~walks:walk_ids
                    in_j
                with
                | Error errs ->
                    Error
                      (Refuse_no_compatible_ports
                         (String.concat "; "
                            (List.map FC.jack_error_to_string errs)))
                | Ok () ->
                    if
                      is_operator_port in_j.FC.port
                      && not (can_use_operator_ports ctx)
                    then
                      Error
                        (Refuse_operator_authority_required
                           (FC.in_jack_to_string in_j))
                    else if cable_exists ctx.cables out_j in_j then
                      Error
                        (Refuse_duplicate_cable
                           (Printf.sprintf "%s -> %s"
                              (FC.out_jack_to_string out_j)
                              (FC.in_jack_to_string in_j)))
                    else
                      match check_payload_refs out_j in_j with
                      | Error reason -> Error reason
                      | Ok () ->
                          let edges =
                            (out_j.FC.owner, in_j.FC.target)
                            :: module_edges_of_cables ctx.cables
                          in
                          check_cycles_with_edges ctx edges)
          | Snap_in_card dst_addr -> (
              match
                candidate_in_options
                  ~place:(At_an_end_facing out_j.FC.owner) ctx dst_addr
              with
              | In_output_only ->
                  Error
                    (Refuse_output_only_target
                       (FC.module_addr_to_string dst_addr))
              | In_blocked_by_authority ->
                  Error
                    (Refuse_operator_authority_required
                       (FC.module_addr_to_string dst_addr))
              | In_empty ->
                  Error
                    (Refuse_no_compatible_ports
                       (FC.module_addr_to_string dst_addr))
              | In_available _ -> (
                  match
                    check_candidate_cable_pairs ~cables:ctx.cables
                      ~out_jacks:[ out_j ]
                      ~card_ins:
                        (concrete_card_in_jacks
                           ~place:(At_an_end_facing out_j.FC.owner) ctx dst_addr)
                  with
                  | Error reason -> Error reason
                  | Ok () ->
                      let edges =
                        (out_j.FC.owner, dst_addr)
                        :: module_edges_of_cables ctx.cables
                      in
                      check_cycles_with_edges ctx edges))
          | Snap_bay_gap _ | Snap_bay_slot _ | Snap_cable_splice _ ->
              Error
                (Refuse_invalid_subject_target_pair
                   "cable drag must target an In jack or module card")))
  | Drag_cable_from_card src_addr -> (
      (* What a card offers depends on the module the cable is drawn to. *)
      let drawn_toward facing on_outputs =
        let place = At_an_end_facing facing in
        match candidate_out_options ~place ctx src_addr with
        | [] ->
            Error
              (Refuse_no_compatible_ports (FC.module_addr_to_string src_addr))
        | _ :: _ -> on_outputs (concrete_out_jacks ~place ctx src_addr)
      in
      match target with
      | Snap_in_jack in_j -> (
          drawn_toward in_j.FC.target @@ fun src_out_jacks ->
          if FC.is_output_only_addr in_j.FC.target then
            Error
              (Refuse_output_only_target
                 (FC.module_addr_to_string in_j.FC.target))
          else
            match
              FC.validate_in_jack ~utilities:util_pairs ~walks:walk_ids
                in_j
            with
            | Error errs ->
                Error
                  (Refuse_no_compatible_ports
                     (String.concat "; "
                        (List.map FC.jack_error_to_string errs)))
            | Ok () ->
                if
                  is_operator_port in_j.FC.port
                  && not (can_use_operator_ports ctx)
                then
                  Error
                    (Refuse_operator_authority_required
                       (FC.in_jack_to_string in_j))
                else
                  match
                    check_candidate_cable_pairs ~cables:ctx.cables
                      ~out_jacks:src_out_jacks
                      ~card_ins:(Card_in_finite [ in_j ])
                  with
                  | Error reason -> Error reason
                  | Ok () ->
                      let edges =
                        (src_addr, in_j.FC.target)
                        :: module_edges_of_cables ctx.cables
                      in
                      check_cycles_with_edges ctx edges)
      | Snap_in_card dst_addr -> (
          drawn_toward dst_addr @@ fun src_out_jacks ->
          match
            candidate_in_options ~place:(At_an_end_facing src_addr) ctx
              dst_addr
          with
          | In_output_only ->
              Error
                (Refuse_output_only_target
                   (FC.module_addr_to_string dst_addr))
          | In_blocked_by_authority ->
              Error
                (Refuse_operator_authority_required
                   (FC.module_addr_to_string dst_addr))
          | In_empty ->
              Error
                (Refuse_no_compatible_ports
                   (FC.module_addr_to_string dst_addr))
          | In_available _ -> (
              match
                check_candidate_cable_pairs ~cables:ctx.cables
                  ~out_jacks:src_out_jacks
                  ~card_ins:
                    (concrete_card_in_jacks
                       ~place:(At_an_end_facing src_addr) ctx dst_addr)
              with
              | Error reason -> Error reason
              | Ok () ->
                  let edges =
                    (src_addr, dst_addr) :: module_edges_of_cables ctx.cables
                  in
                  check_cycles_with_edges ctx edges))
      | Snap_bay_gap _ | Snap_bay_slot _ | Snap_cable_splice _ ->
          Error
            (Refuse_invalid_subject_target_pair
               "cable drag must target an In jack or module card"))

let resolve_pointer_snap ~(ctx : patch_context) ~(thresholds : snap_thresholds)
    ~(subject : drag_subject) ~(current_latch : sticky_latch option)
    ~(pointer : point2d) ~(candidates : snap_candidate list) =
  let best_compat = ref None in
  let best_refused = ref None in
  let retained_latch = ref None in
  List.iter
    (fun (cand : snap_candidate) ->
      let d = distance_2d pointer cand.anchor in
      match evaluate_target_compatibility ~ctx ~subject cand.target with
      | Ok () ->
          (match current_latch with
          | Some prev
            when equal_snap_target prev.target cand.target
                 && d <= thresholds.release_radius ->
              retained_latch :=
                Some { target = cand.target; anchor = cand.anchor; distance = d }
          | Some _ | None -> ());
          if d <= thresholds.acquire_radius then (
            match !best_compat with
            | None ->
                best_compat :=
                  Some
                    { target = cand.target; anchor = cand.anchor; distance = d }
            | Some prev when d < prev.distance ->
                best_compat :=
                  Some
                    { target = cand.target; anchor = cand.anchor; distance = d }
            | Some _ -> ())
      | Error reason ->
          if d <= thresholds.acquire_radius then (
            match !best_refused with
            | None -> best_refused := Some (cand.target, d, reason)
            | Some (_, prev_d, _) when d < prev_d ->
                best_refused := Some (cand.target, d, reason)
            | Some _ -> ()))
    candidates;
  match (!retained_latch, !best_compat) with
  | Some kept, Some challenger
    when (not (equal_snap_target kept.target challenger.target))
         && challenger.distance +. thresholds.switch_margin <= kept.distance ->
      Snap_latched challenger
  | Some kept, (Some _ | None) -> Snap_latched kept
  | None, Some winner -> Snap_latched winner
  | None, None -> (
      match !best_refused with
      | Some (target, distance, reason) ->
          Snap_near_refused { target; distance; reason }
      | None -> Snap_free)

(* ------------------------------------------------------------------------- *)
(* Intake question synthesis                                                 *)
(* ------------------------------------------------------------------------- *)

let wake_options =
  [
    { key = "now"; label = "즉시 깨우기 (now)" };
    { key = "at_tick"; label = "다음 틱에 묶어 깨우기 (at_tick)" };
    { key = "carry"; label = "다음 턴에 전달 (carry)" };
  ]

let feedback_questions ~default_wake =
  [
    {
      field_id = "exclude_actor";
      prompt_ko = "발신자 본인 제외 (자기 리뷰·재귀 깨우기 방지)";
      required = false;
      kind = Q_bool { default_value = true };
    };
    {
      field_id = "wake_mode";
      prompt_ko = "피드백 루프 깨우기 방식";
      required = false;
      kind =
        Q_select_one
          {
            options = wake_options;
            default_key = Some (FC.wake_mode_to_string default_wake);
          };
    };
  ]

let operator_auth_question ~required ~detail =
  {
    field_id = "confirm_operator_authority";
    prompt_ko =
      "이 연결은 운영자 보호(operator_authority = true)로 패치를 승격해야 합니다. 승격 후 연결할까요?";
    required;
    kind = Q_confirm_operator_authority { detail };
  }

let template_identity_questions (ctx : patch_context) (tpl : module_template) =
  match tpl with
  | Tpl_keeper ->
      [
        {
          field_id = "keeper_name";
          prompt_ko = "연결할 Keeper 이름";
          required = true;
          kind =
            Q_ident { placeholder = "keeper-name"; suggestions = ctx.known_keepers };
        };
      ]
  | Tpl_group ->
      [
        {
          field_id = "group_id";
          prompt_ko = "연결할 그룹(Group) 슬러그";
          required = true;
          kind =
            Q_slug
              {
                placeholder = "reviewers";
                suggestions = List.map FC.slug_to_string ctx.known_groups;
              };
        };
      ]
  | Tpl_goal ->
      [
        {
          field_id = "goal_scope";
          prompt_ko = "어느 목표(Goal)를 연결할까요? (* = 전체 목표 스트림)";
          required = true;
          kind =
            Q_ident
              { placeholder = "*"; suggestions = "*" :: ctx.known_goals };
        };
      ]
  | Tpl_fusion ->
      [
        {
          field_id = "fusion_id";
          prompt_ko = "사용할 Fusion 심의 프로필 슬러그";
          required = true;
          kind =
            Q_slug
              {
                placeholder = "joj-panel";
                suggestions = List.map FC.slug_to_string ctx.known_fusions;
              };
        };
      ]
  | Tpl_board ->
      [
        {
          field_id = "board_scope";
          prompt_ko = "어느 서브보드를 감시할까요? (* = 전체 보드)";
          required = true;
          kind =
            Q_ident
              {
                placeholder = "*";
                suggestions =
                  "*" :: List.map FC.slug_to_string ctx.known_sub_boards;
              };
        };
      ]
  | Tpl_schedule ->
      [
        {
          field_id = "schedule_id";
          prompt_ko = "연결할 스케줄 ID";
          required = true;
          kind =
            Q_select_one
              { options = List.map (fun id -> { key = id; label = id }) ctx.known_schedules;
                default_key = None };
        };
      ]
  | Tpl_addon ->
      [
        {
          field_id = "run_id";
          prompt_ko = "Add-on run_id";
          required = true;
          kind = Q_ident { placeholder = "run1"; suggestions = [] };
        };
        {
          field_id = "installation_id";
          prompt_ko = "Add-on installation_id";
          required = true;
          kind = Q_ident { placeholder = "ego"; suggestions = [] };
        };
      ]
  | Tpl_tool ->
      [
        {
          field_id = "tool_name";
          prompt_ko = "관찰할 MCP 도구 이름 (출력 전용 Tap Out)";
          required = true;
          kind =
            Q_ident
              { placeholder = "masc_transition"; suggestions = ctx.known_tools };
        };
      ]
  | Tpl_utility_gate ->
      [
        {
          field_id = "utility_id";
          prompt_ko = "조건(Gate) 모듈 슬러그";
          required = true;
          kind = Q_slug { placeholder = "review-gate"; suggestions = [] };
        };
        {
          field_id = "gate_expr";
          prompt_ko = "통과 조건 (예: approval_clear, true)";
          required = true;
          kind =
            Q_ident
              {
                placeholder = "approval_clear";
                suggestions = [ "approval_clear"; "true" ];
              };
        };
      ]
  | Tpl_utility_switch ->
      [
        {
          field_id = "utility_id";
          prompt_ko = "분기(Switch) 모듈 슬러그";
          required = true;
          kind = Q_slug { placeholder = "verdict-switch"; suggestions = [] };
        };
        {
          field_id = "branches";
          prompt_ko = "분기 이름 목록 (최소 1개)";
          required = true;
          kind =
            Q_string_list { min_items = 1; default_items = [ "ok"; "fix" ] };
        };
      ]

let questions_for_drop ~(ctx : patch_context) ~(subject : drag_subject)
    (target : snap_target) : intake_question list =
  match (subject, target) with
  | Drag_module_bound _, (Snap_bay_gap _ | Snap_bay_slot _) -> []
  | Drag_module_bound addr, Snap_cable_splice { cable_id } ->
      let orig_opt = find_cable ctx.cables cable_id in
      let kept =
        List.filter
          (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
          ctx.cables
      in
      let in_qs =
        match candidate_in_options ~place:In_a_splice ctx addr with
        | In_available { options; default_key; has_operator_option; is_group } ->
            let options, default_key, has_op =
              match orig_opt with
              | None -> (options, default_key, has_operator_option)
              | Some orig ->
                  let f_opts, f_def =
                    filter_in_options_for_out ~cables:kept orig.BL.from_jack addr
                      options default_key
                  in
                  (f_opts, f_def, List.exists (option_is_operator addr) f_opts)
            in
            let port_q =
              if List.length options >= 2 then
                [
                  {
                    field_id = "in_port";
                    prompt_ko = "스플라이스 받음 잭 선택";
                    required = true;
                    kind = Q_select_one { options; default_key };
                  };
                ]
              else
                []
            in
            let quorum_q =
              if is_group then
                [
                  {
                    field_id = "quorum_k";
                    prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                    required = false;
                    kind = Q_positive_int { min_value = 1; default_value = 2 };
                  };
                ]
              else
                []
            in
            let auth_q =
              if has_op && not ctx.operator_authority then
                [
                  operator_auth_question
                    ~required:(Int.equal (List.length options) 1)
                    ~detail:(FC.module_addr_to_string addr);
                ]
              else
                []
            in
            port_q @ quorum_q @ auth_q
        | In_output_only | In_blocked_by_authority | In_empty -> []
      in
      let raw_out_opts = candidate_out_options ~place:In_a_splice ctx addr in
      let out_opts =
        match orig_opt with
        | None -> raw_out_opts
        | Some orig ->
            filter_out_options_for_in ~cables:kept addr orig.BL.to_jack
              raw_out_opts
      in
      let out_qs =
        if List.length out_opts >= 2 then
          let default_key =
            match out_opts with first :: _ -> Some first.key | [] -> None
          in
          [
            {
              field_id = "out_port";
              prompt_ko = "기존 하류로 이어질 내보냄 잭 선택";
              required = true;
              kind = Q_select_one { options = out_opts; default_key };
            };
          ]
        else
          []
      in
      let fb_qs =
        match orig_opt with
        | None -> []
        | Some orig ->
            let in_fb, out_fb =
              splice_feedback_flags ~cables:ctx.cables ~cable_id ~orig addr
            in
            if in_fb || out_fb then
              feedback_questions
                ~default_wake:
                  (splice_feedback_default_wake ~orig ~in_fb ~out_fb)
            else
              []
      in
      in_qs @ out_qs @ fb_qs
  | Drag_module_template tpl, (Snap_bay_gap _ | Snap_bay_slot _) ->
      template_identity_questions ctx tpl
  | Drag_module_template tpl, Snap_cable_splice { cable_id } ->
      let base = template_identity_questions ctx tpl in
      let extra =
        match tpl with
        | Tpl_fusion when not ctx.operator_authority ->
            [
              operator_auth_question ~required:true
                ~detail:"fusion.in.deliberate";
            ]
        | Tpl_group ->
            [
              {
                field_id = "in_port";
                prompt_ko = "그룹 분배 받음 잭 선택";
                required = true;
                kind =
                  Q_select_one
                    {
                      options =
                        [
                          { key = "dispatch_one"; label = "구성원 1명 (dispatch_one)" };
                          { key = "route_owner"; label = "원 작성자 (route_owner)" };
                          { key = "broadcast"; label = "그룹 전체 (broadcast)" };
                          { key = "quorum"; label = "k명 합동 (quorum:k)" };
                        ];
                      default_key = Some "dispatch_one";
                    };
              };
              {
                field_id = "quorum_k";
                prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                required = false;
                kind = Q_positive_int { min_value = 1; default_value = 2 };
              };
              {
                field_id = "out_port";
                prompt_ko = "기존 하류로 이어질 내보냄 잭 선택";
                required = true;
                kind =
                  Q_select_one
                    {
                      options = group_out_options;
                      default_key = Some "task_submitted";
                    };
              };
            ]
        | Tpl_utility_switch ->
            [
              {
                field_id = "out_port";
                prompt_ko = "기존 하류로 이어질 분기 이름 (예: ok 또는 branch:ok)";
                required = true;
                kind =
                  Q_ident { placeholder = "ok"; suggestions = [ "ok"; "fix" ] };
              };
            ]
        | Tpl_addon ->
            let auth_q =
              if not ctx.operator_authority then
                [
                  operator_auth_question ~required:false
                    ~detail:"addon.in.act:*";
                ]
              else
                []
            in
            [
              {
                field_id = "in_port";
                prompt_ko = "스플라이스 받음 잭 (refresh 또는 act:<action_id>)";
                required = false;
                kind =
                  Q_ident
                    { placeholder = "refresh"; suggestions = [ "refresh" ] };
              };
              {
                field_id = "out_port";
                prompt_ko =
                  "기존 하류로 이어질 내보냄 잭 (all, <output_id>, action_completed:<id>)";
                required = true;
                kind = Q_ident { placeholder = "all"; suggestions = [ "all" ] };
              };
            ]
            @ auth_q
        | Tpl_fusion
        | Tpl_keeper
        | Tpl_goal
        | Tpl_board
        | Tpl_schedule
        | Tpl_tool
        | Tpl_utility_gate ->
            []
      in
      let fb_qs =
        match find_cable ctx.cables cable_id with
        | None -> []
        | Some orig ->
            let kept =
              List.filter
                (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
                ctx.cables
            in
            if
              has_directed_path ~cables:kept ~start:orig.BL.to_jack.FC.target
                ~goal:orig.BL.from_jack.FC.owner
            then
              feedback_questions
                ~default_wake:(default_wake_of_in_port orig.BL.to_jack.FC.port)
            else
              []
      in
      base @ extra @ fb_qs
  | Drag_cable_from_jack out_j, Snap_in_jack in_j ->
      let auth_q =
        if
          is_operator_port in_j.FC.port
          && not ctx.operator_authority
        then
          [
            operator_auth_question ~required:true
              ~detail:(FC.in_jack_to_string in_j);
          ]
        else
          []
      in
      let default_wake = default_wake_of_in_port in_j.FC.port in
      let fb_qs =
        if
          has_directed_path ~cables:ctx.cables ~start:in_j.FC.target
            ~goal:out_j.FC.owner
        then
          feedback_questions ~default_wake
        else
          []
      in
      auth_q @ fb_qs
  | Drag_cable_from_jack out_j, Snap_in_card dst_addr ->
      let in_qs =
        match
          candidate_in_options ~place:(At_an_end_facing out_j.FC.owner) ctx
            dst_addr
        with
        | In_available { options; default_key; has_operator_option = _; is_group } ->
            let options, default_key =
              filter_in_options_for_out ~cables:ctx.cables out_j dst_addr options
                default_key
            in
            let has_op = List.exists (option_is_operator dst_addr) options in
            let port_q =
              if List.length options >= 2 then
                [
                  {
                    field_id = "in_port";
                    prompt_ko = "받음 잭 선택";
                    required = true;
                    kind = Q_select_one { options; default_key };
                  };
                ]
              else
                []
            in
            let quorum_q =
              if is_group then
                [
                  {
                    field_id = "quorum_k";
                    prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                    required = false;
                    kind = Q_positive_int { min_value = 1; default_value = 2 };
                  };
                ]
              else
                []
            in
            let auth_q =
              if has_op && not ctx.operator_authority then
                [
                  operator_auth_question
                    ~required:(Int.equal (List.length options) 1)
                    ~detail:(FC.module_addr_to_string dst_addr);
                ]
              else
                []
            in
            port_q @ quorum_q @ auth_q
        | In_output_only | In_blocked_by_authority | In_empty -> []
      in
      let fb_qs =
        if
          has_directed_path ~cables:ctx.cables ~start:dst_addr
            ~goal:out_j.FC.owner
        then
          feedback_questions ~default_wake:FC.Wake_now
        else
          []
      in
      in_qs @ fb_qs
  | Drag_cable_from_card src_addr, Snap_in_jack in_j ->
      let opts =
        candidate_out_options ~place:(At_an_end_facing in_j.FC.target) ctx src_addr
        |> filter_out_options_for_in ~cables:ctx.cables src_addr in_j
      in
      let out_qs =
        if List.length opts >= 2 then
          let default_key =
            match opts with first :: _ -> Some first.key | [] -> None
          in
          [
            {
              field_id = "out_port";
              prompt_ko = "내보냄 잭 선택";
              required = true;
              kind = Q_select_one { options = opts; default_key };
            };
          ]
        else
          []
      in
      let auth_q =
        if
          is_operator_port in_j.FC.port
          && not ctx.operator_authority
        then
          [
            operator_auth_question ~required:true
              ~detail:(FC.in_jack_to_string in_j);
          ]
        else
          []
      in
      let default_wake = default_wake_of_in_port in_j.FC.port in
      let fb_qs =
        if
          has_directed_path ~cables:ctx.cables ~start:in_j.FC.target
            ~goal:src_addr
        then
          feedback_questions ~default_wake
        else
          []
      in
      out_qs @ auth_q @ fb_qs
  | Drag_cable_from_card src_addr, Snap_in_card dst_addr ->
      let opts =
        candidate_out_options ~place:(At_an_end_facing dst_addr) ctx src_addr
      in
      let out_qs =
        if List.length opts >= 2 then
          let default_key =
            match opts with first :: _ -> Some first.key | [] -> None
          in
          [
            {
              field_id = "out_port";
              prompt_ko = "내보냄 잭 선택";
              required = true;
              kind = Q_select_one { options = opts; default_key };
            };
          ]
        else
          []
      in
      let in_qs =
        match
          candidate_in_options ~place:(At_an_end_facing src_addr) ctx dst_addr
        with
        | In_available { options; default_key; has_operator_option; is_group } ->
            let port_q =
              if List.length options >= 2 then
                [
                  {
                    field_id = "in_port";
                    prompt_ko = "받음 잭 선택";
                    required = true;
                    kind = Q_select_one { options; default_key };
                  };
                ]
              else
                []
            in
            let quorum_q =
              if is_group then
                [
                  {
                    field_id = "quorum_k";
                    prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                    required = false;
                    kind = Q_positive_int { min_value = 1; default_value = 2 };
                  };
                ]
              else
                []
            in
            let auth_q =
              if has_operator_option && not ctx.operator_authority then
                [
                  operator_auth_question
                    ~required:(Int.equal (List.length options) 1)
                    ~detail:(FC.module_addr_to_string dst_addr);
                ]
              else
                []
            in
            port_q @ quorum_q @ auth_q
        | In_output_only | In_blocked_by_authority | In_empty -> []
      in
      let fb_qs =
        if has_directed_path ~cables:ctx.cables ~start:dst_addr ~goal:src_addr
        then
          feedback_questions ~default_wake:FC.Wake_now
        else
          []
      in
      out_qs @ in_qs @ fb_qs
  | (Drag_module_bound _ | Drag_module_template _), (Snap_in_jack _ | Snap_in_card _)
  | ( (Drag_cable_from_jack _ | Drag_cable_from_card _),
      (Snap_bay_gap _ | Snap_bay_slot _ | Snap_cable_splice _) ) ->
      []

(* ------------------------------------------------------------------------- *)
(* Answer extraction, bay-pin materialization & atomic dock commit           *)
(* ------------------------------------------------------------------------- *)

let merge_answers ~prev ~incoming =
  let replaced =
    List.map
      (fun ((k, _) as entry) ->
        match List.assoc_opt k incoming with
        | Some v -> (k, v)
        | None -> entry)
      prev
  in
  let added =
    List.filter (fun (k, _) -> not (Option.is_some (List.assoc_opt k prev))) incoming
  in
  replaced @ added

let get_string_answer ~required ?default ?(trim = true) field_id answers =
  match List.assoc_opt field_id answers with
  | Some (Ans_string s) -> Ok (if trim then String.trim s else s)
  | Some (Ans_int _ | Ans_bool _ | Ans_string_list _) ->
      Error (Invalid_answer { field_id; detail = "expected string answer" })
  | None ->
      if required then
        Error (Missing_required_answer field_id)
      else
        match default with
        | Some d -> Ok d
        | None -> Ok ""

let get_int_answer ~default field_id answers =
  match List.assoc_opt field_id answers with
  | Some (Ans_int n) -> Ok n
  | Some (Ans_string _ | Ans_bool _ | Ans_string_list _) ->
      Error (Invalid_answer { field_id; detail = "expected integer answer" })
  | None -> Ok default

let get_bool_answer ~default field_id answers =
  match List.assoc_opt field_id answers with
  | Some (Ans_bool b) -> Ok b
  | Some (Ans_string _ | Ans_int _ | Ans_string_list _) ->
      Error (Invalid_answer { field_id; detail = "expected boolean answer" })
  | None -> Ok default

let get_string_list_answer ~min_items field_id answers =
  match List.assoc_opt field_id answers with
  | None -> Error (Missing_required_answer field_id)
  | Some (Ans_string _ | Ans_int _ | Ans_bool _) ->
      Error
        (Invalid_answer { field_id; detail = "expected string list answer" })
  | Some (Ans_string_list raw_items) ->
      let cleaned = List.map String.trim raw_items in
      let has_bad =
        List.exists
          (fun s ->
            String.equal s ""
            || Option.is_some (String.index_opt s ' ')
            || Option.is_some (String.index_opt s '.'))
          cleaned
      in
      if has_bad then
        Error
          (Invalid_answer
             {
               field_id;
               detail = "items must be non-empty without spaces or '.'";
             })
      else if List.length cleaned < min_items then
        Error
          (Invalid_answer
             {
               field_id;
               detail =
                 Printf.sprintf "requires at least %d item(s), got %d" min_items
                   (List.length cleaned);
             })
      else
        let uniq = List.sort_uniq String.compare cleaned in
        if List.length uniq <> List.length cleaned then
          Error
            (Invalid_answer { field_id; detail = "duplicate items are not allowed" })
        else
          Ok cleaned

let add_mounted_unique mounted addr =
  if List.exists (FC.equal_module_addr addr) mounted then
    mounted
  else
    mounted @ [ addr ]

let alloc_bay_slug existing_ids =
  let rec loop n =
    let candidate = Printf.sprintf "stage-%d" n in
    if List.exists (String.equal candidate) existing_ids then
      loop (n + 1)
    else
      match FC.validate_slug candidate with
      | Ok s -> (s, Printf.sprintf "%d단" n)
      | Error _ -> loop (n + 1)
  in
  loop 1

let alloc_cable_id used_ids base =
  if not (List.exists (String.equal base) used_ids) then
    base
  else
    let rec loop n =
      let candidate = Printf.sprintf "%s-%d" base n in
      if List.exists (String.equal candidate) used_ids then
        loop (n + 1)
      else
        candidate
    in
    loop 2

type slot_item =
  | Old_mod of FC.module_addr
  | New_mod of FC.module_addr

let insert_at idx elem lst =
  let rec loop i acc = function
    | [] -> List.rev (elem :: acc)
    | x :: xs as rest ->
        if Int.equal i idx then List.rev_append acc (elem :: rest)
        else loop (i + 1) (x :: acc) xs
  in
  loop 0 [] lst

let slug_of_stage_bay (b : BL.stage_bay) =
  match b.BL.origin with
  | BL.Bay_pinned s -> s
  | BL.Bay_auto -> (
      match FC.validate_slug b.BL.id with
      | Ok s -> s
      | Error _ -> (
          match FC.validate_slug (Printf.sprintf "stage-%d" (b.BL.bay_index + 1)) with
          | Ok s -> s
          | Error _ -> assert false))

let apply_module_bay_drop (layout : BL.rack_layout) (addr : FC.module_addr)
    target : BL.bay_pin list =
  let tagged_bays =
    List.map
      (fun (b : BL.stage_bay) ->
        ( slug_of_stage_bay b,
          b.BL.title,
          List.map (fun m -> Old_mod m) b.BL.modules ))
      layout.BL.bays
  in
  let existing_ids =
    List.map (fun (s, _, _) -> FC.slug_to_string s) tagged_bays
  in
  let inserted =
    match target with
    | `Gap insert_index ->
        let slug, title = alloc_bay_slug existing_ids in
        insert_at insert_index (slug, title, [ New_mod addr ]) tagged_bays
    | `Slot (bay_index, slot_index) ->
        List.mapi
          (fun bi (s, title, items) ->
            if Int.equal bi bay_index then
              (s, title, insert_at slot_index (New_mod addr) items)
            else
              (s, title, items))
          tagged_bays
  in
  List.filter_map
    (fun (id, title, items) ->
      let cleaned =
        List.filter_map
          (function
            | New_mod m -> Some m
            | Old_mod m ->
                if FC.equal_module_addr m addr then None else Some m)
          items
      in
      match cleaned with
      | [] -> None
      | modules -> Some { BL.id; BL.title; BL.modules })
    inserted

let resolve_in_port_choice (target : FC.module_addr) ~port_key ~answers =
  match (target, port_key) with
  | FC.Mod_group _, "quorum" ->
      Result.bind (get_int_answer ~default:2 "quorum_k" answers) (fun k ->
          if k < 1 then
            Error
              (Invalid_answer
                 { field_id = "quorum_k"; detail = "quorum must be >= 1" })
          else
            Ok { FC.target; FC.port = FC.In_group_quorum k })
  | ( ( FC.Mod_keeper _
      | FC.Mod_group _
      | FC.Mod_goal _
      | FC.Mod_tasks
      | FC.Mod_verifier
      | FC.Mod_fusion _
      | FC.Mod_board _
      | FC.Mod_schedule _

      | FC.Mod_addon _
      | FC.Mod_tool _

      | FC.Mod_utility _
      | FC.Mod_walk _ ),
      _ ) -> (
      let raw =
        Printf.sprintf "%s.in.%s" (FC.module_addr_to_string target) port_key
      in
      match FC.parse_in_jack raw with
      | Ok j -> Ok j
      | Error detail ->
          Error (Invalid_answer { field_id = "in_port"; detail }))

let resolve_out_port_choice (owner : FC.module_addr) ~port_key =
  let normalized_key =
    match owner with
    | FC.Mod_utility _
      when (not (String.equal port_key "fire"))
           && not (String.starts_with ~prefix:"branch:" port_key) ->
        "branch:" ^ port_key
    | FC.Mod_keeper _
    | FC.Mod_group _
    | FC.Mod_goal _
    | FC.Mod_tasks
    | FC.Mod_verifier
    | FC.Mod_fusion _
    | FC.Mod_board _
    | FC.Mod_schedule _
    | FC.Mod_addon _
    | FC.Mod_tool _
    | FC.Mod_utility _
    | FC.Mod_walk _ ->
        port_key
  in
  let raw =
    Printf.sprintf "%s.out.%s" (FC.module_addr_to_string owner) normalized_key
  in
  match FC.parse_out_jack raw with
  | Ok j when legacy_output j ->
      Error (Invalid_answer { field_id = "out_port"; detail = "No event source for " ^ raw })
  | Ok j -> Ok j
  | Error detail -> Error (Invalid_answer { field_id = "out_port"; detail })

let check_operator_promotion ~(ctx : patch_context) ~(in_j : FC.in_jack)
    ~answers =
  if ctx.operator_authority && not ctx.is_admin then
    Error
      (Commit_refused
         (Refuse_operator_authority_required
            "modifying an operator_authority = true patch requires admin (CanAdmin)"))
  else if not (is_operator_port in_j.FC.port) then
    Ok ctx.operator_authority
  else if not ctx.is_admin then
    Error
      (Commit_refused
         (Refuse_operator_authority_required (FC.in_jack_to_string in_j)))
  else if ctx.operator_authority then
    Ok true
  else
    match List.assoc_opt "confirm_operator_authority" answers with
    | Some (Ans_bool true) -> Ok true
    | Some (Ans_bool false) ->
        Error
          (Commit_refused
             (Refuse_operator_authority_required
                "operator authority promotion declined"))
    | Some (Ans_string _ | Ans_int _ | Ans_string_list _) ->
        Error
          (Invalid_answer
             {
               field_id = "confirm_operator_authority";
               detail = "expected boolean confirmation";
             })
    | None -> Error (Missing_required_answer "confirm_operator_authority")

let resolve_template_module (ctx : patch_context) (tpl : module_template)
    answers : (FC.module_addr * utility_decl option, intake_error) result =
  let ensure_unique_util_id slug =
    match find_utility_decl ctx.utilities slug with
    | Some _ ->
        Error
          (Invalid_answer
             {
               field_id = "utility_id";
               detail =
                 Printf.sprintf "utility '%s' already exists"
                   (FC.slug_to_string slug);
             })
    | None -> Ok slug
  in
  match tpl with
  | Tpl_keeper ->
      Result.bind (get_string_answer ~required:true "keeper_name" answers)
        (fun name ->
          match FC.parse_module_addr ("keeper:" ^ name) with
          | Ok a -> Ok (a, None)
          | Error detail ->
              Error (Invalid_answer { field_id = "keeper_name"; detail }))
  | Tpl_group ->
      Result.bind (get_string_answer ~required:true "group_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Ok s -> Ok (FC.Mod_group s, None)
          | Error detail ->
              Error (Invalid_answer { field_id = "group_id"; detail }))
  | Tpl_goal ->
      Result.bind (get_string_answer ~required:true "goal_scope" answers)
        (fun raw ->
          if String.equal raw "*" || String.equal raw "all" then
            Ok (FC.Mod_goal FC.All_goals, None)
          else
            match FC.parse_module_addr ("goal:" ^ raw) with
            | Ok a -> Ok (a, None)
            | Error detail ->
                Error (Invalid_answer { field_id = "goal_scope"; detail }))
  | Tpl_fusion ->
      Result.bind (get_string_answer ~required:true "fusion_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Ok s -> Ok (FC.Mod_fusion s, None)
          | Error detail ->
              Error (Invalid_answer { field_id = "fusion_id"; detail }))
  | Tpl_board ->
      Result.bind (get_string_answer ~required:true "board_scope" answers)
        (fun raw ->
          if String.equal raw "*" || String.equal raw "all" then
            Ok (FC.Mod_board FC.All_boards, None)
          else
            match FC.parse_module_addr ("board:" ^ raw) with
            | Ok a -> Ok (a, None)
            | Error detail ->
                Error (Invalid_answer { field_id = "board_scope"; detail }))
  | Tpl_schedule ->
      Result.bind (get_string_answer ~required:true ~trim:false "schedule_id" answers)
        (fun raw ->
          if List.mem raw ctx.known_schedules then Ok (FC.Mod_schedule raw, None)
          else Error (Invalid_answer
            { field_id = "schedule_id"; detail = "schedule is unavailable" }))
  | Tpl_addon ->
      Result.bind (get_string_answer ~required:true "run_id" answers)
        (fun run_id ->
          Result.bind
            (get_string_answer ~required:true "installation_id" answers)
            (fun inst ->
              match
                FC.parse_module_addr (Printf.sprintf "addon:%s/%s" run_id inst)
              with
              | Ok a -> Ok (a, None)
              | Error detail ->
                  Error
                    (Invalid_answer { field_id = "installation_id"; detail })))
  | Tpl_tool ->
      Result.bind (get_string_answer ~required:true "tool_name" answers)
        (fun raw ->
          match FC.parse_module_addr ("tool:" ^ raw) with
          | Ok a -> Ok (a, None)
          | Error detail ->
              Error (Invalid_answer { field_id = "tool_name"; detail }))
  | Tpl_utility_gate ->
      Result.bind (get_string_answer ~required:true "utility_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Error detail ->
              Error (Invalid_answer { field_id = "utility_id"; detail })
          | Ok slug ->
              Result.bind (ensure_unique_util_id slug) (fun s ->
                  Result.bind
                    (get_string_answer ~required:true "gate_expr" answers)
                    (fun expr ->
                      if String.equal expr "" then
                        Error
                          (Invalid_answer
                             {
                               field_id = "gate_expr";
                               detail = "gate expression must not be blank";
                             })
                      else
                        Ok
                          ( FC.Mod_utility s,
                            Some
                              {
                                id = s;
                                kind = FC.Util_gate;
                                gate_expr = Some expr;
                              } ))))
  | Tpl_utility_switch ->
      Result.bind (get_string_answer ~required:true "utility_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Error detail ->
              Error (Invalid_answer { field_id = "utility_id"; detail })
          | Ok slug ->
              Result.bind (ensure_unique_util_id slug) (fun s ->
                  Result.map
                    (fun branches ->
                      ( FC.Mod_utility s,
                        Some
                          {
                            id = s;
                            kind = FC.Util_switch branches;
                            gate_expr = None;
                          } ))
                    (get_string_list_answer ~min_items:1 "branches" answers)))

type commit_outcome =
  | Committed of dock_commit
  | Commit_failed of intake_error
  | Need_feedback_questions of intake_question list

let outcome_of_result = function
  | Ok commit -> Committed commit
  | Error err -> Commit_failed err

let resolve_cable_meta_from_answers ~answers ~use_feedback_answers ~is_feedback
    (cable : BL.cable_edge) : (committed_cable_meta, intake_error) result =
  let port = cable.BL.to_jack.FC.port in
  let default_wake = default_wake_of_in_port port in
  let default_exclude = default_exclude_of_in_port ~is_feedback port in
  if not use_feedback_answers then
    Ok { cable; wake = default_wake; exclude_actor = default_exclude }
  else
    let wake_res =
      Result.bind
        (get_string_answer ~required:false
           ~default:(FC.wake_mode_to_string default_wake) "wake_mode" answers)
        (fun raw ->
          match FC.wake_mode_of_string raw with
          | Some w when FC.equal_wake_mode w FC.Wake_steer && not (FC.allows_steer cable.from_jack cable.to_jack) ->
              Error (Invalid_answer
                { field_id = "wake_mode"; detail = "steer requires a direct add-on output to a Keeper inbox" })
          | Some w -> Ok w
          | None ->
              Error
                (Invalid_answer
                   {
                     field_id = "wake_mode";
                     detail = "expected steer, now, at_tick, or carry";
                   }))
    in
    Result.bind wake_res (fun wake ->
        Result.map
          (fun exclude_actor -> { cable; wake; exclude_actor })
          (get_bool_answer ~default:default_exclude "exclude_actor" answers))

let validate_splice_cables ~utilities ~walks (c_in : BL.cable_edge)
    (c_out : BL.cable_edge) : (unit, intake_error) result =
  match FC.validate_out_jack ~utilities ~walks c_out.BL.from_jack with
  | Error errs -> (
      match List.find_opt is_undeclared_switch_branch errs with
      | Some e ->
          Error
            (Invalid_answer
               { field_id = "out_port"; detail = FC.jack_error_to_string e })
      | None ->
          Error
            (Commit_refused
               (Refuse_no_compatible_ports
                  (String.concat "; " (List.map FC.jack_error_to_string errs)))))
  | Ok () -> (
      match
        validate_cable_jacks ~utilities ~walks c_in.BL.from_jack
          c_in.BL.to_jack
      with
      | Error reason -> Error (Commit_refused reason)
      | Ok () -> (
          match
            validate_cable_jacks ~utilities ~walks c_out.BL.from_jack
              c_out.BL.to_jack
          with
          | Error reason -> Error (Commit_refused reason)
          | Ok () -> Ok ()))

let commit_splice ~(ctx : patch_context) ~(asked_fields : string list)
    ~cable_id ~require_explicit_out_port ~optional_in_port_default
    ~(resolved : (FC.module_addr * utility_decl list, intake_error) result)
    ~(answers : (string * intake_answer) list) : commit_outcome =
  match find_cable ctx.cables cable_id with
  | None -> Commit_failed (Commit_refused (Refuse_cable_not_found cable_id))
  | Some orig -> (
      let kept =
        List.filter
          (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
          ctx.cables
      in
      let pre =
        Result.bind resolved (fun (addr, next_utils) ->
            let ctx' = { ctx with utilities = next_utils } in
            let in_res =
              match candidate_in_options ~place:In_a_splice ctx' addr with
              | In_available { options; default_key; _ } ->
                  if optional_in_port_default then
                    Result.bind
                      (get_string_answer ~required:false ?default:default_key
                         "in_port" answers)
                      (fun port_key ->
                        resolve_in_port_choice addr ~port_key ~answers)
                  else
                    let filtered, _ =
                      filter_in_options_for_out ~cables:kept orig.BL.from_jack
                        addr options default_key
                    in
                    (match
                       (filtered, List.assoc_opt "in_port" answers)
                     with
                    | [ single ], None ->
                        resolve_in_port_choice addr ~port_key:single.key
                          ~answers
                    | _ :: _, (Some _ | None) ->
                        Result.bind
                          (get_string_answer ~required:true "in_port" answers)
                          (fun port_key ->
                            resolve_in_port_choice addr ~port_key ~answers)
                    | [], (Some _ | None) ->
                        Error
                          (Commit_refused
                             (Refuse_no_compatible_ports
                                (FC.module_addr_to_string addr))))
              | In_output_only ->
                  Error
                    (Commit_refused
                       (Refuse_output_only_target
                          (FC.module_addr_to_string addr)))
              | In_blocked_by_authority ->
                  Error
                    (Commit_refused
                       (Refuse_operator_authority_required
                          (FC.module_addr_to_string addr)))
              | In_empty ->
                  Error
                    (Commit_refused
                       (Refuse_no_compatible_ports
                          (FC.module_addr_to_string addr)))
            in
            Result.bind in_res (fun mid_in ->
                let out_res =
                  if require_explicit_out_port then
                    Result.bind
                      (get_string_answer ~required:true "out_port" answers)
                      (fun port_key -> resolve_out_port_choice addr ~port_key)
                  else
                    let out_opts =
                      candidate_out_options ~place:In_a_splice ctx' addr
                      |> filter_out_options_for_in ~cables:kept addr
                           orig.BL.to_jack
                    in
                    match (out_opts, List.assoc_opt "out_port" answers) with
                    | [ single ], None ->
                        resolve_out_port_choice addr ~port_key:single.key
                    | _ :: _, (Some _ | None) ->
                        Result.bind
                          (get_string_answer ~required:true "out_port" answers)
                          (fun port_key ->
                            resolve_out_port_choice addr ~port_key)
                    | [], (Some _ | None) ->
                        Error
                          (Commit_refused
                             (Refuse_no_compatible_ports
                                (FC.module_addr_to_string addr)))
                in
                Result.bind out_res (fun mid_out ->
                    Result.bind
                      (check_operator_promotion ~ctx:ctx' ~in_j:mid_in ~answers)
                      (fun next_auth ->
                        let util_pairs = utility_pairs_of next_utils in
                        let used_ids =
                          List.map (fun (e : BL.cable_edge) -> e.BL.id) kept
                        in
                        let id_in =
                          alloc_cable_id used_ids (cable_id ^ "-in")
                        in
                        let id_out =
                          alloc_cable_id (id_in :: used_ids) (cable_id ^ "-out")
                        in
                        let c_in : BL.cable_edge =
                          {
                            BL.id = id_in;
                            BL.from_jack = orig.BL.from_jack;
                            BL.to_jack = mid_in;
                          }
                        in
                        let c_out : BL.cable_edge =
                          {
                            BL.id = id_out;
                            BL.from_jack = mid_out;
                            BL.to_jack = orig.BL.to_jack;
                          }
                        in
                        Result.bind
                          (validate_splice_cables ~utilities:util_pairs
                             ~walks:(walk_ids_of ctx.walks) c_in c_out)
                          (fun () ->
                            if cable_exists kept c_in.BL.from_jack c_in.BL.to_jack
                            then
                              Error
                                (Commit_refused
                                   (Refuse_duplicate_cable
                                      (Printf.sprintf "%s -> %s"
                                         (FC.out_jack_to_string c_in.BL.from_jack)
                                         (FC.in_jack_to_string c_in.BL.to_jack))))
                            else if
                              cable_exists (c_in :: kept) c_out.BL.from_jack
                                c_out.BL.to_jack
                            then
                              Error
                                (Commit_refused
                                   (Refuse_duplicate_cable
                                      (Printf.sprintf "%s -> %s"
                                         (FC.out_jack_to_string c_out.BL.from_jack)
                                         (FC.in_jack_to_string c_out.BL.to_jack))))
                            else
                              let next_cables = kept @ [ c_in; c_out ] in
                              Result.map
                                (fun () ->
                                  (addr, next_utils, next_auth, c_in, c_out, next_cables))
                                (Result.map_error
                                   (fun r -> Commit_refused r)
                                   (check_cycles_with_edges ctx'
                                      (module_edges_of_cables next_cables))))))))
      in
      match pre with
      | Error err -> Commit_failed err
      | Ok (addr, next_utils, next_auth, c_in, c_out, next_cables) ->
          let in_fb, out_fb =
            splice_feedback_flags ~cables:ctx.cables ~cable_id ~orig addr
          in
          let feedback_already_handled =
            List.exists (String.equal "exclude_actor") asked_fields
            || Option.is_some (List.assoc_opt "exclude_actor" answers)
            || Option.is_some (List.assoc_opt "wake_mode" answers)
          in
          if (in_fb || out_fb) && not feedback_already_handled then
            Need_feedback_questions
              (feedback_questions
                 ~default_wake:
                   (splice_feedback_default_wake ~orig ~in_fb ~out_fb))
          else
            outcome_of_result
              (Result.bind
                 (resolve_cable_meta_from_answers ~answers
                    ~use_feedback_answers:in_fb ~is_feedback:in_fb c_in)
                 (fun meta_in ->
                   Result.bind
                     (resolve_cable_meta_from_answers ~answers
                        ~use_feedback_answers:out_fb ~is_feedback:out_fb c_out)
                     (fun meta_out ->
                       let next_mounted = add_mounted_unique ctx.mounted addr in
                       Result.map_error
                         (fun e -> Layout_failed e)
                         (BL.compute ~mounted:next_mounted ~bays:ctx.bays
                            ~cables:next_cables ())
                       |> Result.map (fun layout ->
                              {
                                operator_authority = next_auth;
                                utilities = next_utils;
                                mounted = next_mounted;
                                bays = ctx.bays;
                                cables = next_cables;
                                added_cables = [ meta_in; meta_out ];
                                removed_cable_ids = [ cable_id ];
                                focus_module = Some addr;
                                layout;
                              })))))

let commit_direct_cable ~(ctx : patch_context) ~(from_j : FC.out_jack)
    ~(to_j : FC.in_jack) ~(answers : (string * intake_answer) list) :
    (dock_commit, intake_error) result =
  if cable_exists ctx.cables from_j to_j then
    Error
      (Commit_refused
         (Refuse_duplicate_cable
            (Printf.sprintf "%s -> %s"
               (FC.out_jack_to_string from_j)
               (FC.in_jack_to_string to_j))))
  else
    let util_pairs = utility_pairs_of ctx.utilities in
    match
      validate_cable_jacks ~utilities:util_pairs
        ~walks:(walk_ids_of ctx.walks) from_j to_j
    with
    | Error reason -> Error (Commit_refused reason)
    | Ok () ->
        Result.bind (check_operator_promotion ~ctx ~in_j:to_j ~answers)
          (fun next_auth ->
            let is_feedback =
              has_directed_path ~cables:ctx.cables ~start:to_j.FC.target
                ~goal:from_j.FC.owner
            in
            let used_ids =
              List.map (fun (e : BL.cable_edge) -> e.BL.id) ctx.cables
            in
            let new_id =
              alloc_cable_id used_ids
                (Printf.sprintf "cable-%d" (List.length ctx.cables + 1))
            in
            let new_cable : BL.cable_edge =
              { BL.id = new_id; BL.from_jack = from_j; BL.to_jack = to_j }
            in
            Result.bind
              (resolve_cable_meta_from_answers ~answers
                 ~use_feedback_answers:true ~is_feedback new_cable)
              (fun meta ->
                let next_cables = ctx.cables @ [ new_cable ] in
                Result.bind
                  (Result.map_error
                     (fun r -> Commit_refused r)
                     (check_cycles_with_edges ctx
                        (module_edges_of_cables next_cables)))
                  (fun () ->
                    Result.map_error
                      (fun e -> Layout_failed e)
                      (BL.compute ~mounted:ctx.mounted ~bays:ctx.bays
                         ~cables:next_cables ())
                    |> Result.map (fun layout ->
                           {
                             operator_authority = next_auth;
                             utilities = ctx.utilities;
                             mounted = ctx.mounted;
                             bays = ctx.bays;
                             cables = next_cables;
                             added_cables = [ meta ];
                             removed_cable_ids = [];
                             focus_module = Some to_j.FC.target;
                             layout;
                           }))))

let commit_drop ~(ctx : patch_context) ~(asked_fields : string list)
    ~(subject : drag_subject) ~(target : snap_target)
    ~(answers : (string * intake_answer) list) : commit_outcome =
  match evaluate_target_compatibility ~ctx ~subject target with
  | Error r -> Commit_failed (Commit_refused r)
  | Ok () -> (
      match (subject, target) with
      | Drag_module_bound addr, Snap_bay_gap { insert_index } ->
          outcome_of_result
            (Result.bind
               (Result.map_error (fun e -> Layout_failed e) (baseline_layout ctx))
               (fun base_layout ->
                 let next_bays =
                   apply_module_bay_drop base_layout addr (`Gap insert_index)
                 in
                 let next_mounted = add_mounted_unique ctx.mounted addr in
                 Result.map_error (fun e -> Layout_failed e)
                   (BL.compute ~mounted:next_mounted ~bays:next_bays
                      ~cables:ctx.cables ())
                 |> Result.map (fun layout ->
                        {
                          operator_authority = ctx.operator_authority;
                          utilities = ctx.utilities;
                          mounted = next_mounted;
                          bays = next_bays;
                          cables = ctx.cables;
                          added_cables = [];
                          removed_cable_ids = [];
                          focus_module = Some addr;
                          layout;
                        })))
      | Drag_module_bound addr, Snap_bay_slot { bay_index; slot_index } ->
          outcome_of_result
            (Result.bind
               (Result.map_error (fun e -> Layout_failed e) (baseline_layout ctx))
               (fun base_layout ->
                 let next_bays =
                   apply_module_bay_drop base_layout addr
                     (`Slot (bay_index, slot_index))
                 in
                 let next_mounted = add_mounted_unique ctx.mounted addr in
                 Result.map_error (fun e -> Layout_failed e)
                   (BL.compute ~mounted:next_mounted ~bays:next_bays
                      ~cables:ctx.cables ())
                 |> Result.map (fun layout ->
                        {
                          operator_authority = ctx.operator_authority;
                          utilities = ctx.utilities;
                          mounted = next_mounted;
                          bays = next_bays;
                          cables = ctx.cables;
                          added_cables = [];
                          removed_cable_ids = [];
                          focus_module = Some addr;
                          layout;
                        })))
      | Drag_module_template tpl, Snap_bay_gap { insert_index } ->
          outcome_of_result
            (Result.bind (resolve_template_module ctx tpl answers)
               (fun (addr, util_opt) ->
                 let next_utils =
                   match util_opt with
                   | None -> ctx.utilities
                   | Some u -> ctx.utilities @ [ u ]
                 in
                 Result.bind
                   (Result.map_error
                      (fun e -> Layout_failed e)
                      (baseline_layout ctx))
                   (fun base_layout ->
                     let next_bays =
                       apply_module_bay_drop base_layout addr (`Gap insert_index)
                     in
                     let next_mounted = add_mounted_unique ctx.mounted addr in
                     Result.map_error (fun e -> Layout_failed e)
                       (BL.compute ~mounted:next_mounted ~bays:next_bays
                          ~cables:ctx.cables ())
                     |> Result.map (fun layout ->
                            {
                              operator_authority = ctx.operator_authority;
                              utilities = next_utils;
                              mounted = next_mounted;
                              bays = next_bays;
                              cables = ctx.cables;
                              added_cables = [];
                              removed_cable_ids = [];
                              focus_module = Some addr;
                              layout;
                            }))))
      | Drag_module_template tpl, Snap_bay_slot { bay_index; slot_index } ->
          outcome_of_result
            (Result.bind (resolve_template_module ctx tpl answers)
               (fun (addr, util_opt) ->
                 let next_utils =
                   match util_opt with
                   | None -> ctx.utilities
                   | Some u -> ctx.utilities @ [ u ]
                 in
                 Result.bind
                   (Result.map_error
                      (fun e -> Layout_failed e)
                      (baseline_layout ctx))
                   (fun base_layout ->
                     let next_bays =
                       apply_module_bay_drop base_layout addr
                         (`Slot (bay_index, slot_index))
                     in
                     let next_mounted = add_mounted_unique ctx.mounted addr in
                     Result.map_error (fun e -> Layout_failed e)
                       (BL.compute ~mounted:next_mounted ~bays:next_bays
                          ~cables:ctx.cables ())
                     |> Result.map (fun layout ->
                            {
                              operator_authority = ctx.operator_authority;
                              utilities = next_utils;
                              mounted = next_mounted;
                              bays = next_bays;
                              cables = ctx.cables;
                              added_cables = [];
                              removed_cable_ids = [];
                              focus_module = Some addr;
                              layout;
                            }))))
      | Drag_module_bound addr, Snap_cable_splice { cable_id } ->
          commit_splice ~ctx ~asked_fields ~cable_id
            ~require_explicit_out_port:false ~optional_in_port_default:false
            ~resolved:(Ok (addr, ctx.utilities))
            ~answers
      | Drag_module_template tpl, Snap_cable_splice { cable_id } ->
          let require_explicit_out_port =
            match tpl with
            | Tpl_group | Tpl_utility_switch | Tpl_addon -> true
            | Tpl_keeper
            | Tpl_goal
            | Tpl_fusion
            | Tpl_board
            | Tpl_schedule
            | Tpl_tool
            | Tpl_utility_gate ->
                false
          in
          let optional_in_port_default =
            match tpl with
            | Tpl_addon -> true
            | Tpl_keeper
            | Tpl_group
            | Tpl_goal
            | Tpl_fusion
            | Tpl_board
            | Tpl_schedule
            | Tpl_tool
            | Tpl_utility_gate
            | Tpl_utility_switch ->
                false
          in
          let resolved =
            Result.map
              (fun (a, u_opt) ->
                let us =
                  match u_opt with
                  | None -> ctx.utilities
                  | Some u -> ctx.utilities @ [ u ]
                in
                (a, us))
              (resolve_template_module ctx tpl answers)
          in
          commit_splice ~ctx ~asked_fields ~cable_id ~require_explicit_out_port
            ~optional_in_port_default ~resolved ~answers
      | Drag_cable_from_jack from_j, Snap_in_jack to_j ->
          outcome_of_result (commit_direct_cable ~ctx ~from_j ~to_j ~answers)
      | ( ( Drag_cable_from_jack { FC.owner = src_module; FC.port = _ }
          | Drag_cable_from_card src_module ),
          ( Snap_in_jack { FC.target = dst_module; FC.port = _ }
          | Snap_in_card dst_module ) ) ->
          let resolve_src = function
            | Drag_cable_from_jack j -> Ok j
            | Drag_cable_from_card a -> (
                let raw_opts =
                  candidate_out_options ~place:(At_an_end_facing dst_module) ctx
                    a
                in
                let opts =
                  match target with
                  | Snap_in_jack in_j ->
                      filter_out_options_for_in ~cables:ctx.cables a in_j
                        raw_opts
                  | Snap_in_card _
                  | Snap_bay_gap _
                  | Snap_bay_slot _
                  | Snap_cable_splice _ ->
                      raw_opts
                in
                match (opts, List.assoc_opt "out_port" answers) with
                | [ single ], None ->
                    resolve_out_port_choice a ~port_key:single.key
                | _ :: _, (Some _ | None) ->
                    Result.bind
                      (get_string_answer ~required:true "out_port" answers)
                      (fun port_key -> resolve_out_port_choice a ~port_key)
                | [], (Some _ | None) ->
                    Error
                      (Commit_refused
                         (Refuse_no_compatible_ports
                            (FC.module_addr_to_string a))))
            | Drag_module_bound _ | Drag_module_template _ ->
                Error
                  (Commit_refused
                     (Refuse_invalid_subject_target_pair "expected cable subject"))
          in
          let resolve_dst = function
            | Snap_in_jack j -> Ok j
            | Snap_in_card a -> (
                match
                  candidate_in_options ~place:(At_an_end_facing src_module) ctx
                    a
                with
                | In_available { options; default_key; _ } -> (
                    let filtered =
                      match subject with
                      | Drag_cable_from_jack out_j ->
                          fst
                            (filter_in_options_for_out ~cables:ctx.cables out_j a
                               options default_key)
                      | Drag_cable_from_card _
                      | Drag_module_bound _
                      | Drag_module_template _ ->
                          options
                    in
                    match (filtered, List.assoc_opt "in_port" answers) with
                    | [ single ], None ->
                        resolve_in_port_choice a ~port_key:single.key ~answers
                    | _ :: _, (Some _ | None) ->
                        Result.bind
                          (get_string_answer ~required:true "in_port" answers)
                          (fun port_key ->
                            resolve_in_port_choice a ~port_key ~answers)
                    | [], (Some _ | None) ->
                        Error
                          (Commit_refused
                             (Refuse_no_compatible_ports
                                (FC.module_addr_to_string a))))
                | In_output_only ->
                    Error
                      (Commit_refused
                         (Refuse_output_only_target
                            (FC.module_addr_to_string a)))
                | In_blocked_by_authority ->
                    Error
                      (Commit_refused
                         (Refuse_operator_authority_required
                            (FC.module_addr_to_string a)))
                | In_empty ->
                    Error
                      (Commit_refused
                         (Refuse_no_compatible_ports
                            (FC.module_addr_to_string a))))
            | Snap_bay_gap _ | Snap_bay_slot _ | Snap_cable_splice _ ->
                Error
                  (Commit_refused
                     (Refuse_invalid_subject_target_pair "expected cable target"))
          in
          outcome_of_result
            (Result.bind (resolve_src subject) (fun from_j ->
                 Result.bind (resolve_dst target) (fun to_j ->
                     commit_direct_cable ~ctx ~from_j ~to_j ~answers)))
      | (Drag_module_bound _ | Drag_module_template _), (Snap_in_jack _ | Snap_in_card _)
      | ( (Drag_cable_from_jack _ | Drag_cable_from_card _),
          (Snap_bay_gap _ | Snap_bay_slot _ | Snap_cable_splice _) ) ->
          Commit_failed
            (Commit_refused
               (Refuse_invalid_subject_target_pair "incompatible drag pair")))

(* ------------------------------------------------------------------------- *)
(* Public finite-state machine transitions & JSON projection                 *)
(* ------------------------------------------------------------------------- *)

let start_drag subject =
  Session_dragging { subject; latch = None; last_refused = None }

let move_drag ~(ctx : patch_context) ~(thresholds : snap_thresholds)
    ~(pointer : point2d) ~(candidates : snap_candidate list) = function
  | Session_idle -> Session_idle
  | Session_awaiting_intake _ as frozen -> frozen
  | Session_dragging { subject; latch; last_refused = _ } -> (
      match
        resolve_pointer_snap ~ctx ~thresholds ~subject ~current_latch:latch
          ~pointer ~candidates
      with
      | Snap_free ->
          Session_dragging { subject; latch = None; last_refused = None }
      | Snap_latched next_latch ->
          Session_dragging
            { subject; latch = Some next_latch; last_refused = None }
      | Snap_near_refused { target; distance; reason } ->
          Session_dragging
            {
              subject;
              latch = None;
              last_refused = Some (target, distance, reason);
            })

let drop_drag ~(ctx : patch_context) = function
  | Session_idle -> Error No_latched_target
  | Session_awaiting_intake { latch; questions; _ } as s ->
      Ok (s, Drop_awaiting_intake { latch; questions })
  | Session_dragging { latch = None; _ } -> Ok (Session_idle, Drop_no_target)
  | Session_dragging { subject; latch = Some latch; last_refused = _ } -> (
      match evaluate_target_compatibility ~ctx ~subject latch.target with
      | Error reason -> Error (Commit_refused reason)
      | Ok () -> (
          match questions_for_drop ~ctx ~subject latch.target with
          | [] -> (
              match
                commit_drop ~ctx ~asked_fields:[] ~subject ~target:latch.target
                  ~answers:[]
              with
              | Committed commit -> Ok (Session_idle, Drop_committed commit)
              | Commit_failed err -> Error err
              | Need_feedback_questions fb_qs ->
                  let next_state =
                    Session_awaiting_intake
                      {
                        subject;
                        latch;
                        questions = fb_qs;
                        draft_answers = [];
                      }
                  in
                  Ok
                    ( next_state,
                      Drop_awaiting_intake { latch; questions = fb_qs } ))
          | questions ->
              let next_state =
                Session_awaiting_intake
                  { subject; latch; questions; draft_answers = [] }
              in
              Ok (next_state, Drop_awaiting_intake { latch; questions })))

let submit_intake ~(ctx : patch_context)
    ~(answers : (string * intake_answer) list) = function
  | (Session_idle | Session_dragging _) as s ->
      Error (s, No_active_intake_session)
  | Session_awaiting_intake { subject; latch; questions; draft_answers } -> (
      let merged = merge_answers ~prev:draft_answers ~incoming:answers in
      let preserved =
        Session_awaiting_intake
          { subject; latch; questions; draft_answers = merged }
      in
      let asked_fields =
        List.map (fun (q : intake_question) -> q.field_id) questions
      in
      match
        commit_drop ~ctx ~asked_fields ~subject ~target:latch.target
          ~answers:merged
      with
      | Committed commit -> Ok (Session_idle, commit)
      | Commit_failed err -> Error (preserved, err)
      | Need_feedback_questions fb_qs ->
          let updated =
            Session_awaiting_intake
              {
                subject;
                latch;
                questions = questions @ fb_qs;
                draft_answers = merged;
              }
          in
          Error (updated, Missing_required_answer "exclude_actor"))

let cancel_session = function
  | Session_idle | Session_dragging _ | Session_awaiting_intake _ -> Session_idle

let snap_target_to_yojson = function
  | Snap_bay_gap { insert_index } ->
      `Assoc [ ("kind", `String "bay_gap"); ("insert_index", `Int insert_index) ]
  | Snap_bay_slot { bay_index; slot_index } ->
      `Assoc
        [
          ("kind", `String "bay_slot");
          ("bay_index", `Int bay_index);
          ("slot_index", `Int slot_index);
        ]
  | Snap_cable_splice { cable_id } ->
      `Assoc [ ("kind", `String "cable_splice"); ("cable_id", `String cable_id) ]
  | Snap_in_jack j ->
      `Assoc
        [ ("kind", `String "in_jack"); ("jack", `String (FC.in_jack_to_string j)) ]
  | Snap_in_card a ->
      `Assoc
        [
          ("kind", `String "in_card");
          ("module", `String (FC.module_addr_to_string a));
        ]

let latch_to_yojson (l : sticky_latch) =
  `Assoc
    [
      ("target", snap_target_to_yojson l.target);
      ("x", `Float l.anchor.x);
      ("y", `Float l.anchor.y);
      ("distance", `Float l.distance);
    ]

let subject_to_yojson = function
  | Drag_module_bound a ->
      `Assoc
        [
          ("kind", `String "module_bound");
          ("module", `String (FC.module_addr_to_string a));
        ]
  | Drag_module_template tpl ->
      `Assoc
        [
          ("kind", `String "module_template");
          ("template", `String (module_template_to_string tpl));
        ]
  | Drag_cable_from_jack j ->
      `Assoc
        [
          ("kind", `String "cable_from_jack");
          ("jack", `String (FC.out_jack_to_string j));
        ]
  | Drag_cable_from_card a ->
      `Assoc
        [
          ("kind", `String "cable_from_card");
          ("module", `String (FC.module_addr_to_string a));
        ]

let question_kind_to_yojson = function
  | Q_ident { placeholder; suggestions } ->
      `Assoc
        [
          ("kind", `String "ident");
          ("placeholder", `String placeholder);
          ("suggestions", `List (List.map (fun s -> `String s) suggestions));
        ]
  | Q_slug { placeholder; suggestions } ->
      `Assoc
        [
          ("kind", `String "slug");
          ("placeholder", `String placeholder);
          ("suggestions", `List (List.map (fun s -> `String s) suggestions));
        ]
  | Q_select_one { options; default_key } ->
      `Assoc
        [
          ("kind", `String "select_one");
          ( "options",
            `List
              (List.map
                 (fun (o : intake_option) ->
                   `Assoc [ ("key", `String o.key); ("label", `String o.label) ])
                 options) );
          ( "default_key",
            match default_key with None -> `Null | Some k -> `String k );
        ]
  | Q_positive_int { min_value; default_value } ->
      `Assoc
        [
          ("kind", `String "positive_int");
          ("min_value", `Int min_value);
          ("default_value", `Int default_value);
        ]
  | Q_string_list { min_items; default_items } ->
      `Assoc
        [
          ("kind", `String "string_list");
          ("min_items", `Int min_items);
          ("default_items", `List (List.map (fun s -> `String s) default_items));
        ]
  | Q_bool { default_value } ->
      `Assoc [ ("kind", `String "bool"); ("default_value", `Bool default_value) ]
  | Q_confirm_operator_authority { detail } ->
      `Assoc
        [
          ("kind", `String "confirm_operator_authority");
          ("detail", `String detail);
        ]

let answer_to_yojson = function
  | Ans_string s -> `String s
  | Ans_int n -> `Int n
  | Ans_bool b -> `Bool b
  | Ans_string_list xs -> `List (List.map (fun s -> `String s) xs)

let session_to_yojson = function
  | Session_idle -> `Assoc [ ("state", `String "idle") ]
  | Session_dragging { subject; latch; last_refused } ->
      `Assoc
        [
          ("state", `String "dragging");
          ("subject", subject_to_yojson subject);
          ( "latch",
            match latch with None -> `Null | Some l -> latch_to_yojson l );
          ( "last_refused",
            match last_refused with
            | None -> `Null
            | Some (t, d, r) ->
                `Assoc
                  [
                    ("target", snap_target_to_yojson t);
                    ("distance", `Float d);
                    ("reason", `String (refusal_reason_to_string r));
                  ] );
        ]
  | Session_awaiting_intake { subject; latch; questions; draft_answers } ->
      `Assoc
        [
          ("state", `String "awaiting_intake");
          ("subject", subject_to_yojson subject);
          ("latch", latch_to_yojson latch);
          ( "questions",
            `List
              (List.map
                 (fun (q : intake_question) ->
                   `Assoc
                     [
                       ("field_id", `String q.field_id);
                       ("prompt_ko", `String q.prompt_ko);
                       ("required", `Bool q.required);
                       ("spec", question_kind_to_yojson q.kind);
                     ])
                 questions) );
          ( "draft_answers",
            `Assoc
              (List.map (fun (k, v) -> (k, answer_to_yojson v)) draft_answers) );
        ]
