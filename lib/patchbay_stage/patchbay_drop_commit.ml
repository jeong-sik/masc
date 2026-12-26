module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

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
      Result.bind (Patchbay_drop_intake.get_int_answer ~default:2 "quorum_k" answers) (fun k ->
          if k < 1 then
            Error
              (Patchbay_drop_intake.Invalid_answer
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
          Error (Patchbay_drop_intake.Invalid_answer { field_id = "in_port"; detail }))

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

let check_operator_promotion ~(ctx : Patchbay_drop_board.patch_context) ~(in_j : FC.in_jack)
    ~answers =
  if ctx.Patchbay_drop_board.operator_authority && not ctx.Patchbay_drop_board.is_admin then
    Error
      (Patchbay_drop_intake.Commit_refused
         (Patchbay_drop_board.Refuse_operator_authority_required
            "modifying an operator_authority = true patch requires admin (CanAdmin)"))
  else if not (Patchbay_drop_board.is_operator_port in_j.FC.port) then
    Ok ctx.Patchbay_drop_board.operator_authority
  else if not ctx.Patchbay_drop_board.is_admin then
    Error
      (Patchbay_drop_intake.Commit_refused
         (Patchbay_drop_board.Refuse_operator_authority_required (FC.in_jack_to_string in_j)))
  else if ctx.Patchbay_drop_board.operator_authority then
    Ok true
  else
    match List.assoc_opt "confirm_operator_authority" answers with
    | Some (Patchbay_drop_intake.Ans_bool true) -> Ok true
    | Some (Patchbay_drop_intake.Ans_bool false) ->
        Error
          (Patchbay_drop_intake.Commit_refused
             (Patchbay_drop_board.Refuse_operator_authority_required
                "operator authority promotion declined"))
    | Some (Patchbay_drop_intake.Ans_string _ | Patchbay_drop_intake.Ans_int _ | Patchbay_drop_intake.Ans_string_list _) ->
        Error
          (Patchbay_drop_intake.Invalid_answer
             {
               field_id = "confirm_operator_authority";
               detail = "expected boolean confirmation";
             })
    | None -> Error (Patchbay_drop_intake.Missing_required_answer "confirm_operator_authority")

let resolve_template_module (ctx : Patchbay_drop_board.patch_context) (tpl : Patchbay_drop_board.module_template)
    answers : (FC.module_addr * Patchbay_drop_board.utility_decl option, Patchbay_drop_intake.intake_error) result =
  let ensure_unique_util_id slug =
    match Patchbay_drop_board.find_utility_decl ctx.Patchbay_drop_board.utilities slug with
    | Some _ ->
        Error
          (Patchbay_drop_intake.Invalid_answer
             {
               field_id = "utility_id";
               detail =
                 Printf.sprintf "utility '%s' already exists"
                   (FC.slug_to_string slug);
             })
    | None -> Ok slug
  in
  match tpl with
  | Patchbay_drop_board.Tpl_keeper ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "keeper_name" answers)
        (fun name ->
          match FC.validate_keeper_name name with
          | Ok name -> Ok (FC.Mod_keeper name, None)
          | Error detail ->
              Error (Patchbay_drop_intake.Invalid_answer { field_id = "keeper_name"; detail }))
  | Patchbay_drop_board.Tpl_group ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "group_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Ok s -> Ok (FC.Mod_group s, None)
          | Error detail ->
              Error (Patchbay_drop_intake.Invalid_answer { field_id = "group_id"; detail }))
  | Patchbay_drop_board.Tpl_goal ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "goal_scope" answers)
        (fun raw ->
          if String.equal raw "*" || String.equal raw "all" then
            Ok (FC.Mod_goal FC.All_goals, None)
          else
            match FC.parse_module_addr ("goal:" ^ raw) with
            | Ok a -> Ok (a, None)
            | Error detail ->
                Error (Patchbay_drop_intake.Invalid_answer { field_id = "goal_scope"; detail }))
  | Patchbay_drop_board.Tpl_fusion ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "fusion_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Ok s -> Ok (FC.Mod_fusion s, None)
          | Error detail ->
              Error (Patchbay_drop_intake.Invalid_answer { field_id = "fusion_id"; detail }))
  | Patchbay_drop_board.Tpl_board ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "board_scope" answers)
        (fun raw ->
          if String.equal raw "*" || String.equal raw "all" then
            Ok (FC.Mod_board FC.All_boards, None)
          else
            match FC.parse_module_addr ("board:" ^ raw) with
            | Ok a -> Ok (a, None)
            | Error detail ->
                Error (Patchbay_drop_intake.Invalid_answer { field_id = "board_scope"; detail }))
  | Patchbay_drop_board.Tpl_schedule ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true ~trim:false "schedule_id" answers)
        (fun raw ->
          if List.mem raw ctx.Patchbay_drop_board.known_schedules then Ok (FC.Mod_schedule raw, None)
          else Error (Patchbay_drop_intake.Invalid_answer
            { field_id = "schedule_id"; detail = "schedule is unavailable" }))
  | Patchbay_drop_board.Tpl_addon ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "run_id" answers)
        (fun run_id ->
          Result.bind
            (Patchbay_drop_intake.get_string_answer ~required:true "installation_id" answers)
            (fun installation_id ->
              match
                FC.parse_module_addr
                  (FC.module_addr_to_string
                     (FC.Mod_addon { run_id; installation_id }))
              with
              | Ok a -> Ok (a, None)
              | Error detail ->
                  Error
                    (Patchbay_drop_intake.Invalid_answer { field_id = "installation_id"; detail })))
  | Patchbay_drop_board.Tpl_tool ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "tool_name" answers)
        (fun raw ->
          match FC.parse_module_addr ("tool:" ^ raw) with
          | Ok a -> Ok (a, None)
          | Error detail ->
              Error (Patchbay_drop_intake.Invalid_answer { field_id = "tool_name"; detail }))
  | Patchbay_drop_board.Tpl_utility_gate ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "utility_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Error detail ->
              Error (Patchbay_drop_intake.Invalid_answer { field_id = "utility_id"; detail })
          | Ok slug ->
              Result.bind (ensure_unique_util_id slug) (fun s ->
                  Result.bind
                    (Patchbay_drop_intake.get_string_answer ~required:true "gate_expr" answers)
                    (fun expr ->
                      if String.equal expr "" then
                        Error
                          (Patchbay_drop_intake.Invalid_answer
                             {
                               field_id = "gate_expr";
                               detail = "gate expression must not be blank";
                             })
                      else
                        Ok
                          ( FC.Mod_utility s,
                            Some
                              {
                                Patchbay_drop_board.id = s;
                                kind = FC.Util_gate;
                                gate_expr = Some expr;
                              } ))))
  | Patchbay_drop_board.Tpl_utility_switch ->
      Result.bind (Patchbay_drop_intake.get_string_answer ~required:true "utility_id" answers)
        (fun raw ->
          match FC.validate_slug raw with
          | Error detail ->
              Error (Patchbay_drop_intake.Invalid_answer { field_id = "utility_id"; detail })
          | Ok slug ->
              Result.bind (ensure_unique_util_id slug) (fun s ->
                  Result.map
                    (fun branches ->
                      ( FC.Mod_utility s,
                        Some
                          {
                            Patchbay_drop_board.id = s;
                            kind = FC.Util_switch branches;
                            gate_expr = None;
                          } ))
                    (Patchbay_drop_intake.get_string_list_answer ~min_items:1 "branches" answers)))

