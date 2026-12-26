module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

(* Where a card sits on the cable its jacks are offered for. *)
type cable_place =
  | In_a_splice
      (** The card is put into a cable it neither starts nor ends: the cable
          wakes it, and it passes on the end of that turn. *)
  | At_an_end_facing of FC.module_addr
      (** A cable is drawn between the card and this module, the one at the
          cable's other end. *)

(* A Keeper's request and reply cables both return to the same Keeper.
   Offer connector jacks only between a Keeper card and itself.
   The dock uses [Patchbay_drop_board.can_use_operator_ports] because
   it does not know who owns each card. Saving checks the actual pair
   of ports and the patch's authority for that Keeper. *)
let offers_connector_path ~(place : cable_place) (ctx : Patchbay_drop_board.patch_context)
    (keeper_card : FC.module_addr) =
  match place with
  | In_a_splice -> false
  | At_an_end_facing other ->
      FC.equal_module_addr other keeper_card && Patchbay_drop_board.can_use_operator_ports ctx

let named_port key name =
  { Patchbay_drop_intake.key; label = Printf.sprintf "%s (%s)" name key }

(* The choices on a card and the concrete jacks used to evaluate that card
   must describe the same inputs. The cable's writer filter is independent. *)
let keeper_inputs ~place ctx card =
  let inbox = FC.In_keeper_inbox, "받은함" in
  if offers_connector_path ~place ctx card then
    [ inbox; FC.In_connector_turn, "채널 턴"; FC.In_connector_reply, "채널로 답장"
    ; FC.In_tool_run, "도구 실행" ]
  else [ inbox ]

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
  | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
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
  | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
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

let check_cycles_with_edges (ctx : Patchbay_drop_board.patch_context) candidate_edges =
  let current_entry : FC.patch_edges =
    { FC.patch_id = ctx.Patchbay_drop_board.patch_id; FC.edges = candidate_edges }
  in
  let peers =
    List.filter
      (fun (p : FC.patch_edges) -> not (String.equal p.FC.patch_id ctx.Patchbay_drop_board.patch_id))
      ctx.Patchbay_drop_board.peer_patches
  in
  match FC.validate_turnless_cycles (current_entry :: peers) with
  | Ok () -> Ok ()
  | Error errs -> Error (Patchbay_drop_board.Refuse_turnless_cycle errs)

let check_pair (from_j : FC.out_jack) (to_j : FC.in_jack) =
  if Patchbay_path_jacks.compatible from_j to_j then
    Result.map_error
      (fun err -> Patchbay_drop_board.Refuse_incompatible_payload_refs (FC.jack_error_to_string err))
      (FC.validate_cable_payload_refs from_j to_j)
  else
    Error (Patchbay_drop_board.Refuse_no_compatible_ports
             (Printf.sprintf
                "%s -> %s: choose the matching input on the same Keeper"
                (FC.out_jack_to_string from_j) (FC.in_jack_to_string to_j)))

let validate_cable_jacks ~utilities ~walks (from_j : FC.out_jack)
    (to_j : FC.in_jack) =
  match FC.validate_out_jack ~utilities ~walks from_j with
  | Error errs ->
      Error
        (Patchbay_drop_board.Refuse_no_compatible_ports
           (String.concat "; " (List.map FC.jack_error_to_string errs)))
  | Ok () -> (
      match FC.validate_in_jack ~utilities ~walks to_j with
      | Error errs ->
          Error
            (Patchbay_drop_board.Refuse_no_compatible_ports
               (String.concat "; " (List.map FC.jack_error_to_string errs)))
      | Ok () -> check_pair from_j to_j)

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

let check_out_options : Patchbay_drop_intake.intake_option list =
  let opt p label = { Patchbay_drop_intake.key = FC.out_port_to_string p; label } in
  [
    opt FC.Out_check_passed "검사 통과 (check_passed)";
    opt FC.Out_check_failed "검사 실패 (check_failed)";
    opt FC.Out_check_stopped "검사 멈춤 (check_stopped)";
    opt FC.Out_check_invalid "검사 판정 없음 (check_invalid)";
  ]

let group_out_options : Patchbay_drop_intake.intake_option list =
  let opt p label = { Patchbay_drop_intake.key = FC.out_port_to_string p; label } in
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
  | Ok j when Patchbay_port_candidate.legacy_output j ->
      Error (Patchbay_drop_intake.Invalid_answer { field_id = "out_port"; detail = "No event source for " ^ raw })
  | Ok j -> Ok j
  | Error detail -> Error (Patchbay_drop_intake.Invalid_answer { field_id = "out_port"; detail })

(* Resolve a card's answer in exactly the same way when asking for a
   port's extra fields and when committing the connection. *)
let choose_output addr options answers =
  match options, List.assoc_opt "out_port" answers with
  | [ single ], None -> resolve_out_port_choice addr ~port_key:single.Patchbay_drop_intake.key
  | _ :: _, (Some _ | None) ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "out_port" answers)
        (fun port_key ->
          Result.bind (resolve_out_port_choice addr ~port_key) (fun jack ->
            if FC.followed_by_host jack.port
               && not (List.exists
                         (fun (opt : Patchbay_drop_intake.intake_option) -> String.equal opt.key port_key)
                         options)
            then Error (Patchbay_drop_intake.Commit_refused
                          (Patchbay_drop_board.Refuse_no_compatible_ports (FC.out_jack_to_string jack)))
            else Ok jack))
  | [], (Some _ | None) ->
      Error (Patchbay_drop_intake.Commit_refused
               (Patchbay_drop_board.Refuse_no_compatible_ports (FC.module_addr_to_string addr)))

let candidate_out_options ~(place : cable_place) (ctx : Patchbay_drop_board.patch_context)
    (addr : FC.module_addr) : Patchbay_drop_intake.intake_option list =
  let opt p label = { Patchbay_drop_intake.key = FC.out_port_to_string p; label } in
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
            named_port (FC.out_port_to_string FC.Out_connector_message) "채널 메시지";
            named_port (FC.out_port_to_string FC.Out_owner_mention) "주인을 부른 채널 글";
            named_port (FC.out_port_to_string (FC.Out_connector_answer { review = None })) "채널 답변";
            named_port (FC.out_port_to_string (FC.Out_tool_input { judge = None })) "도구 호출";
          ]
        else [])
  | FC.Mod_group _ -> group_out_options
  | FC.Mod_goal _ ->
      [
        opt FC.Out_goal_phase_changed "단계 변경 (phase_changed)";
        opt FC.Out_goal_executing "실행 중 (executing)";
        opt FC.Out_goal_verifying "검증 중 (verifying)";
        opt FC.Out_goal_awaiting_confirmation "확인 대기 (awaiting_confirmation)";
        opt FC.Out_goal_completed "완료 (completed)";
        opt FC.Out_goal_blocked "차단됨 (blocked)";
        opt FC.Out_goal_paused "일시정지 (paused)";
        opt FC.Out_goal_dropped "중단 (dropped)";
        opt FC.Out_goal_criterion_reviewed "성공 조건 심사 (criterion_reviewed)";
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
        opt FC.Out_schedule_tick "예약 실행 (tick)";
        opt FC.Out_all "전체 출력 (all)";
      ]
  | FC.Mod_addon { run_id; installation_id } -> (
      match Patchbay_drop_board.find_addon_entry ctx ~run_id ~installation_id with
      | None -> [ opt FC.Out_all "전체 출력 (all)" ]
      | Some entry ->
          let outs =
            List.map (fun o -> opt (FC.Out_addon_output o) ("출력: " ^ o)) entry.Patchbay_drop_board.outputs
          in
          let acts =
            List.map
              (fun a ->
                opt (FC.Out_addon_action_completed a) ("액션 완료: " ^ a))
              entry.Patchbay_drop_board.actions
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
      match Patchbay_drop_board.find_utility_decl ctx.Patchbay_drop_board.utilities uid with
      | None -> []
      | Some { Patchbay_drop_board.kind = FC.Util_gate | FC.Util_fusion_seat; _ } ->
          [ opt FC.Out_utility_fire "통과 (fire)" ]
      | Some { Patchbay_drop_board.kind = FC.Util_switch branches; _ } ->
          List.map
            (fun br -> opt (FC.Out_switch_branch br) ("분기: " ^ br))
            branches)
  | FC.Mod_walk wid ->
      if Patchbay_drop_board.declares_walk ctx wid then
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
      options : Patchbay_drop_intake.intake_option list;
      default_key : string option;
      has_operator_option : bool;
      is_group : bool;
    }

