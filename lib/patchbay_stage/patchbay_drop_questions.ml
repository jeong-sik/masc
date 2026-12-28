module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

(* ------------------------------------------------------------------------- *)
(* Intake question synthesis                                                 *)
(* ------------------------------------------------------------------------- *)

let wake_options =
  let option mode =
    let key = FC.wake_mode_to_string mode in
    let choice label = Some { Patchbay_drop_intake.key; label = Printf.sprintf "%s (%s)" label key } in
    match mode with
    | FC.Wake_steer -> None (* Requires a direct add-on output to a Keeper inbox. *)
    | Wake_now -> choice "즉시 깨우기"
    | Wake_at_tick -> choice "다음 틱에 묶어 깨우기"
    | Wake_carry -> choice "다음 턴에 전달"
  in
  List.filter_map option FC.all_of_wake_mode

let feedback_questions ~default_wake =
  [
    {
      Patchbay_drop_intake.field_id = "exclude_actor";
      prompt_ko = "발신자 본인 제외 (자기 리뷰·재귀 깨우기 방지)";
      required = false;
      kind = Patchbay_drop_intake.Q_bool { default_value = true };
    };
    {
      Patchbay_drop_intake.field_id = "wake_mode";
      prompt_ko = "피드백 루프 깨우기 방식";
      required = false;
      kind =
        Patchbay_drop_intake.Q_select_one
          {
            options = wake_options;
            default_key = Some (FC.wake_mode_to_string default_wake);
          };
    };
  ]

let operator_auth_question ~required ~detail =
  {
    Patchbay_drop_intake.field_id = "confirm_operator_authority";
    prompt_ko = "이 연결에 필요한 운영자 보호를 패치에 적용할까요?";
    required;
    kind = Patchbay_drop_intake.Q_confirm_operator_authority { detail };
  }