type commit_outcome =
  | Committed of Patchbay_drop_intake.dock_commit
  | Commit_failed of Patchbay_drop_intake.intake_error
  | Need_feedback_questions of Patchbay_drop_intake.intake_question list

let outcome_of_result = function
  | Ok commit -> Committed commit
  | Error err -> Commit_failed err

let resolve_cable_meta_from_answers ~answers ~use_feedback_answers ~is_feedback
    (cable : BL.cable_edge) : (Patchbay_drop_intake.committed_cable_meta, Patchbay_drop_intake.intake_error) result =
  let port = cable.BL.to_jack.FC.port in
  let default_wake = Patchbay_port_candidate.default_wake_of_in_port port in
  let default_exclude = Patchbay_port_candidate.default_exclude_of_in_port ~is_feedback port in
  if not use_feedback_answers then
    Ok { cable; Patchbay_drop_intake.wake = default_wake; Patchbay_drop_intake.exclude_actor = default_exclude }
  else
    let wake_res =
      Result.bind
        (Patchbay_drop_intake.get_string_answer ~required:false
           ~default:(FC.wake_mode_to_string default_wake) "wake_mode" answers)
        (fun raw ->
          match FC.wake_mode_of_string raw with
          | Some w when FC.equal_wake_mode w FC.Wake_steer && not (FC.allows_steer cable.from_jack cable.to_jack) ->
              Error (Patchbay_drop_intake.Invalid_answer
                { field_id = "wake_mode"; detail = "steer requires a direct add-on output to a Keeper inbox" })
          | Some w -> Ok w
          | None ->
              Error
                (Patchbay_drop_intake.Invalid_answer
                   {
                     field_id = "wake_mode";
                     detail = "expected steer, now, at_tick, or carry";
                   }))
    in
    Result.bind wake_res (fun wake ->
        Result.map
          (fun exclude_actor -> { Patchbay_drop_intake.cable; wake; exclude_actor })
          (Patchbay_drop_intake.get_bool_answer ~default:default_exclude "exclude_actor" answers))