let candidate_in_options ~(place : cable_place) (ctx : Patchbay_drop_board.patch_context)
    (addr : FC.module_addr) =
  match addr with
  | FC.Mod_keeper (_ : string) ->
      let inputs = keeper_inputs ~place ctx addr in
      In_available
        {
          options = List.map (fun (port, label) -> named_port (FC.in_port_to_string port) label) inputs;
          default_key = Some (FC.in_port_to_string FC.In_keeper_inbox);
          has_operator_option = List.exists (fun (port, _) -> Patchbay_drop_board.is_operator_port port) inputs;
          is_group = false;
        }
  | FC.Mod_group _ ->
      In_available
        {
          options =
            [
              { Patchbay_drop_intake.key = "dispatch_one"; label = "구성원 1명 (dispatch_one)" };
              { Patchbay_drop_intake.key = "route_owner"; label = "원 작성자 (route_owner)" };
              { Patchbay_drop_intake.key = "broadcast"; label = "그룹 전체 (broadcast)" };
              { Patchbay_drop_intake.key = "quorum"; label = "k명 합동 (quorum:k)" };
            ];
          default_key = Some "dispatch_one";
          has_operator_option = false;
          is_group = true;
        }
  | FC.Mod_fusion _ ->
      if Patchbay_drop_board.can_use_operator_ports ctx then
        In_available
          {
            options =
              [ { Patchbay_drop_intake.key = "deliberate"; label = "패널+심판 심의 (deliberate)" } ];
            default_key = Some "deliberate";
            has_operator_option = true;
            is_group = false;
          }
      else
        In_blocked_by_authority
  | FC.Mod_addon { run_id; installation_id } -> (
      let entry = Patchbay_drop_board.find_addon_entry ctx ~run_id ~installation_id in
      let include_refresh =
        match entry with
        | None -> true
        | Some e -> e.Patchbay_drop_board.supports_refresh
      in
      let base =
        if include_refresh then
          [ { Patchbay_drop_intake.key = "refresh"; label = "관측 새로고침 (refresh)" } ]
        else []
      in
      let declared_acts =
        match entry with
        | None -> []
        | Some e -> e.Patchbay_drop_board.actions
      in
      let act_opts =
        if Patchbay_drop_board.can_use_operator_ports ctx then
          List.map
            (fun a -> { Patchbay_drop_intake.key = "act:" ^ a; label = "액션 실행: " ^ a })
            declared_acts
        else []
      in
      match base @ act_opts with
      | [] ->
          if (not (Patchbay_drop_board.can_use_operator_ports ctx)) && declared_acts <> [] then
            In_blocked_by_authority
          else In_empty
      | first :: _ as options ->
          In_available
            {
              options;
              default_key = Some first.Patchbay_drop_intake.key;
              has_operator_option = act_opts <> [];
              is_group = false;
            })
  | FC.Mod_utility uid -> (
      match Patchbay_drop_board.find_utility_decl ctx.Patchbay_drop_board.utilities uid with
      | None -> In_empty
      | Some { Patchbay_drop_board.kind = FC.Util_gate | FC.Util_switch _ | FC.Util_fusion_seat; _ } ->
          In_available
            {
              options = [ { Patchbay_drop_intake.key = "trigger"; label = "입력 (trigger)" } ];
              default_key = Some "trigger";
              has_operator_option = false;
              is_group = false;
            })
  | FC.Mod_walk wid ->
      if not (Patchbay_drop_board.declares_walk ctx wid) then In_empty
      else if Patchbay_drop_board.can_use_operator_ports ctx then
        In_available
          {
            options = [ named_port (FC.in_port_to_string FC.In_walk_run) "실행" ];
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

let baseline_layout (ctx : Patchbay_drop_board.patch_context) =
  BL.compute ~mounted:ctx.Patchbay_drop_board.mounted ~bays:ctx.Patchbay_drop_board.bays ~cables:ctx.Patchbay_drop_board.cables ()

let concrete_out_jacks ~(place : cable_place) (ctx : Patchbay_drop_board.patch_context)
    (src_addr : FC.module_addr) : FC.out_jack list =
  candidate_out_options ~place ctx src_addr
  |> List.filter_map (fun (o : Patchbay_drop_intake.intake_option) ->
         match
           FC.parse_out_jack
             (Printf.sprintf "%s.out.%s"
                (FC.module_addr_to_string src_addr)
                o.Patchbay_drop_intake.key)
         with
         | Ok j -> Some j
         | Error _ -> None)

type card_in_jacks =
  | Card_in_polyphonic_group
  | Card_in_finite of FC.in_jack list

let concrete_card_in_jacks ~(place : cable_place) (ctx : Patchbay_drop_board.patch_context)
    (dst_addr : FC.module_addr) : card_in_jacks =
  match dst_addr with
  | FC.Mod_group _ -> Card_in_polyphonic_group
  | FC.Mod_keeper (_ : string) ->
      Card_in_finite
        (List.map (fun (port, _) -> { FC.target = dst_addr; port })
           (keeper_inputs ~place ctx dst_addr))
  | FC.Mod_fusion _ ->
      if Patchbay_drop_board.can_use_operator_ports ctx then
        Card_in_finite
          [ { FC.target = dst_addr; FC.port = FC.In_fusion_deliberate } ]
      else
        Card_in_finite []
  | FC.Mod_addon { run_id; installation_id } ->
      let entry = Patchbay_drop_board.find_addon_entry ctx ~run_id ~installation_id in
      let include_refresh =
        match entry with
        | None -> true
        | Some e -> e.Patchbay_drop_board.supports_refresh
      in
      let base =
        if include_refresh then [ { FC.target = dst_addr; FC.port = FC.In_addon_refresh } ]
        else []
      in
      let acts =
        if Patchbay_drop_board.can_use_operator_ports ctx then
          match entry with
          | None -> []
          | Some e ->
              List.map
                (fun a -> { FC.target = dst_addr; FC.port = FC.In_addon_act a })
                e.Patchbay_drop_board.actions
        else
          []
      in
      Card_in_finite (base @ acts)
  | FC.Mod_utility uid -> (
      match Patchbay_drop_board.find_utility_decl ctx.Patchbay_drop_board.utilities uid with
      | None -> Card_in_finite []
      | Some { Patchbay_drop_board.kind = FC.Util_gate | FC.Util_switch _ | FC.Util_fusion_seat; _ } ->
          Card_in_finite
            [ { FC.target = dst_addr; FC.port = FC.In_utility_trigger } ])
  | FC.Mod_walk wid ->
      if Patchbay_drop_board.declares_walk ctx wid && Patchbay_drop_board.can_use_operator_ports ctx then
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
  Patchbay_drop_board.Refuse_no_compatible_ports "connect a schedule output directly to its Keeper's inbox"

(* A group with a variable quorum or a template to splice in has no
   concrete input yet. A host path cannot go through either. *)
let requires_same_keeper (jack : FC.out_jack) = FC.followed_by_host jack.port

let can_reach_group jack =
  not (requires_same_keeper jack || FC.requires_keeper_inbox jack)

let check_candidate_cable_pairs ~(cables : BL.cable_edge list)
    ~(out_jacks : FC.out_jack list) ~(card_ins : card_in_jacks) :
    (unit, Patchbay_drop_board.refusal_reason) result =
  match card_ins with
  | Card_in_polyphonic_group -> (
      match out_jacks with
      | [] -> Error (Patchbay_drop_board.Refuse_no_compatible_ports "no output ports")
      | outputs when List.for_all FC.requires_keeper_inbox outputs -> Error keeper_inbox_required
      | outputs when not (List.exists can_reach_group outputs) ->
          Error (Patchbay_drop_board.Refuse_no_compatible_ports "a host path stays on one Keeper")
      | _ :: _ -> Ok ())
  | Card_in_finite in_jacks -> (
      let pairs =
        List.concat_map
          (fun out_j -> List.map (fun in_j -> (out_j, in_j)) in_jacks)
          out_jacks
      in
      match pairs with
      | [] -> Error (Patchbay_drop_board.Refuse_no_compatible_ports "no compatible port pairs")
      | (first_out, first_in) :: _ -> (
          let payload_ok =
            List.filter
              (fun (o, i) -> Result.is_ok (check_pair o i))
              pairs
          in
          match payload_ok with
          | [] -> (
              match check_pair first_out first_in with
              | Error r -> Error r
              | Ok () ->
                  Error
                    (Patchbay_drop_board.Refuse_incompatible_payload_refs "disjoint payload refs"))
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
                    (Patchbay_drop_board.Refuse_duplicate_cable
                       (Printf.sprintf "%s -> %s"
                          (FC.out_jack_to_string ok_out)
                          (FC.in_jack_to_string ok_in))))))

