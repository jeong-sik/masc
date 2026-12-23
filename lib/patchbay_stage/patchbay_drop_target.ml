module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

(* ------------------------------------------------------------------------- *)
(* Compatibility & Schmitt-trigger hysteresis snap resolution                *)
(* ------------------------------------------------------------------------- *)

(* The module a drag starts from; a template has none yet. *)
let drag_source = function
  | Patchbay_drop_board.Drag_module_bound source | Patchbay_drop_board.Drag_cable_from_card source
  | Patchbay_drop_board.Drag_cable_from_jack { FC.owner = source; _ } ->
      Some source
  | Patchbay_drop_board.Drag_module_template _ -> None

let schedule_subject_is_visible (ctx : Patchbay_drop_board.patch_context) subject =
  match drag_source subject with
  | None -> true
  | Some source -> (
      match FC.schedule_id_of_module_addr source with
      | None -> true
      | Some id ->
          List.mem id ctx.Patchbay_drop_board.known_schedules
          || List.exists (FC.equal_module_addr source) ctx.Patchbay_drop_board.mounted
          || List.exists
               (fun (bay : BL.bay_pin) ->
                 List.exists (FC.equal_module_addr source) bay.modules)
               ctx.Patchbay_drop_board.bays
          || List.exists
               (fun (c : BL.cable_edge) -> FC.equal_module_addr source c.BL.from_jack.FC.owner)
               ctx.Patchbay_drop_board.cables)

