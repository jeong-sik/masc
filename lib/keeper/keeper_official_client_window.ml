type window = Runtime_model_input_tail_window.window_observation

type t =
  { keeper_name : string
  ; runtime_id : string
  ; on_window :
      (measurement:Turn_record.model_input_measurement -> window -> unit) option
  ; on_response : (Turn_record.response_observed_model_input -> unit) option
  ; on_refused : (Turn_record.refused_model_input -> unit) option
  ; mutable handed : window option
  ; mutable in_flight : window option  (** Sent, and not answered yet. *)
  ; mutable handoff : Runtime_observation.prompt_handoff
  }

let watch ~keeper_name ~runtime_id ?on_window ?on_response ?on_refused () =
  { keeper_name
  ; runtime_id
  ; on_window
  ; on_response
  ; on_refused
  ; handed = None
  ; in_flight = None
  ; handoff = Runtime_observation.Handoff_unobserved
  }
;;

let handed_over t =
  match t.on_window, t.on_response, t.on_refused with
  | None, None, None -> None
  | (Some _ | None), (Some _ | None), (Some _ | None) ->
    Some
      (fun window ->
         t.handed <- Some window;
         Option.iter
           (fun observe -> observe ~measurement:Turn_record.Durable_shape window)
           t.on_window)
;;

let transmitted t input =
  t.handoff <- Runtime_observation.Client_prompt_sent;
  t.in_flight
  <- (match input with
      | Keeper_official_client_host.Whole_input_transmitted _ -> t.handed
      | Keeper_official_client_host.Held_by_client_session -> None)
;;

let handoff t = t.handoff

let take_in_flight t =
  let window = t.in_flight in
  t.in_flight <- None;
  window
;;

let durable_shape (window : window) =
  { Turn_record.transmitted_atoms = window.transmitted_atoms
  ; measurement = Turn_record.Durable_shape
  ; model_input_front = window.model_input_front
  }
;;

(* A typed refusal answers the seed this attempt handed over. A resumed session
   sent none, so its refusal names no range (RFC-librarian-lifecycle §4.10). *)
let refused t refusal =
  match t.on_refused, take_in_flight t with
  | Some observe, Some window ->
    observe
      { Turn_record.runtime_profile = t.runtime_id; window = durable_shape window; refusal }
  | Some _, None ->
    Log.Keeper.info
      ~keeper_name:t.keeper_name
      "model input refusal names no range runtime=%s: the request carried no observed seed"
      t.runtime_id
  | None, (Some _ | None) -> ()
;;

let hooks t inner =
  match t.on_response with
  | None -> inner
  | Some observe ->
    let outer =
      Agent_core.Hooks.on_after_turn (fun ~turn:_ _ ->
        Option.iter
          (fun window ->
             observe
               { Turn_record.runtime_profile = t.runtime_id; window = durable_shape window })
          (take_in_flight t))
    in
    Some
      (match inner with
       | None -> outer
       | Some inner -> Agent_core.Hooks.compose ~outer ~inner)
;;
