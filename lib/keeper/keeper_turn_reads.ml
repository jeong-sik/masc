type t =
  { trace_id : string option
  ; starts : Keeper_turn_continuity.turn_starts Eio.Lazy.t
  ; request_input : Keeper_turn_continuity.request_input Eio.Lazy.t
  }

let no_turn_before =
  { Keeper_turn_continuity.boundary = Keeper_carried_front.Turn_boundary { end_atom = 0 }
  ; boundary_before_history = None
  ; this_turn = None
  ; continues = Keeper_turn_log_store.No_rolled_over_turn
  }
;;

let create ~keeper_name ~base_path ~walk_owner ~input_source ~first_message ?turn_first_message messages =
  let once read = Eio.Lazy.from_fun ~cancel:`Restart read in
  let openings =
    once (fun () ->
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Runtime_model_input_tail_window.openings_from ~first_message messages))
  in
  let read_starts trace_id =
    let openings = Eio.Lazy.force openings in
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_turn_continuity.turn_starts
        ~config:(Workspace.default_config base_path)
        ~keeper_name
        ~trace_id
        ~openings
      |> Option.fold turn_first_message ~none:Fun.id ~some:(fun message ->
        Keeper_turn_continuity.not_after_turn ~openings ~message))
  in
  let read_continuity trace_id =
    let openings = Eio.Lazy.force openings in
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let continuity, note =
        Keeper_turn_continuity.read_keeper_continuity
          ~config:(Workspace.default_config base_path)
          ~keeper_name
          ~trace_id
          ~openings
      in
      Option.iter (Keeper_turn_continuity.log_continuity_note ~keeper_name) note;
      Option.fold turn_first_message ~none:continuity ~some:(fun message ->
        Keeper_turn_continuity.continuity_holding_turn ~openings ~message continuity))
  in
  let read_request_input () =
    match input_source with
    | Keeper_request_source.Sessionless sessionless ->
      Keeper_turn_continuity.Sessionless sessionless
    | Keeper_request_source.Keeper_history { trace_id } ->
      let continuity =
        match walk_owner with
        | Keeper_walk_owner.Person_keeper_turn _
        | Keeper_walk_owner.Person_keeper_guest_turn _
        | Keeper_walk_owner.Fork_walk _
        | Keeper_walk_owner.Patch_walk _ -> Keeper_turn_continuity.No_read_end
        | Keeper_walk_owner.Fleet_keeper_turn _ | Keeper_walk_owner.One_shot_walk ->
          read_continuity trace_id
      in
      Keeper_turn_continuity.Keeper_history { trace_id; continuity }
  in
  let trace_id = Keeper_request_source.trace_id input_source in
  { trace_id
  ; starts = once (fun () -> Option.fold trace_id ~none:no_turn_before ~some:read_starts)
  ; request_input = once read_request_input
  }
;;

let boundary t = (Eio.Lazy.force t.starts).Keeper_turn_continuity.boundary
let this_turn t = (Eio.Lazy.force t.starts).Keeper_turn_continuity.this_turn
let continues t = (Eio.Lazy.force t.starts).Keeper_turn_continuity.continues
let request_input t = Eio.Lazy.force t.request_input

let official_client_boundary t =
  match t.trace_id with
  | Some _ -> boundary t
  | None ->
    Keeper_carried_front.Turn_boundary_unknown
      { reason = "no session trace names the last completed turn" }
;;

let official_client_continuity t =
  match request_input t with
  | Keeper_turn_continuity.Sessionless _ -> Keeper_turn_continuity.No_read_end
  | Keeper_turn_continuity.Keeper_history { continuity; trace_id = _ } -> continuity
;;
