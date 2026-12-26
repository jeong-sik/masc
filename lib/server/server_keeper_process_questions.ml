module Wire = Keeper_process_wire
module Link = Server_keeper_process_link
module Late = Keeper_late_approval
module Question = Keeper_tool_question
module Registry = Keeper_tool_approval_registry
module Writer = Outside_text_writer
open Result.Syntax

let decision_to_wire : Registry.decision -> Wire.decision = function
  | Approve -> Approve
  | Deny -> Deny
;;

let decision_of_wire : Wire.decision -> Registry.decision = function
  | Approve -> Approve
  | Deny -> Deny
;;

let settlement_to_wire : Registry.settlement -> Wire.question_settlement = function
  | Settled -> Settled
  | Reviewer_unauthorized -> Reviewer_unauthorized
  | Review_pending -> Review_pending
  | Claim_lost -> Claim_lost
  | Question_obsolete -> Question_obsolete
  | No_waiter -> No_waiter
;;

let settlement_of_wire : Wire.question_settlement -> Registry.settlement = function
  | Settled -> Settled
  | Reviewer_unauthorized -> Reviewer_unauthorized
  | Review_pending -> Review_pending
  | Claim_lost -> Claim_lost
  | Question_obsolete -> Question_obsolete
  | No_waiter -> No_waiter
;;

let identity_of_wire = function
  | None -> Ok None
  | Some identity -> Result.map Option.some (Writer.identity_of_json identity)
;;

(* {1 In the Keeper's process} *)

let open_now ~base_path ~keeper_name =
  Registry.questions (Registry.shared ()) ~base_path ~keeper_name
  |> List.map Question.to_yojson
;;

let settle ~base_path ~keeper_name ({ tool_call_id; approval_id; decision; reviewer } : Wire.answer)
  : Wire.question_settlement
  =
  match identity_of_wire reviewer with
  | Error detail ->
    Log.Keeper.error "keeper process: who answered a tool question does not decode: %s" detail;
    Reviewer_unauthorized
  | Ok reviewer ->
    Registry.settle_reviewed ?reviewer ~claim:(fun () -> true) ~base_path (Registry.shared ())
      ~keeper_name ~tool_call_id ~approval_id (decision_of_wire decision)
    |> settlement_to_wire
;;

let ask_the_server link =
  let warn what detail =
    Log.Keeper.warn "keeper process: %s: %s" what detail
  in
  let take call =
    let taken =
      match
        Link.ask link ~invocation:None (Take_late_approval (Question.call_to_yojson call))
      with
      | Answered `Null -> Ok None
      | Answered answer ->
        let* { decision; reviewer } = Wire.late_answer_of_yojson answer in
        let+ reviewer = identity_of_wire reviewer in
        Some (decision_of_wire decision, reviewer)
      | Call_refused detail -> Error detail
      | Outcome_unknown -> Error "the server restarted while it looked"
    in
    (* Without an answer the call is asked about, as when nobody gave one. *)
    match taken with
    | Ok taken -> taken
    | Error detail ->
      warn "a late answer was not read" detail;
      None
  in
  let timed_out ask =
    match Link.read link (Question_timed_out (Question.ask_to_yojson ask)) with
    | Question_kept -> ()
    | Approval_refused detail -> warn "a question without an answer was not kept" detail
    | Board_answer _ | Memory_answer _ | Approval_answer _ ->
      warn "a question without an answer was not kept" "the server answered another question"
  in
  Late.hold_elsewhere (Late.shared ()) { take; timed_out }
;;

(* {1 In the server} *)

let of_wire json =
  let* questions =
    List.fold_left
      (fun questions json ->
        let* questions = questions in
        let+ question = Question.of_yojson json in
        question :: questions)
      (Ok []) json
  in
  Ok (List.rev questions)
;;

let now = Time_compat.now

let take ~base_path ~keeper_name call : Wire.call_answer =
  match Question.call_of_yojson call with
  | Error detail -> Call_refused detail
  | Ok call ->
    (match Late.take_here (Late.shared ()) ~now:(now ()) ~base_path ~keeper_name call with
     | None -> Answered `Null
     | Some (decision, reviewer) ->
       Answered
         (Wire.late_answer_to_yojson
            { decision = decision_to_wire decision
            ; reviewer = Option.map Writer.identity_to_json reviewer
            }))
;;

let keep ~base_path ~keeper_name ask =
  Late.note (Late.shared ()) ~now:(now ()) ~base_path ~keeper_name ask
;;

let timed_out ~base_path ~keeper_name ask : Wire.read_answer =
  match Question.ask_of_yojson ask with
  | Error detail -> Approval_refused detail
  | Ok ask ->
    Registry.timed_out_elsewhere (Registry.shared ());
    keep ~base_path ~keeper_name ask;
    Question_kept
;;

let asked ~base_path ~keeper_name (question : Question.t) =
  Late.withdraw_earlier_asks (Late.shared ()) ~now:(now ()) ~base_path ~keeper_name
    question.ask.call
;;