let validate_splice_cables ~utilities ~walks (c_in : BL.cable_edge)
    (c_out : BL.cable_edge) : (unit, Patchbay_drop_intake.intake_error) result =
  match FC.validate_out_jack ~utilities ~walks c_out.BL.from_jack with
  | Error errs -> (
      match List.find_opt Patchbay_port_candidate.is_undeclared_switch_branch errs with
      | Some e ->
          Error
            (Patchbay_drop_intake.Invalid_answer
               { field_id = "out_port"; detail = FC.jack_error_to_string e })
      | None ->
          Error
            (Patchbay_drop_intake.Commit_refused
               (Patchbay_drop_board.Refuse_no_compatible_ports
                  (String.concat "; " (List.map FC.jack_error_to_string errs)))))
  | Ok () -> (
      match
        Patchbay_port_candidate.validate_cable_jacks ~utilities ~walks c_in.BL.from_jack
          c_in.BL.to_jack
      with
      | Error reason -> Error (Patchbay_drop_intake.Commit_refused reason)
      | Ok () -> (
          match
            Patchbay_port_candidate.validate_cable_jacks ~utilities ~walks c_out.BL.from_jack
              c_out.BL.to_jack
          with
          | Error reason -> Error (Patchbay_drop_intake.Commit_refused reason)
          | Ok () -> Ok ()))