let evaluate_target_compatibility ~(ctx : Patchbay_drop_board.patch_context)
    ~(subject : Patchbay_drop_board.drag_subject) (target : Patchbay_drop_board.snap_target) =
  if ctx.Patchbay_drop_board.operator_authority && not ctx.Patchbay_drop_board.is_admin then
    Error
      (Patchbay_drop_board.Refuse_operator_authority_required
         "modifying an operator_authority = true patch requires admin (CanAdmin)")
  else if not (schedule_subject_is_visible ctx subject) then
    Error (Patchbay_drop_board.Refuse_invalid_subject_target_pair "schedule is unavailable")
  else
  let util_pairs = Patchbay_drop_board.utility_pairs_of ctx.Patchbay_drop_board.utilities in
  let walk_ids = Patchbay_drop_board.walk_ids_of ctx.Patchbay_drop_board.walks in
  match subject with
  | Patchbay_drop_board.Drag_module_bound addr -> (
      match target with
      | Patchbay_drop_board.Snap_bay_gap { insert_index } -> (
          match Patchbay_port_candidate.baseline_layout ctx with
          | Error err -> Error (Patchbay_drop_board.Refuse_invalid_patch_layout err)
          | Ok layout ->
              let count = List.length layout.BL.bays in
              if insert_index >= 0 && insert_index <= count then
                Ok ()
              else
                Error
                  (Patchbay_drop_board.Refuse_out_of_bounds_dock
                     (Printf.sprintf "bay gap %d outside 0..%d" insert_index
                        count)))
      | Patchbay_drop_board.Snap_bay_slot { bay_index; slot_index } -> (
          match Patchbay_port_candidate.baseline_layout ctx with
          | Error err -> Error (Patchbay_drop_board.Refuse_invalid_patch_layout err)
          | Ok layout -> (
              match List.nth_opt layout.BL.bays bay_index with
              | None ->
                  Error
                    (Patchbay_drop_board.Refuse_out_of_bounds_dock
                       (Printf.sprintf "bay index %d out of range" bay_index))
              | Some bay ->
                  let mcount = List.length bay.BL.modules in
                  if slot_index >= 0 && slot_index <= mcount then
                    Ok ()
                  else
                    Error
                      (Patchbay_drop_board.Refuse_out_of_bounds_dock
                         (Printf.sprintf "slot %d outside 0..%d in bay %d"
                            slot_index mcount bay_index))))
      | Patchbay_drop_board.Snap_cable_splice { cable_id } -> (
          match Patchbay_drop_board.find_cable ctx.Patchbay_drop_board.cables cable_id with
          | None -> Error (Patchbay_drop_board.Refuse_cable_not_found cable_id)
          | Some c ->
              if FC.is_output_only_addr addr then
                Error
                  (Patchbay_drop_board.Refuse_output_only_target
                     (Printf.sprintf "%s cannot splice onto a cable (no In jack)"
                        (FC.module_addr_to_string addr)))
              else (
                match Patchbay_port_candidate.candidate_in_options ~place:Patchbay_port_candidate.In_a_splice ctx addr with
                | Patchbay_port_candidate.In_output_only ->
                    Error
                      (Patchbay_drop_board.Refuse_output_only_target (FC.module_addr_to_string addr))
                | Patchbay_port_candidate.In_blocked_by_authority ->
                    Error
                      (Patchbay_drop_board.Refuse_operator_authority_required
                         (Printf.sprintf "%s requires operator_authority = true"
                            (FC.module_addr_to_string addr)))
                | Patchbay_port_candidate.In_empty ->
                    Error
                      (Patchbay_drop_board.Refuse_no_compatible_ports
                         (FC.module_addr_to_string addr))
                | Patchbay_port_candidate.In_available _ -> (
                    match Patchbay_port_candidate.candidate_out_options ~place:Patchbay_port_candidate.In_a_splice ctx addr with
                    | [] ->
                        Error
                          (Patchbay_drop_board.Refuse_no_compatible_ports
                             (FC.module_addr_to_string addr))
                    | _ :: _ ->
                        let kept =
                          List.filter
                            (fun (e : BL.cable_edge) ->
                              not (String.equal e.BL.id cable_id))
                            ctx.Patchbay_drop_board.cables
                        in
                        let card_ins =
                          Patchbay_port_candidate.concrete_card_in_jacks ~place:Patchbay_port_candidate.In_a_splice ctx addr
                        in
                        let splice_outs =
                          Patchbay_port_candidate.concrete_out_jacks ~place:Patchbay_port_candidate.In_a_splice ctx addr
                        in
                        Result.bind
                          (Patchbay_port_candidate.check_candidate_cable_pairs ~cables:kept
                             ~out_jacks:[ c.BL.from_jack ] ~card_ins)
                          (fun () ->
                            Result.bind
                              (Patchbay_port_candidate.check_candidate_cable_pairs ~cables:kept
                                 ~out_jacks:splice_outs
                                 ~card_ins:(Patchbay_port_candidate.Card_in_finite [ c.BL.to_jack ]))
                              (fun () ->
                                let single_self_dup =
                                  match card_ins with
                                  | Patchbay_port_candidate.Card_in_polyphonic_group -> false
                                  | Patchbay_port_candidate.Card_in_finite [ only_in ] -> (
                                      match splice_outs with
                                      | [ only_out ] ->
                                          let c_in_stub : BL.cable_edge =
                                            {
                                              BL.id = "__splice_in";
                                              BL.from_jack = c.BL.from_jack;
                                              BL.to_jack = only_in;
                                            }
                                          in
                                          Patchbay_port_candidate.cable_exists [ c_in_stub ] only_out
                                            c.BL.to_jack
                                      | [] | _ :: _ :: _ -> false)
                                  | Patchbay_port_candidate.Card_in_finite ([] | _ :: _ :: _) -> false
                                in
                                if single_self_dup then
                                  Error
                                    (Patchbay_drop_board.Refuse_duplicate_cable
                                       (Printf.sprintf "%s -> %s"
                                          (FC.out_jack_to_string c.BL.from_jack)
                                          (FC.in_jack_to_string c.BL.to_jack)))
                                else
                                  let edges =
                                    (c.BL.from_jack.FC.owner, addr)
                                    :: (addr, c.BL.to_jack.FC.target)
                                    :: Patchbay_port_candidate.module_edges_of_cables kept
                                  in
                                  Patchbay_port_candidate.check_cycles_with_edges ctx edges)))))
      | Patchbay_drop_board.Snap_in_jack _ | Patchbay_drop_board.Snap_in_card _ ->
          Error
            (Patchbay_drop_board.Refuse_invalid_subject_target_pair
               "module drag must target a bay gap, bay slot, or cable splice"))
  | Patchbay_drop_board.Drag_module_template tpl -> (
      match target with
      | Patchbay_drop_board.Snap_bay_gap { insert_index } -> (
          match Patchbay_port_candidate.baseline_layout ctx with
          | Error err -> Error (Patchbay_drop_board.Refuse_invalid_patch_layout err)
          | Ok layout ->
              let count = List.length layout.BL.bays in
              if insert_index >= 0 && insert_index <= count then
                Ok ()
              else
                Error
                  (Patchbay_drop_board.Refuse_out_of_bounds_dock
                     (Printf.sprintf "bay gap %d outside 0..%d" insert_index
                        count)))
      | Patchbay_drop_board.Snap_bay_slot { bay_index; slot_index } -> (
          match Patchbay_port_candidate.baseline_layout ctx with
          | Error err -> Error (Patchbay_drop_board.Refuse_invalid_patch_layout err)
          | Ok layout -> (
              match List.nth_opt layout.BL.bays bay_index with
              | None ->
                  Error
                    (Patchbay_drop_board.Refuse_out_of_bounds_dock
                       (Printf.sprintf "bay index %d out of range" bay_index))
              | Some bay ->
                  let mcount = List.length bay.BL.modules in
                  if slot_index >= 0 && slot_index <= mcount then
                    Ok ()
                  else
                    Error
                      (Patchbay_drop_board.Refuse_out_of_bounds_dock
                         (Printf.sprintf "slot %d outside 0..%d in bay %d"
                            slot_index mcount bay_index))))
      | Patchbay_drop_board.Snap_cable_splice { cable_id } -> (
          match Patchbay_drop_board.find_cable ctx.Patchbay_drop_board.cables cable_id with
          | None -> Error (Patchbay_drop_board.Refuse_cable_not_found cable_id)
          | Some cable ->
              if Patchbay_drop_board.template_is_output_only tpl then
                Error
                  (Patchbay_drop_board.Refuse_output_only_target
                     (Printf.sprintf "template '%s' is output-only"
                        (Patchbay_drop_board.module_template_to_string tpl)))
              else if FC.requires_keeper_inbox cable.BL.from_jack && tpl <> Patchbay_drop_board.Tpl_keeper then
                Error Patchbay_port_candidate.keeper_inbox_required
              else (
                match tpl with
                | Patchbay_drop_board.Tpl_fusion when not (Patchbay_drop_board.can_use_operator_ports ctx) ->
                    Error
                      (Patchbay_drop_board.Refuse_operator_authority_required
                         "fusion deliberation requires operator_authority = true")
                | Patchbay_drop_board.Tpl_fusion
                | Patchbay_drop_board.Tpl_keeper
                | Patchbay_drop_board.Tpl_group
                | Patchbay_drop_board.Tpl_goal
                | Patchbay_drop_board.Tpl_board
                | Patchbay_drop_board.Tpl_schedule
                | Patchbay_drop_board.Tpl_addon
                | Patchbay_drop_board.Tpl_tool
                | Patchbay_drop_board.Tpl_utility_gate
                | Patchbay_drop_board.Tpl_utility_switch ->
                    Ok ()))
      | Patchbay_drop_board.Snap_in_jack _ | Patchbay_drop_board.Snap_in_card _ ->
          Error
            (Patchbay_drop_board.Refuse_invalid_subject_target_pair
               "module template drag must target a bay gap, bay slot, or cable splice"))
  | Patchbay_drop_board.Drag_cable_from_jack out_j when Patchbay_port_candidate.legacy_output out_j ->
      Error (Patchbay_drop_board.Refuse_no_compatible_ports (FC.out_jack_to_string out_j))
  | Patchbay_drop_board.Drag_cable_from_jack out_j -> (
      match
        FC.validate_out_jack ~utilities:util_pairs ~walks:walk_ids out_j
      with
      | Error errs ->
          Error
            (Patchbay_drop_board.Refuse_no_compatible_ports
               (String.concat "; " (List.map FC.jack_error_to_string errs)))
      | Ok () -> (
          match target with
          | Patchbay_drop_board.Snap_in_jack in_j -> (
              if FC.is_output_only_addr in_j.FC.target then
                Error
                  (Patchbay_drop_board.Refuse_output_only_target
                     (FC.module_addr_to_string in_j.FC.target))
              else
                match
                  FC.validate_in_jack ~utilities:util_pairs ~walks:walk_ids
                    in_j
                with
                | Error errs ->
                    Error
                      (Patchbay_drop_board.Refuse_no_compatible_ports
                         (String.concat "; "
                            (List.map FC.jack_error_to_string errs)))
                | Ok () ->
                    if
                      Patchbay_drop_board.is_operator_port in_j.FC.port
                      && not (Patchbay_drop_board.can_use_operator_ports ctx)
                    then
                      Error
                        (Patchbay_drop_board.Refuse_operator_authority_required
                           (FC.in_jack_to_string in_j))
                    else if Patchbay_port_candidate.cable_exists ctx.Patchbay_drop_board.cables out_j in_j then
                      Error
                        (Patchbay_drop_board.Refuse_duplicate_cable
                           (Printf.sprintf "%s -> %s"
                              (FC.out_jack_to_string out_j)
                              (FC.in_jack_to_string in_j)))
                    else
                      match Patchbay_port_candidate.check_payload_refs out_j in_j with
                      | Error reason -> Error reason
                      | Ok () ->
                          let edges =
                            (out_j.FC.owner, in_j.FC.target)
                            :: Patchbay_port_candidate.module_edges_of_cables ctx.Patchbay_drop_board.cables
                          in
                          Patchbay_port_candidate.check_cycles_with_edges ctx edges)
          | Patchbay_drop_board.Snap_in_card dst_addr -> (
              match
                Patchbay_port_candidate.candidate_in_options
                  ~place:(Patchbay_port_candidate.At_an_end_facing out_j.FC.owner) ctx dst_addr
              with
              | Patchbay_port_candidate.In_output_only ->
                  Error
                    (Patchbay_drop_board.Refuse_output_only_target
                       (FC.module_addr_to_string dst_addr))
              | Patchbay_port_candidate.In_blocked_by_authority ->
                  Error
                    (Patchbay_drop_board.Refuse_operator_authority_required
                       (FC.module_addr_to_string dst_addr))
              | Patchbay_port_candidate.In_empty ->
                  Error
                    (Patchbay_drop_board.Refuse_no_compatible_ports
                       (FC.module_addr_to_string dst_addr))
              | Patchbay_port_candidate.In_available _ -> (
                  match
                    Patchbay_port_candidate.check_candidate_cable_pairs ~cables:ctx.Patchbay_drop_board.cables
                      ~out_jacks:[ out_j ]
                      ~card_ins:
                        (Patchbay_port_candidate.concrete_card_in_jacks
                           ~place:(Patchbay_port_candidate.At_an_end_facing out_j.FC.owner) ctx dst_addr)
                  with
                  | Error reason -> Error reason
                  | Ok () ->
                      let edges =
                        (out_j.FC.owner, dst_addr)
                        :: Patchbay_port_candidate.module_edges_of_cables ctx.Patchbay_drop_board.cables
                      in
                      Patchbay_port_candidate.check_cycles_with_edges ctx edges))
          | Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _ | Patchbay_drop_board.Snap_cable_splice _ ->
              Error
                (Patchbay_drop_board.Refuse_invalid_subject_target_pair
                   "cable drag must target an In jack or module card")))
  | Patchbay_drop_board.Drag_cable_from_card src_addr -> (
      (* What a card offers depends on the module the cable is drawn to. *)
      let drawn_toward facing on_outputs =
        let place = Patchbay_port_candidate.At_an_end_facing facing in
        match Patchbay_port_candidate.candidate_out_options ~place ctx src_addr with
        | [] ->
            Error
              (Patchbay_drop_board.Refuse_no_compatible_ports (FC.module_addr_to_string src_addr))
        | _ :: _ -> on_outputs (Patchbay_port_candidate.concrete_out_jacks ~place ctx src_addr)
      in
      match target with
      | Patchbay_drop_board.Snap_in_jack in_j -> (
          drawn_toward in_j.FC.target @@ fun src_out_jacks ->
          if FC.is_output_only_addr in_j.FC.target then
            Error
              (Patchbay_drop_board.Refuse_output_only_target
                 (FC.module_addr_to_string in_j.FC.target))
          else
            match
              FC.validate_in_jack ~utilities:util_pairs ~walks:walk_ids
                in_j
            with
            | Error errs ->
                Error
                  (Patchbay_drop_board.Refuse_no_compatible_ports
                     (String.concat "; "
                        (List.map FC.jack_error_to_string errs)))
            | Ok () ->
                if
                  Patchbay_drop_board.is_operator_port in_j.FC.port
                  && not (Patchbay_drop_board.can_use_operator_ports ctx)
                then
                  Error
                    (Patchbay_drop_board.Refuse_operator_authority_required
                       (FC.in_jack_to_string in_j))
                else
                  match
                    Patchbay_port_candidate.check_candidate_cable_pairs ~cables:ctx.Patchbay_drop_board.cables
                      ~out_jacks:src_out_jacks
                      ~card_ins:(Patchbay_port_candidate.Card_in_finite [ in_j ])
                  with
                  | Error reason -> Error reason
                  | Ok () ->
                      let edges =
                        (src_addr, in_j.FC.target)
                        :: Patchbay_port_candidate.module_edges_of_cables ctx.Patchbay_drop_board.cables
                      in
                      Patchbay_port_candidate.check_cycles_with_edges ctx edges)
      | Patchbay_drop_board.Snap_in_card dst_addr -> (
          drawn_toward dst_addr @@ fun src_out_jacks ->
          match
            Patchbay_port_candidate.candidate_in_options ~place:(Patchbay_port_candidate.At_an_end_facing src_addr) ctx
              dst_addr
          with
          | Patchbay_port_candidate.In_output_only ->
              Error
                (Patchbay_drop_board.Refuse_output_only_target
                   (FC.module_addr_to_string dst_addr))
          | Patchbay_port_candidate.In_blocked_by_authority ->
              Error
                (Patchbay_drop_board.Refuse_operator_authority_required
                   (FC.module_addr_to_string dst_addr))
          | Patchbay_port_candidate.In_empty ->
              Error
                (Patchbay_drop_board.Refuse_no_compatible_ports
                   (FC.module_addr_to_string dst_addr))
          | Patchbay_port_candidate.In_available _ -> (
              match
                Patchbay_port_candidate.check_candidate_cable_pairs ~cables:ctx.Patchbay_drop_board.cables
                  ~out_jacks:src_out_jacks
                  ~card_ins:
                    (Patchbay_port_candidate.concrete_card_in_jacks
                       ~place:(Patchbay_port_candidate.At_an_end_facing src_addr) ctx dst_addr)
              with
              | Error reason -> Error reason
              | Ok () ->
                  let edges =
                    (src_addr, dst_addr) :: Patchbay_port_candidate.module_edges_of_cables ctx.Patchbay_drop_board.cables
                  in
                  Patchbay_port_candidate.check_cycles_with_edges ctx edges))
      | Patchbay_drop_board.Snap_bay_gap _ | Patchbay_drop_board.Snap_bay_slot _ | Patchbay_drop_board.Snap_cable_splice _ ->
          Error
            (Patchbay_drop_board.Refuse_invalid_subject_target_pair
               "cable drag must target an In jack or module card"))

