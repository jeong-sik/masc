module AC = Patchbay_addon_chain
module FC = Patchbay_first_class

let ( let* ) = Result.bind

type act_error =
  | Worker_unavailable
  | Act_refused of string
  | Act_failed of string

type lane =
  { ready_instances : unit -> string list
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
  ; subject_ref : FC.payload_ref option
  ; input_revision_digest : string
  ; input_causes : Patchbay_causes.causal_root list
  ; source_event_id : string
  ; refs : FC.payload_ref list
  }

type progress =
  | Waiting_on_worker of AC.chain_receipt
  | Owes_completed_signal of
      { receipt : AC.chain_receipt
      ; out_jack : FC.out_jack
      ; output_ref : FC.payload_ref
      }
  | Closed of AC.chain_receipt

type refusal =
  | No_live_instance
  | Ambiguous_instances of string list
  | Request_target_conflict

type dispatch_result =
  | Dispatched of progress
  | Not_dispatched of refusal

let never_reached_worker = "the worker holds no such request"
let no_longer_held = "the worker no longer holds this request"

(* Each recursive call follows a phase written one step further on, and the
   phases only move forward, so the walk ends. *)
let rec advance ~masc_dir ~lane (receipt : AC.chain_receipt) =
  let* owed = AC.owed_step receipt in
  match owed with
  | None -> Ok (Closed receipt)
  | Some (AC.Reemit_action_completed { receipt; out_jack; output_ref }) ->
    Ok (Owes_completed_signal { receipt; out_jack; output_ref })
  | Some (AC.Finalize_aborted receipt) ->
    let* closed = AC.mark_emitted ~masc_dir ~request_id:receipt.request_id in
    Ok (Closed closed)
  | Some (AC.Reconcile_preparing receipt) ->
    ask_worker ~masc_dir ~lane receipt ~when_not_held:(fun () ->
      AC.abort_before_worker
        ~masc_dir
        ~request_id:receipt.request_id
        ~reason:never_reached_worker)
  | Some (AC.Poll_worker_status receipt) ->
    ask_worker ~masc_dir ~lane receipt ~when_not_held:(fun () ->
      let* settled =
        AC.settle_from_worker_state
          ~masc_dir
          ~request_id:receipt.request_id
          ~instance_id:receipt.instance_id
          ~worker_state:(AC.Worker_outcome_unknown (Some no_longer_held))
      in
      match settled with
      | AC.Still_in_progress next | AC.Settled_ready next -> Ok next)
  | Some (AC.Unreadable_receipt { file; reason }) ->
    Error (Printf.sprintf "addon chain receipt %s: %s" file reason)

and ask_worker ~masc_dir ~lane (receipt : AC.chain_receipt) ~when_not_held =
  let* reading =
    lane.action_status
      ~instance_id:receipt.instance_id
      ~request_id:receipt.request_id
  in
  match reading with
  | None ->
    let* next = when_not_held () in
    advance ~masc_dir ~lane next
  | Some json -> apply_worker_answer ~masc_dir ~lane receipt json

and apply_worker_answer ~masc_dir ~lane (receipt : AC.chain_receipt) json =
  let* worker_state =
    AC.decode_lane_action_receipt
      ~expected_instance_id:receipt.instance_id
      ~expected_request_id:receipt.request_id
      json
  in
  let* settled =
    AC.settle_from_worker_state
      ~masc_dir
      ~request_id:receipt.request_id
      ~instance_id:receipt.instance_id
      ~worker_state
  in
  match settled with
  | AC.Still_in_progress next -> Ok (Waiting_on_worker next)
  | AC.Settled_ready next -> advance ~masc_dir ~lane next

let send ~masc_dir ~lane (req : request) (receipt : AC.chain_receipt) =
  let dispatched result = Result.map (fun progress -> Dispatched progress) result in
  let abort reason =
    let* aborted =
      AC.abort_before_worker ~masc_dir ~request_id:receipt.request_id ~reason
    in
    dispatched (advance ~masc_dir ~lane aborted)
  in
  match
    AC.build_act_request
      ~receipt
      ~source_event_id:req.source_event_id
      ~refs:req.refs
  with
  | Error reason -> abort reason
  | Ok body ->
    (match lane.act body with
     | Ok json -> dispatched (apply_worker_answer ~masc_dir ~lane receipt json)
     | Error Worker_unavailable ->
       let* () = AC.defer_before_admission ~masc_dir ~request_id:req.request_id
           ~instance_id:receipt.instance_id in
       Ok (Not_dispatched No_live_instance)
     | Error (Act_refused reason) -> abort reason
     | Error (Act_failed detail) ->
       Error
         (Printf.sprintf
            "act for addon chain receipt %s did not answer: %s"
            receipt.request_id
            detail))

let matches_receipt (req : request) receipt =
  AC.matches_dispatch receipt ~request_id:req.request_id ~patch_id:req.patch_id
    ~cable_id:req.cable_id ~run_id:req.run_id ~installation_id:req.installation_id
    ~action_id:req.action_id ~subject_key:req.subject_key ~subject_ref:req.subject_ref
    ~input_revision_digest:req.input_revision_digest

let target_instance ~masc_dir ~lane (req : request) =
  let* existing = AC.read_receipt ~masc_dir ~request_id:req.request_id in
  match existing with
  | Some receipt when not (matches_receipt req receipt) -> Ok (Error Request_target_conflict)
  | Some {phase=AC.Preparing_dispatch | Dispatched_to_worker | Settled_pending_emit _ | Emitted _; instance_id; _} ->
      Ok (Ok instance_id)
  | None | Some {phase=AC.Waiting_for_worker; _} ->
    (match lane.ready_instances () with
     | [ instance_id ] -> Ok (Ok instance_id)
     | [] -> Ok (Error No_live_instance)
     | (_ :: _ :: _ as live) -> Ok (Error (Ambiguous_instances live)))

let dispatch ?(inputs=[]) ~masc_dir ~lane (req : request) =
  let* target = target_instance ~masc_dir ~lane req in
  match target with
  | Error refusal -> Ok (Not_dispatched refusal)
  | Ok instance_id ->
    let subject_inputs = match req.subject_ref with
      | None -> []
      | Some pointer -> List.filter (fun input -> Patchbay_frozen_input.matches_ref input pointer) inputs in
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
        ~subject_ref:req.subject_ref
        ~subject_inputs
        ~input_revision_digest:req.input_revision_digest
        ~input_causes:req.input_causes
    in
    match admission with
    | AC.Admit_prepare receipt -> send ~masc_dir ~lane req receipt
    | AC.Already_in_flight receipt
    | AC.Pending_terminal_settlement receipt
    | AC.Skip_already_emitted receipt ->
        let* progress = advance ~masc_dir ~lane receipt in
        Ok (Dispatched progress)

let advance_request ~masc_dir ~lane ~request_id =
  let* existing = AC.read_receipt ~masc_dir ~request_id in
  match existing with
  | None | Some {phase=AC.Waiting_for_worker; _} -> Ok None
  | Some ({phase=(AC.Preparing_dispatch | Dispatched_to_worker
                | Settled_pending_emit _ | Emitted _); _} as receipt) ->
    let* progress = advance ~masc_dir ~lane receipt in
    Ok (Some progress)
