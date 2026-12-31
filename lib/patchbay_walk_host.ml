module K = Patch_walk_key
module Laws = Patch_walk_laws
module Memory = Keeper_patch_walk_memory
module OS = Patchbay_owed_signals
module R = Patch_walk_receipt_record
module Rc = Patch_walk_receipt
module Rs = Patch_walk_restart
module Run = Keeper_patch_walk_run

open Result.Syntax
let stored result = Result.map_error Patch_walk_store_error.to_string result

type reading = {
  patch : Patchbay_toml.patch_doc option;
  send :
    cable_ids:string list ->
    happened_at:float ->
    outcome:Keeper_event_queue.work_outcome option ->
    Patchbay_signal.trigger_envelope ->
    ((string * Laws.send_result) list, string) result;
  settled : K.t -> unit;
}

type exits = patch_id:string -> (reading, string) result

type ground = {
  fork : (unit -> unit) -> unit;
  memory : keeper:string -> (Memory.t, string) result;
  run :
    patch_id:string ->
    run_id:string ->
    Patchbay_walks.walk ->
    memory:Memory.t option ->
    reviewer:Run.reviewer option ->
    event:string ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    Run.finished;
  review_connector_answer :
    patch_id:string ->
    reviewer:Run.reviewer ->
    event:string ->
    draft:Run.answer ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    Run.finished;
}

(* What a take fixes of a walk: its declaration, the memory it is given, and
   the walk that reviews its answers with the memory that one is given. *)
type taken = {
  walk : Patchbay_walks.walk;
  memory : Memory.t option;
  reviewer : Run.reviewer option;
}

(* One pool for the server: [max_concurrent] bounds its walks, whichever
   patch asked for them. *)