let commit_splice ~(ctx : Patchbay_drop_board.patch_context) ~(asked_fields : string list)
    ~cable_id ~require_explicit_out_port ~optional_in_port_default
    ~(resolved : (FC.module_addr * Patchbay_drop_board.utility_decl list, Patchbay_drop_intake.intake_error) result)
    ~(answers : (string * Patchbay_drop_intake.intake_answer) list) : commit_outcome =
  match Patchbay_drop_board.find_cable ctx.Patchbay_drop_board.cables cable_id with
  | None -> Commit_failed (Patchbay_drop_intake.Commit_refused (Patchbay_drop_board.Refuse_cable_not_found cable_id))
  | Some orig -> (
      let kept =
        List.filter
          (fun (e : BL.cable_edge) -> not (String.equal e.BL.id cable_id))
          ctx.Patchbay_drop_board.cables
      in
      let pre =
        Result.bind resolved (fun (addr, next_utils) ->
            let ctx' = { ctx with Patchbay_drop_board.utilities = next_utils } in
            let in_res =
              match Patchbay_port_candidate.candidate_in_options ~place:Patchbay_port_candidate.In_a_splice ctx' addr with
              | Patchbay_port_candidate.In_available { options; default_key; _ } ->
                  if optional_in_port_default then
                    Result.bind
                      (Patchbay_drop_intake.get_string_answer ~required:false ?default:default_key
                         "in_port" answers)
                      (fun port_key ->
                        resolve_in_port_choice addr ~port_key ~answers)
                  else
                    let filtered, _ =
                      Patchbay_port_candidate.filter_in_options_for_out ~cables:kept orig.BL.from_jack
                        addr options default_key
                    in
                    (match
                       (filtered, List.assoc_opt "in_port" answers)
                     with
                    | [ single ], None ->
                        resolve_in_port_choice addr ~port_key:single.Patchbay_drop_intake.key
                          ~answers
                    | _ :: _, (Some _ | None) ->
                        Result.bind
                          (Patchbay_drop_intake.get_string_answer ~required:true "in_port" answers)
                          (fun port_key ->
                            resolve_in_port_choice addr ~port_key ~answers)
                    | [], (Some _ | None) ->
                        Error
                          (Patchbay_drop_intake.Commit_refused
                             (Patchbay_drop_board.Refuse_no_compatible_ports
                                (FC.module_addr_to_string addr))))
              | Patchbay_port_candidate.In_output_only ->
                  Error
                    (Patchbay_drop_intake.Commit_refused
                       (Patchbay_drop_board.Refuse_output_only_target
                          (FC.module_addr_to_string addr)))
              | Patchbay_port_candidate.In_blocked_by_authority ->
                  Error
                    (Patchbay_drop_intake.Commit_refused
                       (Patchbay_drop_board.Refuse_operator_authority_required
                          (FC.module_addr_to_string addr)))
              | Patchbay_port_candidate.In_empty ->
                  Error
                    (Patchbay_drop_intake.Commit_refused
                       (Patchbay_drop_board.Refuse_no_compatible_ports
                          (FC.module_addr_to_string addr)))
            in
            Result.bind in_res (fun mid_in ->
                let out_res =
                  if require_explicit_out_port then
                    Result.bind
                      (Patchbay_drop_intake.get_string_answer ~required:true "out_port" answers)
                      (fun port_key -> resolve_out_port_choice addr ~port_key)
                  else
                    let out_opts =
                      Patchbay_port_candidate.candidate_out_options ~place:Patchbay_port_candidate.In_a_splice ctx' addr
                      |> Patchbay_port_candidate.filter_out_options_for_in ~cables:kept addr
                           orig.BL.to_jack
                    in
                    match (out_opts, List.assoc_opt "out_port" answers) with
                    | [ single ], None ->
                        resolve_out_port_choice addr ~port_key:single.Patchbay_drop_intake.key
                    | _ :: _, (Some _ | None) ->
                        Result.bind
                          (Patchbay_drop_intake.get_string_answer ~required:true "out_port" answers)
                          (fun port_key ->
                            resolve_out_port_choice addr ~port_key)
                    | [], (Some _ | None) ->
                        Error
                          (Patchbay_drop_intake.Commit_refused
                             (Patchbay_drop_board.Refuse_no_compatible_ports
                                (FC.module_addr_to_string addr)))
                in
                Result.bind out_res (fun mid_out ->
                    Result.bind
                      (check_operator_promotion ~ctx:ctx' ~in_j:mid_in ~answers)
                      (fun next_auth ->
                        let util_pairs = Patchbay_drop_board.utility_pairs_of next_utils in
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
                             ~walks:(Patchbay_drop_board.walk_ids_of ctx.Patchbay_drop_board.walks) c_in c_out)
                          (fun () ->
                            if Patchbay_port_candidate.cable_exists kept c_in.BL.from_jack c_in.BL.to_jack
                            then
                              Error
                                (Patchbay_drop_intake.Commit_refused
                                   (Patchbay_drop_board.Refuse_duplicate_cable
                                      (Printf.sprintf "%s -> %s"
                                         (FC.out_jack_to_string c_in.BL.from_jack)
                                         (FC.in_jack_to_string c_in.BL.to_jack))))
                            else if
                              Patchbay_port_candidate.cable_exists (c_in :: kept) c_out.BL.from_jack
                                c_out.BL.to_jack
                            then
                              Error
                                (Patchbay_drop_intake.Commit_refused
                                   (Patchbay_drop_board.Refuse_duplicate_cable
                                      (Printf.sprintf "%s -> %s"
                                         (FC.out_jack_to_string c_out.BL.from_jack)
                                         (FC.in_jack_to_string c_out.BL.to_jack))))
                            else
                              let next_cables = kept @ [ c_in; c_out ] in
                              Result.map
                                (fun () ->
                                  (addr, next_utils, next_auth, c_in, c_out, next_cables))
                                (Result.map_error
                                   (fun r -> Patchbay_drop_intake.Commit_refused r)
                                   (Patchbay_port_candidate.check_cycles_with_edges ctx'
                                      (Patchbay_port_candidate.module_edges_of_cables next_cables))))))))
      in
      match pre with
      | Error err -> Commit_failed err
      | Ok (addr, next_utils, next_auth, c_in, c_out, next_cables) ->
          let in_fb, out_fb =
            Patchbay_port_candidate.splice_feedback_flags ~cables:ctx.Patchbay_drop_board.cables ~cable_id ~orig addr
          in
          let feedback_already_handled =
            List.exists (String.equal "exclude_actor") asked_fields
            || Option.is_some (List.assoc_opt "exclude_actor" answers)
            || Option.is_some (List.assoc_opt "wake_mode" answers)
          in
          if (in_fb || out_fb) && not feedback_already_handled then
            Need_feedback_questions
              (Patchbay_drop_questions.feedback_questions
                 ~default_wake:
                   (Patchbay_port_candidate.splice_feedback_default_wake ~orig ~in_fb ~out_fb))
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
                       let next_mounted = add_mounted_unique ctx.Patchbay_drop_board.mounted addr in
                       Result.map_error
                         (fun e -> Patchbay_drop_intake.Layout_failed e)
                         (BL.compute ~mounted:next_mounted ~bays:ctx.Patchbay_drop_board.bays
                            ~cables:next_cables ())
                       |> Result.map (fun layout ->
                              {
                                Patchbay_drop_intake.operator_authority = next_auth;
                                utilities = next_utils;
                                mounted = next_mounted;
                                bays = ctx.Patchbay_drop_board.bays;
                                cables = next_cables;
                                added_cables = [ meta_in; meta_out ];
                                removed_cable_ids = [ cable_id ];
                                focus_module = Some addr;
                                layout;
                              })))))