let template_identity_questions (ctx : Patchbay_drop_board.patch_context) (tpl : Patchbay_drop_board.module_template) =
  match tpl with
  | Patchbay_drop_board.Tpl_keeper ->
      [
        {
          Patchbay_drop_intake.field_id = "keeper_name";
          prompt_ko = "연결할 Keeper 이름";
          required = true;
          kind =
            Patchbay_drop_intake.Q_ident { placeholder = "keeper-name"; suggestions = ctx.Patchbay_drop_board.known_keepers };
        };
      ]
  | Patchbay_drop_board.Tpl_group ->
      [
        {
          Patchbay_drop_intake.field_id = "group_id";
          prompt_ko = "연결할 그룹(Group) 슬러그";
          required = true;
          kind =
            Patchbay_drop_intake.Q_slug
              {
                placeholder = "reviewers";
                suggestions = List.map FC.slug_to_string ctx.Patchbay_drop_board.known_groups;
              };
        };
      ]
  | Patchbay_drop_board.Tpl_goal ->
      [
        {
          Patchbay_drop_intake.field_id = "goal_scope";
          prompt_ko = "어느 Goal을 연결하시겠습니까? (* = 전체 Goal 스트림)";
          required = true;
          kind =
            Patchbay_drop_intake.Q_ident
              { placeholder = "*"; suggestions = "*" :: ctx.Patchbay_drop_board.known_goals };
        };
      ]
  | Patchbay_drop_board.Tpl_fusion ->
      [
        {
          Patchbay_drop_intake.field_id = "fusion_id";
          prompt_ko = "이 패치에서 사용할 패널 이름";
          required = true;
          kind =
            Patchbay_drop_intake.Q_slug
              {
                placeholder = "trio";
                suggestions = List.map FC.slug_to_string ctx.Patchbay_drop_board.known_fusions;
              };
        };
      ]
  | Patchbay_drop_board.Tpl_board ->
      [
        {
          Patchbay_drop_intake.field_id = "board_scope";
          prompt_ko = "어느 하위 Board를 감시하시겠습니까? (* = 전체 Board)";
          required = true;
          kind =
            Patchbay_drop_intake.Q_ident
              {
                placeholder = "*";
                suggestions =
                  "*" :: List.map FC.slug_to_string ctx.Patchbay_drop_board.known_sub_boards;
              };
        };
      ]
  | Patchbay_drop_board.Tpl_schedule ->
      [
        {
          Patchbay_drop_intake.field_id = "schedule_id";
          prompt_ko = "연결할 예약 ID";
          required = true;
          kind =
            Patchbay_drop_intake.Q_select_one
              { options = List.map (fun id -> { Patchbay_drop_intake.key = id; label = id }) ctx.Patchbay_drop_board.known_schedules;
                default_key = None };
        };
      ]
  | Patchbay_drop_board.Tpl_addon ->
      [
        {
          Patchbay_drop_intake.field_id = "run_id";
          prompt_ko = "Add-on run_id";
          required = true;
          kind = Patchbay_drop_intake.Q_ident { placeholder = "run1"; suggestions = [] };
        };
        {
          Patchbay_drop_intake.field_id = "installation_id";
          prompt_ko = "Add-on installation_id";
          required = true;
          kind = Patchbay_drop_intake.Q_ident { placeholder = "ego"; suggestions = [] };
        };
      ]
  | Patchbay_drop_board.Tpl_tool ->
      [
        {
          Patchbay_drop_intake.field_id = "tool_name";
          prompt_ko = "관찰할 MCP 도구 이름 (출력 전용 Tap Out)";
          required = true;
          kind =
            Patchbay_drop_intake.Q_ident
              { placeholder = "masc_transition"; suggestions = ctx.Patchbay_drop_board.known_tools };
        };
      ]
  | Patchbay_drop_board.Tpl_utility_gate ->
      [
        {
          Patchbay_drop_intake.field_id = "utility_id";
          prompt_ko = "조건(Gate) 모듈 슬러그";
          required = true;
          kind = Patchbay_drop_intake.Q_slug { placeholder = "review-gate"; suggestions = [] };
        };
        {
          Patchbay_drop_intake.field_id = "gate_expr";
          prompt_ko = "통과 조건 (예: approval_clear, true)";
          required = true;
          kind =
            Patchbay_drop_intake.Q_ident
              {
                placeholder = "approval_clear";
                suggestions = [ "approval_clear"; "true" ];
              };
        };
      ]
  | Patchbay_drop_board.Tpl_utility_switch ->
      [
        {
          Patchbay_drop_intake.field_id = "utility_id";
          prompt_ko = "분기(Switch) 모듈 슬러그";
          required = true;
          kind = Patchbay_drop_intake.Q_slug { placeholder = "verdict-switch"; suggestions = [] };
        };
        {
          Patchbay_drop_intake.field_id = "branches";
          prompt_ko = "분기 이름 목록 (최소 1개)";
          required = true;
          kind =
            Patchbay_drop_intake.Q_string_list { min_items = 1; default_items = [ "ok"; "fix" ] };
        };
      ]

