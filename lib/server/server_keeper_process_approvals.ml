module Wire = Keeper_process_wire
module Link = Server_keeper_process_link
module Queue_wire = Keeper_approval_queue_wire

let ask link question =
  let asked = Queue_wire.question_to_yojson question in
  if Queue_wire.spends question
  then (
    match Link.ask link ~invocation:None (Spend_approval asked) with
    | Answered answer -> Ok answer
    | Call_refused detail -> Error detail
    | Outcome_unknown -> Error "the server restarted while it spent the approval")
  else (
    match Link.read link (Approval asked) with
    | Approval_answer answer -> Ok answer
    | Approval_refused detail -> Error detail
    | Board_answer _ | Memory_answer _ | Question_kept -> Error "the server answered another question")
;;

let answer ~base_path ~keeper_name question =
  Keeper_approval_queue_asking.in_queue ~base_path ~keeper_name
    ~start_judge:Keeper_gate.start_judge question
;;

let read ~base_path ~keeper_name asked : Wire.read_answer =
  match Queue_wire.question_of_yojson asked with
  | Error detail -> Approval_refused detail
  | Ok question when Queue_wire.spends question ->
    Approval_refused "an approval is spent by a call, not by a read"
  | Ok question ->
    (match answer ~base_path ~keeper_name question with
     | answer -> Approval_answer answer
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn -> Approval_refused (Printexc.to_string exn))
;;

let spend ~base_path ~keeper_name asked : Wire.call_answer =
  match Queue_wire.question_of_yojson asked with
  | Error detail -> Call_refused detail
  | Ok question -> Answered (answer ~base_path ~keeper_name question)
;;