(* An option's key is the port name its card's jack parses from, so the port
   itself says whether it takes operator authority. A key that names no port
   alone (a group's [quorum], which needs its count) is no operator port. *)
let option_is_operator (dst_addr : FC.module_addr) (o : Patchbay_drop_intake.intake_option) =
  match
    FC.parse_in_jack
      (Printf.sprintf "%s.in.%s" (FC.module_addr_to_string dst_addr) o.Patchbay_drop_intake.key)
  with
  | Ok in_j -> Patchbay_drop_board.is_operator_port in_j.FC.port
  | Error _ -> false

let filter_in_options_for_out ~(cables : BL.cable_edge list)
    (out_j : FC.out_jack) (dst_addr : FC.module_addr)
    (options : Patchbay_drop_intake.intake_option list) (default_key : string option) =
  let keep (o : Patchbay_drop_intake.intake_option) =
    if String.equal o.Patchbay_drop_intake.key "quorum" then
      can_reach_group out_j
    else
      let raw =
        Printf.sprintf "%s.in.%s" (FC.module_addr_to_string dst_addr) o.Patchbay_drop_intake.key
      in
      match FC.parse_in_jack raw with
      | Error _ -> false
      | Ok in_j ->
          Result.is_ok (check_pair out_j in_j)
          && not (cable_exists cables out_j in_j)
  in
  let filtered = List.filter keep options in
  let next_default =
    match default_key with
    | Some dk
      when List.exists
             (fun (o : Patchbay_drop_intake.intake_option) -> String.equal o.Patchbay_drop_intake.key dk)
             filtered ->
        Some dk
    | Some _ | None -> (
        match filtered with
        | first :: _ -> Some first.Patchbay_drop_intake.key
        | [] -> None)
  in
  (filtered, next_default)

(* When an output determines its input, show that connection as a single
   choice. Never guess between two possible inputs. On commit the actual
   output is passed to [filter_in_options_for_out] again. *)
let paired_outputs ~(ctx : Patchbay_drop_board.patch_context) ~src ~dst =
  match src with
  | FC.Mod_keeper _ when offers_connector_path ~place:(At_an_end_facing dst) ctx src ->
      let inputs =
        keeper_inputs ~place:(At_an_end_facing src) ctx dst
        |> List.map (fun (port, name) -> named_port (FC.in_port_to_string port) name)
      in
      let rec pair seen = function
        | [] -> Some (List.rev seen)
        | (opt : Patchbay_drop_intake.intake_option) :: rest ->
            let from = Printf.sprintf "%s.out.%s" (FC.module_addr_to_string src) opt.key in
            (match FC.parse_out_jack from with
             | Error _ -> None
             | Ok jack ->
                 match fst (filter_in_options_for_out ~cables:ctx.cables jack dst inputs None) with
                 | [] -> pair seen rest
                 | [ input ] ->
                     let label = Printf.sprintf "%s → %s" opt.label input.label in
                     pair ({ opt with label } :: seen) rest
                 | _ :: _ :: _ -> None)
      in
      pair [] (candidate_out_options ~place:(At_an_end_facing dst) ctx src)
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
  | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ -> None

let filter_out_options_for_in ~(cables : BL.cable_edge list)
    (src_addr : FC.module_addr) (in_j : FC.in_jack)
    (options : Patchbay_drop_intake.intake_option list) =
  let keep (o : Patchbay_drop_intake.intake_option) =
    let raw =
      Printf.sprintf "%s.out.%s" (FC.module_addr_to_string src_addr) o.Patchbay_drop_intake.key
    in
    match FC.parse_out_jack raw with
    | Error _ -> false
    | Ok out_j ->
        Result.is_ok (check_pair out_j in_j)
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