let questions_for_drop ~(ctx : Patchbay_drop_board.patch_context)
    ~(subject : Patchbay_drop_board.drag_subject) ~answers
    (target : Patchbay_drop_board.snap_target) : Patchbay_drop_intake.intake_question list =
  let output_questions ~prompt_ko options =
    let open Patchbay_drop_intake in
    match options with
    | [] | [ _ ] -> []
    | first :: _ :: _ ->
        let selected =
          match List.assoc_opt "out_port" answers with
          | Some (Ans_string key) when List.exists (fun o -> String.equal o.key key) options -> key
          | Some (Ans_string _ | Ans_int _ | Ans_bool _ | Ans_string_list _) | None -> first.key
        in
        [ { field_id = "out_port"; prompt_ko; required = true
          ; kind = Q_select_one { options; default_key = Some selected } } ]
  in
  (* A host cable cannot feed an event back into a card. It has no
     timing to choose, even though its two ends are on the same card. *)
  let direct (output : (FC.out_jack, _) result) out_qs other =
    match output with
    | Ok jack when FC.followed_by_host jack.port
                   && Patchbay_drop_board.can_use_operator_ports ctx ->
        let promotion =
          if ctx.operator_authority then []
          else [ operator_auth_question ~required:true ~detail:(FC.out_jack_to_string jack) ]
        in
        let channels =
          if FC.requires_channel_filter jack.port then [ Patchbay_drop_intake.channel_question ]
          else []
        in
        out_qs @ channels @ promotion
    | Ok _ | Error _ -> out_qs @ other
  in
  let from_card src opts out_qs other =
    let is_host (o : Patchbay_drop_intake.intake_option) =
      match Patchbay_port_candidate.resolve_out_port_choice src ~port_key:o.key with
      | Ok jack -> FC.followed_by_host jack.port
      | Error _ -> false
    in
    let chosen = Patchbay_port_candidate.choose_output src opts answers in
    (* Only the choice of output tells us whether this is a loop. *)
    match chosen with
    | Error _ when List.exists is_host opts -> out_qs
    | Ok _ | Error _ -> direct chosen out_qs other
  in
  match (subject, target) with
  | Patchbay_drop_board.Drag_module_bound _, (Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _) -> []
  | Patchbay_drop_board.Drag_module_bound addr, Patchbay_drop_board.Snap_cable_splice { cable_id } ->
      let orig_opt = Patchbay_drop_board.find_cable ctx.Patchbay_drop_board.cables cable_id in
      let kept =
        List.filter
          (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
          ctx.Patchbay_drop_board.cables
      in
      let in_qs =
        match Patchbay_port_candidate.candidate_in_options ~place:Patchbay_port_candidate.In_a_splice ctx addr with
        | Patchbay_port_candidate.In_available { options; default_key; has_operator_option; is_group } ->
            let options, default_key, has_op =
              match orig_opt with
              | None -> (options, default_key, has_operator_option)
              | Some orig ->
                  let f_opts, f_def =
                    Patchbay_port_candidate.filter_in_options_for_out ~cables:kept orig.BL.from_jack addr
                      options default_key
                  in
                  (f_opts, f_def, List.exists (Patchbay_port_candidate.option_is_operator addr) f_opts)
            in
            let port_q =
              if List.length options >= 2 then
                [
                  {
                    Patchbay_drop_intake.field_id = "in_port";
                    prompt_ko = "스플라이스 받음 잭 선택";
                    required = true;
                    kind = Patchbay_drop_intake.Q_select_one { options; default_key };
                  };
                ]
              else
                []
            in
            let quorum_q =
              if is_group then
                [
                  {
                    Patchbay_drop_intake.field_id = "quorum_k";
                    prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                    required = false;
                    kind = Patchbay_drop_intake.Q_positive_int { min_value = 1; default_value = 2 };
                  };
                ]
              else
                []
            in
            let auth_q =
              if has_op && not ctx.Patchbay_drop_board.operator_authority then
                [
                  operator_auth_question
                    ~required:(Int.equal (List.length options) 1)
                    ~detail:(FC.module_addr_to_string addr);
                ]
              else
                []
            in
            port_q @ quorum_q @ auth_q
        | Patchbay_port_candidate.In_output_only | Patchbay_port_candidate.In_blocked_by_authority | Patchbay_port_candidate.In_empty -> []
      in
      let raw_out_opts = Patchbay_port_candidate.candidate_out_options ~place:Patchbay_port_candidate.In_a_splice ctx addr in
      let out_opts =
        match orig_opt with
        | None -> raw_out_opts
        | Some orig ->
            Patchbay_port_candidate.filter_out_options_for_in ~cables:kept addr orig.BL.to_jack
              raw_out_opts
      in
      let out_qs =
        if List.length out_opts >= 2 then
          let default_key =
            match out_opts with first :: _ -> Some first.Patchbay_drop_intake.key | [] -> None
          in
          [
            {
              Patchbay_drop_intake.field_id = "out_port";
              prompt_ko = "기존 하류로 이어질 내보냄 잭 선택";
              required = true;
              kind = Patchbay_drop_intake.Q_select_one { options = out_opts; default_key };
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
              Patchbay_port_candidate.splice_feedback_flags ~cables:ctx.Patchbay_drop_board.cables ~cable_id ~orig addr
            in
            if in_fb || out_fb then
              feedback_questions
                ~default_wake:
                  (Patchbay_port_candidate.splice_feedback_default_wake ~orig ~in_fb ~out_fb)
            else
              []
      in
      in_qs @ out_qs @ fb_qs
  | Patchbay_drop_board.Drag_module_template tpl, (Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _) ->
      template_identity_questions ctx tpl
  | Patchbay_drop_board.Drag_module_template tpl, Patchbay_drop_board.Snap_cable_splice { cable_id } ->
      let base = template_identity_questions ctx tpl in
      let extra =
        match tpl with
        | Patchbay_drop_board.Tpl_fusion when not ctx.Patchbay_drop_board.operator_authority ->
            [
              operator_auth_question ~required:true
                ~detail:"fusion.in.deliberate";
            ]
        | Patchbay_drop_board.Tpl_group ->
            [
              {
                Patchbay_drop_intake.field_id = "in_port";
                prompt_ko = "그룹 분배 받음 잭 선택";
                required = true;
                kind =
                  Patchbay_drop_intake.Q_select_one
                    {
                      options =
                        [
                          { Patchbay_drop_intake.key = "dispatch_one"; label = "구성원 1명 (dispatch_one)" };
                          { Patchbay_drop_intake.key = "route_owner"; label = "원 작성자 (route_owner)" };
                          { Patchbay_drop_intake.key = "broadcast"; label = "그룹 전체 (broadcast)" };
                          { Patchbay_drop_intake.key = "quorum"; label = "k명 합동 (quorum:k)" };
                        ];
                      default_key = Some "dispatch_one";
                    };
              };
              {
                Patchbay_drop_intake.field_id = "quorum_k";
                prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                required = false;
                kind = Patchbay_drop_intake.Q_positive_int { min_value = 1; default_value = 2 };
              };
              {
                Patchbay_drop_intake.field_id = "out_port";
                prompt_ko = "기존 하류로 이어질 내보냄 잭 선택";
                required = true;
                kind =
                  Patchbay_drop_intake.Q_select_one
                    {
                      options = Patchbay_port_candidate.group_out_options;
                      default_key = Some "task_submitted";
                    };
              };
            ]
        | Patchbay_drop_board.Tpl_utility_switch ->
            [
              {
                Patchbay_drop_intake.field_id = "out_port";
                prompt_ko = "기존 하류로 이어질 분기 이름 (예: ok 또는 branch:ok)";
                required = true;
                kind =
                  Patchbay_drop_intake.Q_ident { placeholder = "ok"; suggestions = [ "ok"; "fix" ] };
              };
            ]
        | Patchbay_drop_board.Tpl_addon ->
            let auth_q =
              if not ctx.Patchbay_drop_board.operator_authority then
                [
                  operator_auth_question ~required:false
                    ~detail:"addon.in.act:*";
                ]
              else
                []
            in
            [
              {
                Patchbay_drop_intake.field_id = "in_port";
                prompt_ko = "스플라이스 받음 잭 (refresh 또는 act:<action_id>)";
                required = false;
                kind =
                  Patchbay_drop_intake.Q_ident
                    { placeholder = "refresh"; suggestions = [ "refresh" ] };
              };
              {
                Patchbay_drop_intake.field_id = "out_port";
                prompt_ko =
                  "기존 하류로 이어질 내보냄 잭 (all, <output_id>, action_completed:<id>)";
                required = true;
                kind = Patchbay_drop_intake.Q_ident { placeholder = "all"; suggestions = [ "all" ] };
              };
            ]
            @ auth_q
        | Patchbay_drop_board.Tpl_fusion
        | Patchbay_drop_board.Tpl_keeper
        | Patchbay_drop_board.Tpl_goal
        | Patchbay_drop_board.Tpl_board
        | Patchbay_drop_board.Tpl_schedule
        | Patchbay_drop_board.Tpl_tool
        | Patchbay_drop_board.Tpl_utility_gate ->
            []
      in
      let fb_qs =
        match Patchbay_drop_board.find_cable ctx.Patchbay_drop_board.cables cable_id with
        | None -> []
        | Some orig ->
            let kept =
              List.filter
                (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
                ctx.Patchbay_drop_board.cables
            in
            if
              Patchbay_port_candidate.has_directed_path ~cables:kept ~start:orig.BL.to_jack.FC.target
                ~goal:orig.BL.from_jack.FC.owner
            then
              feedback_questions
                ~default_wake:(Patchbay_port_candidate.default_wake_of_in_port orig.BL.to_jack.FC.port)
            else
              []
      in
      base @ extra @ fb_qs
  | Patchbay_drop_board.Drag_cable_from_jack out_j, Patchbay_drop_board.Snap_in_jack in_j ->
      let auth_q =
        if
          Patchbay_drop_board.is_operator_port in_j.FC.port
          && not ctx.Patchbay_drop_board.operator_authority
        then
          [
            operator_auth_question ~required:true
              ~detail:(FC.in_jack_to_string in_j);
          ]
        else
          []
      in
      let default_wake = Patchbay_port_candidate.default_wake_of_in_port in_j.FC.port in
      let fb_qs =
        if
          Patchbay_port_candidate.has_directed_path ~cables:ctx.Patchbay_drop_board.cables ~start:in_j.FC.target
            ~goal:out_j.FC.owner
        then
          feedback_questions ~default_wake
        else
          []
      in
      direct (Ok out_j) [] (auth_q @ fb_qs)
  | Patchbay_drop_board.Drag_cable_from_jack out_j, Patchbay_drop_board.Snap_in_card dst_addr ->
      let in_qs =
        match
          Patchbay_port_candidate.candidate_in_options ~place:(Patchbay_port_candidate.At_an_end_facing out_j.FC.owner) ctx
            dst_addr
        with
        | Patchbay_port_candidate.In_available { options; default_key; has_operator_option = _; is_group } ->
            let options, default_key =
              Patchbay_port_candidate.filter_in_options_for_out ~cables:ctx.Patchbay_drop_board.cables out_j dst_addr options
                default_key
            in
            let has_op = List.exists (Patchbay_port_candidate.option_is_operator dst_addr) options in
            let port_q =
              if List.length options >= 2 then
                [
                  {
                    Patchbay_drop_intake.field_id = "in_port";
                    prompt_ko = "받음 잭 선택";
                    required = true;
                    kind = Patchbay_drop_intake.Q_select_one { options; default_key };
                  };
                ]
              else
                []
            in
            let quorum_q =
              if is_group then
                [
                  {
                    Patchbay_drop_intake.field_id = "quorum_k";
                    prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                    required = false;
                    kind = Patchbay_drop_intake.Q_positive_int { min_value = 1; default_value = 2 };
                  };
                ]
              else
                []
            in
            let auth_q =
              if has_op && not ctx.Patchbay_drop_board.operator_authority then
                [
                  operator_auth_question
                    ~required:(Int.equal (List.length options) 1)
                    ~detail:(FC.module_addr_to_string dst_addr);
                ]
              else
                []
            in
            port_q @ quorum_q @ auth_q
        | Patchbay_port_candidate.In_output_only | Patchbay_port_candidate.In_blocked_by_authority | Patchbay_port_candidate.In_empty -> []
      in
      let fb_qs =
        if
          Patchbay_port_candidate.has_directed_path ~cables:ctx.Patchbay_drop_board.cables ~start:dst_addr
            ~goal:out_j.FC.owner
        then
          feedback_questions ~default_wake:FC.Wake_now
        else
          []
      in
      direct (Ok out_j) [] (in_qs @ fb_qs)
  | Patchbay_drop_board.Drag_cable_from_card src_addr, Patchbay_drop_board.Snap_in_jack in_j ->
      let opts =
        Patchbay_port_candidate.candidate_out_options ~place:(Patchbay_port_candidate.At_an_end_facing in_j.FC.target) ctx src_addr
        |> Patchbay_port_candidate.filter_out_options_for_in ~cables:ctx.Patchbay_drop_board.cables src_addr in_j
      in
      let out_qs = output_questions ~prompt_ko:"내보냄 잭 선택" opts in
      let auth_q =
        if
          Patchbay_drop_board.is_operator_port in_j.FC.port
          && not ctx.Patchbay_drop_board.operator_authority
        then
          [
            operator_auth_question ~required:true
              ~detail:(FC.in_jack_to_string in_j);
          ]
        else
          []
      in
      let default_wake = Patchbay_port_candidate.default_wake_of_in_port in_j.FC.port in
      let fb_qs =
        if
          Patchbay_port_candidate.has_directed_path ~cables:ctx.Patchbay_drop_board.cables ~start:in_j.FC.target
            ~goal:src_addr
        then
          feedback_questions ~default_wake
        else
          []
      in
      from_card src_addr opts out_qs (auth_q @ fb_qs)
  | Patchbay_drop_board.Drag_cable_from_card src_addr, Patchbay_drop_board.Snap_in_card dst_addr ->
      let paired = Patchbay_port_candidate.paired_outputs ~ctx ~src:src_addr ~dst:dst_addr in
      let opts =
        match paired with
        | Some pairs -> pairs
        | None ->
            Patchbay_port_candidate.candidate_out_options
              ~place:(Patchbay_port_candidate.At_an_end_facing dst_addr) ctx src_addr
      in
      let prompt_ko = if Option.is_some paired then "연결할 잭 선택" else "내보냄 잭 선택" in
      let out_qs = output_questions ~prompt_ko opts in
      let in_qs =
        match
          Patchbay_port_candidate.candidate_in_options ~place:(Patchbay_port_candidate.At_an_end_facing src_addr) ctx dst_addr
        with
        | Patchbay_port_candidate.In_available { options; default_key; has_operator_option; is_group } ->
            let port_q =
              if Option.is_none paired && List.length options >= 2 then
                [
                  {
                    Patchbay_drop_intake.field_id = "in_port";
                    prompt_ko = "받음 잭 선택";
                    required = true;
                    kind = Patchbay_drop_intake.Q_select_one { options; default_key };
                  };
                ]
              else
                []
            in
            let quorum_q =
              if is_group then
                [
                  {
                    Patchbay_drop_intake.field_id = "quorum_k";
                    prompt_ko = "합동 인원 수 (quorum:k 선택 시)";
                    required = false;
                    kind = Patchbay_drop_intake.Q_positive_int { min_value = 1; default_value = 2 };
                  };
                ]
              else
                []
            in
            let auth_q =
              if Option.is_none paired && has_operator_option && not ctx.Patchbay_drop_board.operator_authority then
                [
                  operator_auth_question
                    ~required:(Int.equal (List.length options) 1)
                    ~detail:(FC.module_addr_to_string dst_addr);
                ]
              else
                []
            in
            port_q @ quorum_q @ auth_q
        | Patchbay_port_candidate.In_output_only | Patchbay_port_candidate.In_blocked_by_authority | Patchbay_port_candidate.In_empty -> []
      in
      let fb_qs =
        if Patchbay_port_candidate.has_directed_path ~cables:ctx.Patchbay_drop_board.cables ~start:dst_addr ~goal:src_addr
        then
          feedback_questions ~default_wake:FC.Wake_now
        else
          []
      in
      from_card src_addr opts out_qs (in_qs @ fb_qs)
  | (Patchbay_drop_board.Drag_module_bound _ | Patchbay_drop_board.Drag_module_template _), (Patchbay_drop_board.Snap_in_jack _ | Patchbay_drop_board.Snap_in_card _)
  | ( (Patchbay_drop_board.Drag_cable_from_jack _ | Patchbay_drop_board.Drag_cable_from_card _),
      (Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _ | Patchbay_drop_board.Snap_cable_splice _) ) ->
      []