let commit_direct_cable ~(ctx : Patchbay_drop_board.patch_context) ~(from_j : FC.out_jack)
    ~(to_j : FC.in_jack) ~(answers : (string * Patchbay_drop_intake.intake_answer) list) :
    (Patchbay_drop_intake.dock_commit, Patchbay_drop_intake.intake_error) result =
  if Patchbay_port_candidate.cable_exists ctx.Patchbay_drop_board.cables from_j to_j then
    Error
      (Patchbay_drop_intake.Commit_refused
         (Patchbay_drop_board.Refuse_duplicate_cable
            (Printf.sprintf "%s -> %s"
               (FC.out_jack_to_string from_j)
               (FC.in_jack_to_string to_j))))
  else
    let util_pairs = Patchbay_drop_board.utility_pairs_of ctx.Patchbay_drop_board.utilities in
    match
      Patchbay_port_candidate.validate_cable_jacks ~utilities:util_pairs
        ~walks:(Patchbay_drop_board.walk_ids_of ctx.Patchbay_drop_board.walks) from_j to_j
    with
    | Error reason -> Error (Patchbay_drop_intake.Commit_refused reason)
    | Ok () ->
        Result.bind (check_operator_promotion ~ctx ~in_j:to_j ~answers)
          (fun next_auth ->
            let is_feedback =
              Patchbay_port_candidate.has_directed_path ~cables:ctx.Patchbay_drop_board.cables ~start:to_j.FC.target
                ~goal:from_j.FC.owner
            in
            let used_ids =
              List.map (fun (e : BL.cable_edge) -> e.BL.id) ctx.Patchbay_drop_board.cables
            in
            let new_id =
              alloc_cable_id used_ids
                (Printf.sprintf "cable-%d" (List.length ctx.Patchbay_drop_board.cables + 1))
            in
            let new_cable : BL.cable_edge =
              { BL.id = new_id; BL.from_jack = from_j; BL.to_jack = to_j }
            in
            Result.bind
              (resolve_cable_meta_from_answers ~answers
                 ~use_feedback_answers:true ~is_feedback new_cable)
              (fun meta ->
                let next_cables = ctx.Patchbay_drop_board.cables @ [ new_cable ] in
                Result.bind
                  (Result.map_error
                     (fun r -> Patchbay_drop_intake.Commit_refused r)
                     (Patchbay_port_candidate.check_cycles_with_edges ctx
                        (Patchbay_port_candidate.module_edges_of_cables next_cables)))
                  (fun () ->
                    Result.map_error
                      (fun e -> Patchbay_drop_intake.Layout_failed e)
                      (BL.compute ~mounted:ctx.Patchbay_drop_board.mounted ~bays:ctx.Patchbay_drop_board.bays
                         ~cables:next_cables ())
                    |> Result.map (fun layout ->
                           {
                             Patchbay_drop_intake.operator_authority = next_auth;
                             utilities = ctx.Patchbay_drop_board.utilities;
                             mounted = ctx.Patchbay_drop_board.mounted;
                             bays = ctx.Patchbay_drop_board.bays;
                             cables = next_cables;
                             added_cables = [ meta ];
                             removed_cable_ids = [];
                             focus_module = Some to_j.FC.target;
                             layout;
                           }))))