let resolve_pointer_snap ~(ctx : Patchbay_drop_board.patch_context) ~(thresholds : Patchbay_drop_board.snap_thresholds)
    ~(subject : Patchbay_drop_board.drag_subject) ~(current_latch : Patchbay_drop_board.sticky_latch option)
    ~(pointer : Patchbay_drop_board.point2d) ~(candidates : Patchbay_drop_board.snap_candidate list) =
  let best_compat = ref None in
  let best_refused = ref None in
  let retained_latch = ref None in
  List.iter
    (fun (cand : Patchbay_drop_board.snap_candidate) ->
      let d = Patchbay_drop_board.distance_2d pointer cand.Patchbay_drop_board.anchor in
      match evaluate_target_compatibility ~ctx ~subject cand.Patchbay_drop_board.target with
      | Ok () ->
          (match current_latch with
          | Some prev
            when Patchbay_drop_board.equal_snap_target prev.Patchbay_drop_board.target cand.Patchbay_drop_board.target
                 && d <= thresholds.Patchbay_drop_board.release_radius ->
              retained_latch :=
                Some { Patchbay_drop_board.target = cand.Patchbay_drop_board.target; anchor = cand.Patchbay_drop_board.anchor; distance = d }
          | Some _ | None -> ());
          if d <= thresholds.Patchbay_drop_board.acquire_radius then (
            match !best_compat with
            | None ->
                best_compat :=
                  Some
                    { Patchbay_drop_board.target = cand.Patchbay_drop_board.target; anchor = cand.Patchbay_drop_board.anchor; distance = d }
            | Some prev when d < prev.Patchbay_drop_board.distance ->
                best_compat :=
                  Some
                    { Patchbay_drop_board.target = cand.Patchbay_drop_board.target; anchor = cand.Patchbay_drop_board.anchor; distance = d }
            | Some _ -> ())
      | Error reason ->
          if d <= thresholds.Patchbay_drop_board.acquire_radius then (
            match !best_refused with
            | None -> best_refused := Some (cand.Patchbay_drop_board.target, d, reason)
            | Some (_, prev_d, _) when d < prev_d ->
                best_refused := Some (cand.Patchbay_drop_board.target, d, reason)
            | Some _ -> ()))
    candidates;
  match (!retained_latch, !best_compat) with
  | Some kept, Some challenger
    when (not (Patchbay_drop_board.equal_snap_target kept.Patchbay_drop_board.target challenger.Patchbay_drop_board.target))
         && challenger.Patchbay_drop_board.distance +. thresholds.Patchbay_drop_board.switch_margin <= kept.Patchbay_drop_board.distance ->
      Patchbay_drop_board.Snap_latched challenger
  | Some kept, (Some _ | None) -> Patchbay_drop_board.Snap_latched kept
  | None, Some winner -> Patchbay_drop_board.Snap_latched winner
  | None, None -> (
      match !best_refused with
      | Some (target, distance, reason) ->
          Patchbay_drop_board.Snap_near_refused { target; distance; reason }
      | None -> Patchbay_drop_board.Snap_free)
