module AC = Patchbay_addon_chain
module FC = Patchbay_first_class

let ( let* ) = Result.bind

type act_error =
  | Worker_unavailable
  | Act_refused of string
  | Act_failed of string

type lane =
  { inspect : unit -> (Yojson.Safe.t, string) result
  ; act : Yojson.Safe.t -> (Yojson.Safe.t, act_error) result
  ; action_status :
      instance_id:string ->
      request_id:string ->
      (Yojson.Safe.t option, string) result
  }

type request =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; run_id : string
  ; installation_id : string
  ; action_id : string
  ; subject_key : string
  ; input_revision_digest : string
  ; source_event_id : string
  ; refs : FC.payload_ref list
  }

type progress =
  | Waiting_on_worker of AC.chain_receipt
  | Owes_completed_signal of
      { receipt : AC.chain_receipt
      ; out_jack : FC.out_jack
      ; output_ref : FC.payload_ref
      ; settled_at : float
      }
  | Closed of AC.chain_receipt

type refusal =
  | No_live_instance
  | Ambiguous_instances of string list

type dispatch_result =
  | Dispatched of progress
  | Continued of progress
  | Not_dispatched of refusal

let never_reached_worker = "the worker holds no such request"
let no_longer_held = "the worker no longer holds this request"

(* Each recursive call follows a phase written one step further on, and the
   phases only move forward, so the walk ends. *)
let rec advance ~masc_dir ~now ~lane (receipt : AC.chain_receipt) =
  let* owed = AC.owed_step receipt in
  match owed with
  | None -> Ok (Closed receipt)
  | Some
      (AC.Reemit_action_completed { receipt; out_jack; output_ref; settled_at })
    ->
    Ok (Owes_completed_signal { receipt; out_jack; output_ref; settled_at })
  | Some (AC.Finalize_aborted receipt) ->
    let* closed = AC.mark_emitted ~masc_dir ~request_id:receipt.request_id in
    Ok (Closed closed)
  | Some (AC.Reconcile_preparing receipt) ->
    ask_worker ~masc_dir ~now ~lane receipt ~when_not_held:(fun () ->
      AC.abort_before_worker
        ~masc_dir
        ~now
        ~request_id:receipt.request_id
        ~reason:never_reached_worker)
  | Some (AC.Poll_worker_status receipt) ->
    ask_worker ~masc_dir ~now ~lane receipt ~when_not_held:(fun () ->
      let* settled =
        AC.settle_from_worker_state
          ~masc_dir
          ~now
          ~request_id:receipt.request_id
          ~instance_id:receipt.instance_id
          ~worker_state:(AC.Worker_outcome_unknown (Some no_longer_held))
      in
      match settled with
      | AC.Still_in_progress next | AC.Settled_ready next -> Ok next)
  | Some (AC.Unreadable_receipt { file; reason }) ->
    Error (Printf.sprintf "addon chain receipt %s: %s" file reason)

and ask_worker ~masc_dir ~now ~lane (receipt : AC.chain_receipt) ~when_not_held =
  let* reading =
    lane.action_status
      ~instance_id:receipt.instance_id
      ~request_id:receipt.request_id
  in
  match reading with
  | None ->
    let* next = when_not_held () in
    advance ~masc_dir ~now ~lane next
  | Some json -> apply_worker_answer ~masc_dir ~now ~lane receipt json

and apply_worker_answer ~masc_dir ~now ~lane (receipt : AC.chain_receipt) json =
  let* worker_state =
    AC.decode_lane_action_receipt
      ~expected_instance_id:receipt.instance_id
      ~expected_request_id:receipt.request_id
      json
  in
  let* settled =
    AC.settle_from_worker_state
      ~masc_dir
      ~now
      ~request_id:receipt.request_id
      ~instance_id:receipt.instance_id
      ~worker_state
  in
  match settled with
  | AC.Still_in_progress next -> Ok (Waiting_on_worker next)
  | AC.Settled_ready next -> advance ~masc_dir ~now ~lane next

(* What sending [Act] under a new receipt came to. *)
type sent =
  | Reached of progress
  | Worker_left

let send ~masc_dir ~now ~lane (req : request) (receipt : AC.chain_receipt) =
  let abort reason =
    let* aborted =
      AC.abort_before_worker ~masc_dir ~now ~request_id:receipt.request_id
        ~reason
    in
    advance ~masc_dir ~now ~lane aborted
  in
  let reached step = Result.map (fun progress -> Reached progress) step in
  match
    AC.build_act_request
      ~receipt
      ~source_event_id:req.source_event_id
      ~refs:req.refs
  with
  | Error reason -> reached (abort reason)
  | Ok body ->
    (match lane.act body with
     | Ok json -> reached (apply_worker_answer ~masc_dir ~now ~lane receipt json)
     | Error Worker_unavailable ->
       (* The Lane stored nothing for the request, so the receipt closes as
          one that never reached a worker. *)
       let* (_ : progress) = abort never_reached_worker in
       Ok Worker_left
     | Error (Act_refused reason) -> reached (abort reason)
     | Error (Act_failed detail) ->
       Error
         (Printf.sprintf
            "act for addon chain receipt %s did not answer: %s"
            receipt.request_id
            detail))

let target_instance ~masc_dir ~lane (req : request) =
  let* existing = AC.read_receipt ~masc_dir ~request_id:req.request_id in
  match existing with
  | Some (receipt : AC.chain_receipt) -> Ok (Ok receipt.instance_id)
  | None ->
    let* snapshot = lane.inspect () in
    let* live =
      AC.resolve_live_instances
        ~run_id:req.run_id
        ~installation_id:req.installation_id
        snapshot
    in
    (match live with
     | [ instance_id ] -> Ok (Ok instance_id)
     | [] -> Ok (Error No_live_instance)
     | _ :: _ :: _ -> Ok (Error (Ambiguous_instances live)))

let dispatch ~masc_dir ~now ~lane (req : request) =
  let* target = target_instance ~masc_dir ~lane req in
  match target with
  | Error refusal -> Ok (Not_dispatched refusal)
  | Ok instance_id ->
    let* admission =
      AC.acquire_dispatch
        ~masc_dir
        ~request_id:req.request_id
        ~patch_id:req.patch_id
        ~cable_id:req.cable_id
        ~run_id:req.run_id
        ~installation_id:req.installation_id
        ~instance_id
        ~action_id:req.action_id
        ~subject_key:req.subject_key
        ~input_revision_digest:req.input_revision_digest
    in
    (match admission with
     | AC.Admit_prepare receipt ->
       let* sent = send ~masc_dir ~now ~lane req receipt in
       (match sent with
        | Reached progress -> Ok (Dispatched progress)
        | Worker_left -> Ok (Not_dispatched No_live_instance))
     | AC.Already_in_flight receipt
     | AC.Pending_terminal_settlement receipt
     | AC.Skip_already_emitted receipt ->
       let* progress = advance ~masc_dir ~now ~lane receipt in
       Ok (Continued progress))

let advance_request ~masc_dir ~now ~lane ~request_id =
  let* existing = AC.read_receipt ~masc_dir ~request_id in
  match existing with
  | None -> Ok None
  | Some receipt ->
    let* progress = advance ~masc_dir ~now ~lane receipt in
    Ok (Some progress)