let commit_drop ~(ctx : Patchbay_drop_board.patch_context) ~(asked_fields : string list)
    ~(subject : Patchbay_drop_board.drag_subject) ~(target : Patchbay_drop_board.snap_target)
    ~(answers : (string * Patchbay_drop_intake.intake_answer) list) : commit_outcome =
  match Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject target with
  | Error r -> Commit_failed (Patchbay_drop_intake.Commit_refused r)
  | Ok () -> (
      match (subject, target) with
      | Patchbay_drop_board.Drag_module_bound addr, Patchbay_drop_board.Snap_bay_gap { insert_index } ->
          outcome_of_result
            (Result.bind
               (Result.map_error (fun e -> Patchbay_drop_intake.Layout_failed e) (Patchbay_port_candidate.baseline_layout ctx))
               (fun base_layout ->
                 let next_bays =
                   apply_module_bay_drop base_layout addr (`Gap insert_index)
                 in
                 let next_mounted = add_mounted_unique ctx.Patchbay_drop_board.mounted addr in
                 Result.map_error (fun e -> Patchbay_drop_intake.Layout_failed e)
                   (BL.compute ~mounted:next_mounted ~bays:next_bays
                      ~cables:ctx.Patchbay_drop_board.cables ())
                 |> Result.map (fun layout ->
                        {
                          Patchbay_drop_intake.operator_authority = ctx.Patchbay_drop_board.operator_authority;
                          utilities = ctx.Patchbay_drop_board.utilities;
                          mounted = next_mounted;
                          bays = next_bays;
                          cables = ctx.Patchbay_drop_board.cables;
                          added_cables = [];
                          removed_cable_ids = [];
                          focus_module = Some addr;
                          layout;
                        })))
      | Patchbay_drop_board.Drag_module_bound addr, Patchbay_drop_board.Snap_bay_slot { bay_index; slot_index } ->
          outcome_of_result
            (Result.bind
               (Result.map_error (fun e -> Patchbay_drop_intake.Layout_failed e) (Patchbay_port_candidate.baseline_layout ctx))
               (fun base_layout ->
                 let next_bays =
                   apply_module_bay_drop base_layout addr
                     (`Slot (bay_index, slot_index))
                 in
                 let next_mounted = add_mounted_unique ctx.Patchbay_drop_board.mounted addr in
                 Result.map_error (fun e -> Patchbay_drop_intake.Layout_failed e)
                   (BL.compute ~mounted:next_mounted ~bays:next_bays
                      ~cables:ctx.Patchbay_drop_board.cables ())
                 |> Result.map (fun layout ->
                        {
                          Patchbay_drop_intake.operator_authority = ctx.Patchbay_drop_board.operator_authority;
                          utilities = ctx.Patchbay_drop_board.utilities;
                          mounted = next_mounted;
                          bays = next_bays;
                          cables = ctx.Patchbay_drop_board.cables;
                          added_cables = [];
                          removed_cable_ids = [];
                          focus_module = Some addr;
                          layout;
                        })))
      | Patchbay_drop_board.Drag_module_template tpl, Patchbay_drop_board.Snap_bay_gap { insert_index } ->
          outcome_of_result
            (Result.bind (resolve_template_module ctx tpl answers)
               (fun (addr, util_opt) ->
                 let next_utils =
                   match util_opt with
                   | None -> ctx.Patchbay_drop_board.utilities
                   | Some u -> ctx.Patchbay_drop_board.utilities @ [ u ]
                 in
                 Result.bind
                   (Result.map_error
                      (fun e -> Patchbay_drop_intake.Layout_failed e)
                      (Patchbay_port_candidate.baseline_layout ctx))
                   (fun base_layout ->
                     let next_bays =
                       apply_module_bay_drop base_layout addr (`Gap insert_index)
                     in
                     let next_mounted = add_mounted_unique ctx.Patchbay_drop_board.mounted addr in
                     Result.map_error (fun e -> Patchbay_drop_intake.Layout_failed e)
                       (BL.compute ~mounted:next_mounted ~bays:next_bays
                          ~cables:ctx.Patchbay_drop_board.cables ())
                     |> Result.map (fun layout ->
                            {
                              Patchbay_drop_intake.operator_authority = ctx.Patchbay_drop_board.operator_authority;
                              utilities = next_utils;
                              mounted = next_mounted;
                              bays = next_bays;
                              cables = ctx.Patchbay_drop_board.cables;
                              added_cables = [];
                              removed_cable_ids = [];
                              focus_module = Some addr;
                              layout;
                            }))))
      | Patchbay_drop_board.Drag_module_template tpl, Patchbay_drop_board.Snap_bay_slot { bay_index; slot_index } ->
          outcome_of_result
            (Result.bind (resolve_template_module ctx tpl answers)
               (fun (addr, util_opt) ->
                 let next_utils =
                   match util_opt with
                   | None -> ctx.Patchbay_drop_board.utilities
                   | Some u -> ctx.Patchbay_drop_board.utilities @ [ u ]
                 in
                 Result.bind
                   (Result.map_error
                      (fun e -> Patchbay_drop_intake.Layout_failed e)
                      (Patchbay_port_candidate.baseline_layout ctx))
                   (fun base_layout ->
                     let next_bays =
                       apply_module_bay_drop base_layout addr
                         (`Slot (bay_index, slot_index))
                     in
                     let next_mounted = add_mounted_unique ctx.Patchbay_drop_board.mounted addr in
                     Result.map_error (fun e -> Patchbay_drop_intake.Layout_failed e)
                       (BL.compute ~mounted:next_mounted ~bays:next_bays
                          ~cables:ctx.Patchbay_drop_board.cables ())
                     |> Result.map (fun layout ->
                            {
                              Patchbay_drop_intake.operator_authority = ctx.Patchbay_drop_board.operator_authority;
                              utilities = next_utils;
                              mounted = next_mounted;
                              bays = next_bays;
                              cables = ctx.Patchbay_drop_board.cables;
                              added_cables = [];
                              removed_cable_ids = [];
                              focus_module = Some addr;
                              layout;
                            }))))
      | Patchbay_drop_board.Drag_module_bound addr, Patchbay_drop_board.Snap_cable_splice { cable_id } ->
          commit_splice ~ctx ~asked_fields ~cable_id
            ~require_explicit_out_port:false ~optional_in_port_default:false
            ~resolved:(Ok (addr, ctx.Patchbay_drop_board.utilities))
            ~answers
      | Patchbay_drop_board.Drag_module_template tpl, Patchbay_drop_board.Snap_cable_splice { cable_id } ->
          let require_explicit_out_port =
            match tpl with
            | Patchbay_drop_board.Tpl_group | Patchbay_drop_board.Tpl_utility_switch | Patchbay_drop_board.Tpl_addon -> true
            | Patchbay_drop_board.Tpl_keeper
            | Patchbay_drop_board.Tpl_goal
            | Patchbay_drop_board.Tpl_fusion
            | Patchbay_drop_board.Tpl_board
            | Patchbay_drop_board.Tpl_schedule
            | Patchbay_drop_board.Tpl_tool
            | Patchbay_drop_board.Tpl_utility_gate ->
                false
          in
          let optional_in_port_default =
            match tpl with
            | Patchbay_drop_board.Tpl_addon -> true
            | Patchbay_drop_board.Tpl_keeper
            | Patchbay_drop_board.Tpl_group
            | Patchbay_drop_board.Tpl_goal
            | Patchbay_drop_board.Tpl_fusion
            | Patchbay_drop_board.Tpl_board
            | Patchbay_drop_board.Tpl_schedule
            | Patchbay_drop_board.Tpl_tool
            | Patchbay_drop_board.Tpl_utility_gate
            | Patchbay_drop_board.Tpl_utility_switch ->
                false
          in
          let resolved =
            Result.map
              (fun (a, u_opt) ->
                let us =
                  match u_opt with
                  | None -> ctx.Patchbay_drop_board.utilities
                  | Some u -> ctx.Patchbay_drop_board.utilities @ [ u ]
                in
                (a, us))
              (resolve_template_module ctx tpl answers)
          in
          commit_splice ~ctx ~asked_fields ~cable_id ~require_explicit_out_port
            ~optional_in_port_default ~resolved ~answers
      | Patchbay_drop_board.Drag_cable_from_jack from_j, Patchbay_drop_board.Snap_in_jack to_j ->
          outcome_of_result (commit_direct_cable ~ctx ~from_j ~to_j ~answers)
      | ( ( Patchbay_drop_board.Drag_cable_from_jack { FC.owner = src_module; FC.port = _ }
          | Patchbay_drop_board.Drag_cable_from_card src_module ),
          ( Patchbay_drop_board.Snap_in_jack { FC.target = dst_module; FC.port = _ }
          | Patchbay_drop_board.Snap_in_card dst_module ) ) ->
          let paired =
            let open Patchbay_drop_board in
            match subject, target with
            | Drag_cable_from_card src, Snap_in_card dst ->
                Patchbay_port_candidate.paired_outputs ~ctx ~src ~dst
            | Drag_cable_from_card _,
              (Snap_in_jack _ | Snap_bay_gap _ | Snap_bay_slot _ | Snap_cable_splice _)
            | (Drag_cable_from_jack _ | Drag_module_bound _ | Drag_module_template _), _ -> None
          in
          let resolve_src = function
            | Patchbay_drop_board.Drag_cable_from_jack j -> Ok j
            | Patchbay_drop_board.Drag_cable_from_card a -> (
                let raw_opts () =
                  Patchbay_port_candidate.candidate_out_options ~place:(Patchbay_port_candidate.At_an_end_facing dst_module) ctx
                    a
                in
                let opts =
                  match target with
                  | Patchbay_drop_board.Snap_in_jack in_j ->
                      Patchbay_port_candidate.filter_out_options_for_in ~cables:ctx.Patchbay_drop_board.cables a in_j
                        (raw_opts ())
                  | Patchbay_drop_board.Snap_in_card _ ->
                      (match paired with Some opts -> opts | None -> raw_opts ())
                  | Patchbay_drop_board.Snap_bay_gap _
                  | Patchbay_drop_board.Snap_bay_slot _
                  | Patchbay_drop_board.Snap_cable_splice _ ->
                      raw_opts ()
                in
                match (opts, List.assoc_opt "out_port" answers) with
                | [ single ], None ->
                    resolve_out_port_choice a ~port_key:single.Patchbay_drop_intake.key
                | _ :: _, (Some _ | None) ->
                    Result.bind
                      (Patchbay_drop_intake.get_string_answer ~required:true "out_port" answers)
                      (fun port_key -> resolve_out_port_choice a ~port_key)
                | [], (Some _ | None) ->
                    Error
                      (Patchbay_drop_intake.Commit_refused
                         (Patchbay_drop_board.Refuse_no_compatible_ports
                            (FC.module_addr_to_string a))))
            | Patchbay_drop_board.Drag_module_bound _ | Patchbay_drop_board.Drag_module_template _ ->
                Error
                  (Patchbay_drop_intake.Commit_refused
                     (Patchbay_drop_board.Refuse_invalid_subject_target_pair "expected cable subject"))
          in
          let resolve_dst from_j = function
            | Patchbay_drop_board.Snap_in_jack j -> Ok j
            | Patchbay_drop_board.Snap_in_card a -> (
                match
                  Patchbay_port_candidate.candidate_in_options ~place:(Patchbay_port_candidate.At_an_end_facing src_module) ctx
                    a
                with
                | Patchbay_port_candidate.In_available { options; default_key; _ } -> (
                    let filtered =
                      match subject, paired with
                      | Patchbay_drop_board.Drag_cable_from_jack _, _
                      | Patchbay_drop_board.Drag_cable_from_card _, Some _ ->
                          fst
                            (Patchbay_port_candidate.filter_in_options_for_out ~cables:ctx.Patchbay_drop_board.cables from_j a
                               options default_key)
                      | Patchbay_drop_board.Drag_cable_from_card _, None
                      | Patchbay_drop_board.Drag_module_bound _, _
                      | Patchbay_drop_board.Drag_module_template _, _ ->
                          options
                    in
                    match (filtered, List.assoc_opt "in_port" answers) with
                    | [ single ], None ->
                        resolve_in_port_choice a ~port_key:single.Patchbay_drop_intake.key ~answers
                    | _ :: _, (Some _ | None) ->
                        Result.bind
                          (Patchbay_drop_intake.get_string_answer ~required:true "in_port" answers)
                          (fun port_key ->
                            resolve_in_port_choice a ~port_key ~answers)
                    | [], (Some _ | None) ->
                        Error
                          (Patchbay_drop_intake.Commit_refused
                             (Patchbay_drop_board.Refuse_no_compatible_ports
                                (FC.module_addr_to_string a))))
                | Patchbay_port_candidate.In_output_only ->
                    Error
                      (Patchbay_drop_intake.Commit_refused
                         (Patchbay_drop_board.Refuse_output_only_target
                            (FC.module_addr_to_string a)))
                | Patchbay_port_candidate.In_blocked_by_authority ->
                    Error
                      (Patchbay_drop_intake.Commit_refused
                         (Patchbay_drop_board.Refuse_operator_authority_required
                            (FC.module_addr_to_string a)))
                | Patchbay_port_candidate.In_empty ->
                    Error
                      (Patchbay_drop_intake.Commit_refused
                         (Patchbay_drop_board.Refuse_no_compatible_ports
                            (FC.module_addr_to_string a))))
            | Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _ | Patchbay_drop_board.Snap_cable_splice _ ->
                Error
                  (Patchbay_drop_intake.Commit_refused
                     (Patchbay_drop_board.Refuse_invalid_subject_target_pair "expected cable target"))
          in
          outcome_of_result
            (Result.bind (resolve_src subject) (fun from_j ->
                 Result.bind (resolve_dst from_j target) (fun to_j ->
                     commit_direct_cable ~ctx ~from_j ~to_j ~answers)))
      | (Patchbay_drop_board.Drag_module_bound _ | Patchbay_drop_board.Drag_module_template _), (Patchbay_drop_board.Snap_in_jack _ | Patchbay_drop_board.Snap_in_card _)
      | ( (Patchbay_drop_board.Drag_cable_from_jack _ | Patchbay_drop_board.Drag_cable_from_card _),
          (Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _ | Patchbay_drop_board.Snap_cable_splice _) ) ->
          Commit_failed
            (Patchbay_drop_intake.Commit_refused
               (Patchbay_drop_board.Refuse_invalid_subject_target_pair "incompatible drag pair")))