let pool = Eio.Lazy.from_fun ~cancel:`Protect Run.pool

(* An event is routed inside the act that caused it, which may be a Keeper's
   tool call. A walk outlives the act and is the server's, so it is posted to
   the server switch and starts with nothing the act has bound: the walk's
   model runs are no children of that tool call. *)
let live_ground ~config =
  let run ~patch_id ~run_id walk ~memory ~reviewer ~event ~record_tool_call =
    Run.run ~pool:(Eio.Lazy.force pool) ~config ~patch_id ~run_id walk ~memory
      ~reviewer ~event ~record_tool_call
  in
  let review_connector_answer ~patch_id ~reviewer ~event ~draft ~record_tool_call =
    Run.review_connector_answer ~pool:(Eio.Lazy.force pool) ~config ~patch_id
      ~reviewer ~event ~draft ~record_tool_call
  in
  let memory ~keeper = Memory.read ~config ~keeper in
  match Eio_context.root_post () with
  | Some fork -> Ok { fork; memory; run; review_connector_answer }
  | None -> Error "patch walk: no server switch takes the run"

(* The receipts this server knows still owe their result, by key hex. *)
let owed_signals = OS.create ()

(* The receipts a stopped server left claimed that this server has not taken
   up yet, by key hex. A list apart from [owed_signals]: a walk run again from
   one lists its own end there, and may end before this list lets it go. *)
let left_claims = OS.create ()

(* How the walks of this server ended that their receipts do not say yet. A
   receipt settles with the cables its result goes out on, and the patches may
   not be readable when the walk ends; the result waits here for the next
   tick. *)
module Unsettled = struct
  let mutex = Stdlib.Mutex.create ()
  let table : (string * string, R.walk_result) Hashtbl.t = Hashtbl.create 8

  let note ~masc_dir hex result =
    Stdlib.Mutex.protect mutex (fun () ->
        Hashtbl.replace table (masc_dir, hex) result)

  let find ~masc_dir hex =
    Stdlib.Mutex.protect mutex (fun () ->
        Hashtbl.find_opt table (masc_dir, hex))

  let forget ~masc_dir hex =
    Stdlib.Mutex.protect mutex (fun () ->
        Hashtbl.remove table (masc_dir, hex))
end

let patch_id_of (key : K.t) = Patchbay_first_class.slug_to_string key.patch_id

(* The same receipt always gives the same event, its id included, so a
   receiver that took an earlier send finds it again. *)
let end_envelope (receipt : R.t) result =
  Patchbay_producer.envelope
    (Patchbay_producer.Walk_finished
       {
         key = receipt.key;
         subject_key = receipt.claim.input.subject_key;
         result;
       })

let end_cables patch envelope =
  match patch with
  | None -> []
  | Some patch -> Patchbay_engine.walk_end_cables ~patch envelope

let no_patch_rev = "no_patch"

let wiring_rev = function
  | None -> no_patch_rev
  | Some patch -> Agent_core_sha256.hex (Patchbay_toml.to_toml_string patch)

(* What a Keeper is told with the event: the answer itself, and whose text it
   was written from. The event the walk started from names no writer here, so
   the answer has an unknown one beside the hosts the walk read. A block and a
   failure say why in the event's own fact. *)
let outcome_of ~masc_dir result =
  match R.answer_of result with
  | None -> Ok None
  | Some answer_ref ->
      let* answer = stored (Patch_walk_answer_store.read ~masc_dir answer_ref) in
      Ok
        (Some
           (Keeper_event_queue.Walk_answer
              { text = answer.body
              ; writers =
                  Outside_text_laws.Unknown_writer
                  :: List.map
                       (fun host -> Outside_text_laws.Web_domain host)
                       answer.sources
              }))

(* The cables the result goes out on are fixed here, from the patch as it
   stands when the walk ends. One added later gets no past answer. Whoever asked
   for the walk reads the receipt, so it is told once the receipt says the end,
   and does not wait for the cables. *)
let settle ~masc_dir ~(exits : exits) (receipt : R.t) result =
  let* { patch; send = _; settled } = exits ~patch_id:(patch_id_of receipt.key) in
  let+ ended =
    stored
      (Rc.settle ~masc_dir ~key:receipt.key ~result
         ~recipients:(end_cables patch (end_envelope receipt result))
         ~wiring_rev:(wiring_rev patch) ~now:(Time_compat.now ()))
  in
  settled receipt.key;
  ended

(* Sends what a settled receipt owes and closes it once no cable waits. *)
let publish_settled ~masc_dir ~(exits : exits) (receipt : R.t)
    (settlement : R.settlement) =
  let key = receipt.key in
  let envelope = end_envelope receipt settlement.result in
  let* { patch; send; settled = _ } = exits ~patch_id:(patch_id_of key) in
  (* A cable waits only on the wiring it settled with. Once the patch is
     edited the same cable may lead to another receiver, and a past answer
     goes to no new one. [send] goes by the patch compared here. *)
  let allowed_now =
    if String.equal (wiring_rev patch) settlement.wiring_rev then
      end_cables patch envelope
    else []
  in
  let* { Rc.receipt = _; send_now } =
    stored (Rc.plan_sends ~masc_dir ~key ~allowed_now)
  in
  let* waiting =
    match send_now with
    | [] -> Ok []
    | _ :: _ as cable_ids ->
        let* outcome = outcome_of ~masc_dir settlement.result in
        let* results =
          send ~cable_ids ~happened_at:settlement.settled_at ~outcome envelope
        in
        List.fold_left
          (fun waiting (recipient, result) ->
            let* waiting = waiting in
            let* (_ : R.t) =
              stored (Rc.record_send ~masc_dir ~key ~recipient result)
            in
            match result with
            | Laws.Send_retry_later -> Ok (recipient :: waiting)
            | Laws.Send_accepted | Laws.Send_already_accepted
            | Laws.Send_refused ->
                Ok waiting)
          (Ok []) results
  in
  match waiting with
  | [] ->
      let* (_ : R.t) =
        stored (Rc.mark_emitted ~masc_dir ~key ~now:(Time_compat.now ()))
      in
      Ok ()
  | _ :: _ ->
      Error
        ("a receiver did not take the result yet, behind: "
        ^ String.concat ", " (List.rev waiting))

(* What the receipt of [hex] owes, read as the receipt stands now. A claimed
   receipt whose walk has not ended in this server owes nothing yet: the run
   lists it when it ends. *)
let publish_receipt ~masc_dir ~exits hex =
  let publish (receipt : R.t) =
    match receipt.stage with
    | R.Claimed _ | R.Emitted _ -> Ok ()
    | R.Settled { settlement; recipients = _ } ->
        publish_settled ~masc_dir ~exits receipt settlement
  in
  let* receipt = stored (Rc.read_hex ~masc_dir hex) in
  match (receipt, Unsettled.find ~masc_dir hex) with
  | None, None -> Ok ()
  | Some receipt, None -> publish receipt
  | Some ({ R.stage = R.Claimed _; _ } as receipt), Some result ->
      let* receipt = settle ~masc_dir ~exits receipt result in
      Unsettled.forget ~masc_dir hex;
      publish receipt
  | None, Some _ ->
      Unsettled.forget ~masc_dir hex;
      Ok ()
  | Some ({ R.stage = R.Settled _ | R.Emitted _; _ } as receipt), Some _ ->
      Unsettled.forget ~masc_dir hex;
      publish receipt

let report ~hex = function
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn "patchbay_walk_host: walk receipt=%s: %s" hex detail

(* Every result is settled and goes out here: a walk's end, an event that
   names a receipt still owing, and a maintenance tick. Each is listed first,
   then sent by one fiber at a time. One that fails stays listed for the next
   tick. *)
let publish_listed ~masc_dir ~exits hexes =
  let hexes = List.sort_uniq String.compare hexes in
  List.iter (OS.note owed_signals ~masc_dir) hexes;
  List.iter
    (fun hex ->
      report ~hex
        (OS.publish_once owed_signals ~masc_dir ~request_id:hex (fun () ->
             publish_receipt ~masc_dir ~exits hex)))
    hexes

(* Beside the answers of the same receipt, so it is kept as long as they are
   ({!Patch_walk_answer_prune}). *)
let calls_path ~masc_dir key =
  Filename.concat
    (Patch_walk_answer_store.key_dir ~masc_dir ~key_hex:(K.hex key))
    "calls.jsonl"

(* A call that could not be recorded does not stop the walk: its answer is
   the work, and this is the account of it. *)
let record_call ~masc_dir ~key call =
  try
    Fs_compat.append_jsonl
      (calls_path ~masc_dir key)
      (Keeper_patch_walk_tools.call_to_yojson ~at:(Time_compat.now ()) call)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn
        "patchbay_walk_host: tool call not recorded receipt=%s: %s"
        (K.receipt_id key) (Printexc.to_string exn)

let report_cleanup ~receipt_id = function
  | Ok () -> ()
  | Error left ->
      Log.Keeper.warn
        "patchbay_walk_host: run folder left for the next start receipt=%s: %s"
        receipt_id
        (Keeper_isolated_walk.cleanup_failure_to_string left)

(* What [run] gave, or the exception it ended with. Eio keeps a fiber's own
   exception over [Cancelled], so a walk stopped with the server may raise
   something else. Raised while the fiber is cancelled it is no end of the
   walk: it is raised on, and whoever holds the event runs the walk again. *)
let ran run =
  match run () with
  | ended -> Ok ended
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> (
      let backtrace = Printexc.get_raw_backtrace () in
      match Eio.Fiber.check () with
      | () -> Error (Printexc.to_string exn)
      | exception Eio.Cancel.Cancelled _ ->
          Printexc.raise_with_backtrace exn backtrace)

(* How the walk of [receipt] ended. Only an answer is stored: a plain one,
   or one its review passed, written with that pass. A draft that was
   blocked, or whose review failed, is written nowhere. An answer that could
   not be stored ends the walk failed: its text is lost, and the event still
   gets an end while this server runs. *)
let walked ~masc_dir ~(ground : ground) { walk; memory; reviewer }
    (receipt : R.t) =
  let key = receipt.key and input = receipt.claim.input in
  let failed detail =
    Log.Keeper.warn "patchbay_walk_host: walk failed receipt=%s: %s"
      (K.receipt_id key) detail;
    R.Failed Laws.Walk_error
  in
  let not_stored detail = failed ("the answer was not stored: " ^ detail) in
  let sources = ref [] in
  let record_tool_call (call : Keeper_patch_walk_tools.call) =
    sources := call.sources @ !sources;
    record_call ~masc_dir ~key call
  in
  let store ~review ~result body =
    match
      Patch_walk_answer_store.write ~masc_dir ~key
        ~input_rev:(R.input_rev input) ~policy:receipt.claim.policy ~body
        ~sources:!sources ~review
    with
    | Ok answer_ref -> result answer_ref
    | Error error -> not_stored (Patch_walk_store_error.to_string error)
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> not_stored (Printexc.to_string exn)
  in
  match
    ran (fun () ->
        ground.run ~patch_id:(patch_id_of key) ~run_id:(K.hex key) walk ~memory ~reviewer
          ~event:input.text ~record_tool_call)
  with
  | Error detail -> failed detail
  | Ok { Run.outcome; cleanup } -> (
      report_cleanup ~receipt_id:(K.receipt_id key) cleanup;
      match (outcome :> (Run.answer, float) Laws.outcome) with
      | Laws.Answered body ->
          store ~review:Patch_walk_answer_store.Unreviewed
            ~result:(fun answer_ref -> R.Answered answer_ref)
            body
      | Laws.Answered_reviewed body ->
          store ~review:Patch_walk_answer_store.Passed
            ~result:(fun answer_ref -> R.Answered_reviewed answer_ref)
            body
      | Laws.Blocked reason -> R.Blocked reason
      | Laws.Failed failure -> R.Failed failure)

(* The whole of one walk, from its claim to its result on the cables. The
   dispatcher of the server switch drops what a posted task raises, so a
   failure that is not caught here would be told nowhere. A walk the server's
   stop cancels leaves its receipt claimed. *)
let run_claimed ~masc_dir ~exits ~ground taken (receipt : R.t) =
  let hex = K.hex receipt.key in
  try
    let result = walked ~masc_dir ~ground taken receipt in
    Unsettled.note ~masc_dir hex result;
    publish_listed ~masc_dir ~exits [ hex ]
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> report ~hex (Error (Printexc.to_string exn))

let held ~masc_dir ~exits (receipt : R.t) =
  (match receipt.stage with
  | R.Settled _ -> publish_listed ~masc_dir ~exits [ K.hex receipt.key ]
  | R.Claimed _ | R.Emitted _ -> ());
  Patchbay_passage.Already_held { row_id = K.receipt_id receipt.key }

(* What [walk] is given of its host's memory, as the memory stands now. A
   walk that keeps none reads nothing. *)
let memory_of ~(ground : ground) (walk : Patchbay_walks.walk) =
  match walk.memory with
  | Laws.Memory_none -> Ok None
  | Laws.Memory_digest ->
      Result.map Option.some (ground.memory ~keeper:walk.keeper)

(* [walk] with the memory it is given now, and its reviewer with the memory
   that one is given now. *)
let taken_of ~ground walk (reviewer : Patchbay_walks.reviewer) =
  let* memory = memory_of ~ground walk in
  let* reviewer =
    match reviewer with
    | Patchbay_walks.Not_reviewed -> Ok None
    | Patchbay_walks.Reviewed_by reviewer ->
        let* memory = memory_of ~ground reviewer in
        Ok (Some { Run.walk = reviewer; memory })
  in
  Ok { walk; memory; reviewer }

let own_policy ~memory ~review (walk : Patchbay_walks.walk) =
  K.make_policy
    ~decl_hash:(Patchbay_walks.declaration_hash walk)
    ~tools:walk.tools
    ~memory_rev:(Option.map (fun (memory : Memory.t) -> memory.rev) memory)
    ~review

(* The reviewer's declaration, tools and memory are part of what a take
   fixes: a rerun reviewed by a walk declared otherwise is another run. *)
let policy_of { walk; memory; reviewer } =
  let* review =
    match reviewer with
    | None -> Ok None
    | Some { Run.walk = reviewer; memory } ->
        Result.map Option.some (own_policy ~memory ~review:None reviewer)
  in
  own_policy ~memory ~review walk

(* Takes the walk for the event. The records and the memories are read
   first: the receipt keeps the text the walk is given and which memory it
   and its reviewer were taken with, and a walk run again after a restart
   gets that text. *)
let take ~ground ~config ~masc_dir ~exits ~headline ~rejection ~key ~walk ~reviewer
    ~(event : Patchbay_signal.trigger_envelope) first rest =
  let* ground = ground () in
  let* text =
    Patchbay_panel_brief.read ~config ~headline ~event ?rejection first rest
    |> Result.map_error
         (fun ({ pointer; cause } : Patchbay_panel_brief.unread) ->
           Printf.sprintf "%s %s gave no text: %s"
             (Patchbay_first_class.payload_ref_kind_to_string pointer.kind)
             pointer.id
             (Patchbay_panel_brief.cause_to_string cause))
  in
  let* taken = taken_of ~ground walk reviewer in
  let* policy = policy_of taken in
  let* admission =
    stored
      (Rc.claim ~masc_dir ~key ~policy
         ~input:{ R.subject_key = event.subject_key; text }
         ~now:(Time_compat.now ()))
  in
  match admission with
  | Rc.Admitted receipt ->
      ground.fork (fun () ->
          run_claimed ~masc_dir ~exits ~ground taken receipt);
      Ok (Patchbay_passage.Delivered { row_id = Some (K.receipt_id key) })
  | Rc.Already_claimed receipt
  | Rc.Settled_awaiting_emit receipt
  | Rc.Already_emitted receipt ->
      Ok (held ~masc_dir ~exits receipt)

(* The review of a connector answer by [walk]. [Error] when it could not run or
   raised. *)
let review_connector_answer ~ground ~(config : Workspace.config) ~patch_id
    ~(walk : Patchbay_walks.walk) ~operation_id ~event ~draft =
  let masc_dir = Workspace.masc_dir config in
  let* key =
    K.of_strings ~patch_id
      ~walk_id:(Patchbay_first_class.slug_to_string walk.id)
      ~event_id:operation_id
  in
  let* ground = ground () in
  let* memory = memory_of ~ground walk in
  let* { Run.outcome; cleanup } =
    ran (fun () ->
        ground.review_connector_answer ~patch_id ~reviewer:{ Run.walk; memory }
          ~event ~draft
          ~record_tool_call:(record_call ~masc_dir ~key))
  in
  report_cleanup ~receipt_id:(K.receipt_id key) cleanup;
  Ok (outcome :> (Run.answer, float) Laws.outcome)

(* The laws decide an answer nobody reviews too. They ask such a cable for no
   review, so the end given here is never read. *)
let connector_answer ~ground ~config ~patch_id ~(reviewer : Patchbay_walks.reviewer)
    ~operation_id ~event ~draft =
  match reviewer with
  | Patchbay_walks.Not_reviewed ->
      Laws.connector_answer_outcome None draft (fun (_ : string) ->
          Laws.Review_crashed)
  | Patchbay_walks.Reviewed_by walk -> (
      match
        review_connector_answer ~ground ~config ~patch_id ~walk ~operation_id ~event
          ~draft
      with
      | Ok outcome -> outcome
      | Error detail ->
          Log.Keeper.warn
            "patchbay_walk_host: a connector answer was not reviewed patch=%s \
             operation=%s: %s"
            patch_id operation_id detail;
          Laws.Failed Laws.Review_error)

let dispatch_run ~ground ~(config : Workspace.config) ~exits ~headline ?rejection
    ~patch_id ~(walk : Patchbay_walks.walk) ~reviewer
    (envelope : Patchbay_signal.trigger_envelope) : Patchbay_passage.outcome =
  match envelope.refs with
  | [] -> Patchbay_passage.Not_delivered Patchbay_passage.No_pointer
  | first :: rest -> (
      let masc_dir = Workspace.masc_dir config in
      match
        let* key =
          K.of_strings ~patch_id
            ~walk_id:(Patchbay_first_class.slug_to_string walk.id)
            ~event_id:envelope.event_id
        in
        let* receipt = stored (Rc.read ~masc_dir key) in
        match receipt with
        | Some receipt -> Ok (held ~masc_dir ~exits receipt)
        | None ->
            take ~ground ~config ~masc_dir ~exits ~headline ~rejection ~key ~walk
              ~reviewer ~event:envelope first rest
      with
      | Ok outcome -> outcome
      | Error detail -> Patchbay_passage.Refused { detail }
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn ->
          Patchbay_passage.Refused { detail = Printexc.to_string exn })

(* The walk [key] names as [patch] declares it now, with its reviewer and
   the memory each would be given now, when the patch still holds the
   operator authority a walk needs. [Error] when a memory cannot be read
   for now. *)
let declared_now ~ground patch (key : K.t) =
  match patch with
  | None -> Ok None
  | Some (patch : Patchbay_toml.patch_doc)
    when not (Patchbay_toml.has_operator_authority patch) ->
      Ok None
  | Some (patch : Patchbay_toml.patch_doc) -> (
      match
        List.find_opt
          (fun (walk : Patchbay_walks.walk) ->
            Patchbay_first_class.equal_slug walk.id key.walk_id)
          patch.walks
      with
      | None -> Ok None
      | Some walk -> (
          match Patchbay_walks.reviewer patch.walks walk with
          | Error (_ : Patchbay_first_class.slug) -> Ok None
          | Ok reviewer ->
              Result.map Option.some (taken_of ~ground walk reviewer)))

(* The walk the receipt was taken for: its declaration, its tools and the
   memory it reads are what the receipt recorded, and so are its
   reviewer's. *)
let walk_taken declared (receipt : R.t) =
  match declared with
  | None -> None
  | Some taken -> (
      match policy_of taken with
      | Ok policy when K.equal_policy policy receipt.claim.policy -> Some taken
      | Ok (_ : K.policy) | Error (_ : string) -> None)

(* Takes up one receipt a stopped server left claimed. The patch, the ground
   and the host's memory come first: a receipt taken for a rerun is this
   server's from then on, so nothing that may fail for now stands between the
   take and the run.
   A result found here settles as a walk's end does, on the next step that
   can read the patches. *)
let resume_claim ~masc_dir ~ground ~(exits : exits) hex =
  let ended result =
    Unsettled.note ~masc_dir hex result;
    publish_listed ~masc_dir ~exits [ hex ];
    Ok ()
  in
  let* receipt = stored (Rc.read_hex ~masc_dir hex) in
  match receipt with
  | None | Some { R.stage = R.Settled _ | R.Emitted _; _ } -> Ok ()
  | Some { R.stage = R.Claimed _; key; claim = _ } -> (
      let* { patch; send = _; settled = _ } = exits ~patch_id:(patch_id_of key) in
      let* ground = ground () in
      let* declared = declared_now ~ground patch key in
      let* restart = stored (Rs.on_restart ~masc_dir key) in
      match restart with
      | Rs.Restart_none _ | Rs.Restart_already_taken _ -> Ok ()
      | Rs.Restart_resend _ ->
          publish_listed ~masc_dir ~exits [ hex ];
          Ok ()
      | Rs.Restart_recover { receipt = _; result } -> ended result
      | Rs.Restart_rerun receipt -> (
          match walk_taken declared receipt with
          | Some taken ->
              ground.fork (fun () ->
                  run_claimed ~masc_dir ~exits ~ground taken receipt);
              Ok ()
          | None ->
              Log.Keeper.warn
                "patchbay_walk_host: walk not run again receipt=%s: its \
                 declaration, its reviewer's, or the memory either is given \
                 is not what it was taken with"
                (K.receipt_id key);
              ended (R.Failed Laws.Walk_error)))

let publish_owed ~ground ~(config : Workspace.config) ~exits =
  let masc_dir = Workspace.masc_dir config in
  List.iter
    (fun hex ->
      report ~hex
        (OS.publish_once left_claims ~masc_dir ~request_id:hex (fun () ->
             resume_claim ~masc_dir ~ground ~exits hex)))
    (OS.listed left_claims ~masc_dir);
  match OS.listed owed_signals ~masc_dir with
  | [] -> ()
  | _ :: _ as hexes -> publish_listed ~masc_dir ~exits hexes

(* It runs on a fiber of the server switch, where an escaping exception would
   stop the server. *)
let recover ~ground ~(config : Workspace.config) ~exits =
  let masc_dir = Workspace.masc_dir config in
  try
    match Rs.scan ~masc_dir with
    | Error error ->
        Log.Keeper.warn "patchbay_walk_host: receipts not read: %s"
          (Patch_walk_store_error.to_string error)
    | Ok { receipts; unread } ->
        List.iter
          (fun (hex, error) ->
            report ~hex (Error (Patch_walk_store_error.to_string error)))
          unread;
        List.iter
          (fun (receipt : R.t) ->
            let hex = K.hex receipt.key in
            match receipt.stage with
            | R.Claimed _ -> OS.note left_claims ~masc_dir hex
            | R.Settled _ -> OS.note owed_signals ~masc_dir hex
            | R.Emitted _ -> ())
          receipts;
        publish_owed ~ground ~config ~exits
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_walk_host: recover raised: %s"
        (Printexc.to_string exn)

let prune ~(config : Workspace.config) ~retention_days =
  match
    Patch_walk_answer_prune.prune
      ~masc_dir:(Workspace.masc_dir config)
      ~now:(Time_compat.now ()) ~retention_days
  with
  | Error error ->
      Log.Keeper.warn "patchbay_walk_host: answers not pruned: %s"
        (Patch_walk_store_error.to_string error)
  | Ok { removed; unread } -> (
      List.iter
        (fun (hex, error) ->
          report ~hex (Error (Patch_walk_store_error.to_string error)))
        unread;
      match removed with
      | [] -> ()
      | _ :: _ ->
          Log.Keeper.info
            "patchbay_walk_host: removed the answers of %d walk(s) past %d \
             day(s)"
            (List.length removed) retention_days)
