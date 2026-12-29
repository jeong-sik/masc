type t =
  { context : Keeper_types.working_context
  ; history : Keeper_turn_history.t
  ; messages : Agent_core.Types.message list
  ; demotion_seed : Agent_core.Types.message list
  ; checkpoint : Agent_core.Checkpoint.t option
  ; user_message : string
  ; speaker : Keeper_input_speaker.t
  ; user_blocks : Agent_core.Types.content_block list option
  ; already_in_history : bool
  }

let admission_result result =
  Result.map_error Keeper_approval_input_admission.error_to_string result
;;

let input_of_evidence evidence =
  admission_result (Keeper_gate_replay.approval_input evidence)
;;

(* Each answered Ask is its own User message, so it carries its answerer as
   the speaker. It is stamped before admission so the admitted copy already
   carries it; the admission digest leaves the speaker out, so stamping does
   not change what was admitted. *)
let input_of_ask
      { Keeper_unified_prompt.ask_id; evidence_fingerprint; text; answered_by }
  =
  let message =
    Agent_core.Types.make_message
      ~metadata:(Keeper_input_speaker.metadata (Keeper_input_speaker.Person answered_by))
      ~role:Agent_core.Types.User
      [ Agent_core.Types.Text text ]
  in
  Keeper_approval_input_admission.answered_ask_identity ~ask_id ~evidence_fingerprint
  |> admission_result
  |> Result.map (fun identity -> identity, message)
;;

let blocks_with_answers ~official_client (answers : Keeper_gate_replay.model_message) blocks =
  if official_client
  then blocks @ answers.resolution_blocks
  else
    List.fold_left
      (fun blocks evidence -> Keeper_gate_replay.append_model_evidence_block evidence blocks)
      blocks answers.replay_evidence
;;

(* The evidence that goes into the history, first and rest. *)
let evidence_to_save
      ~(resume : Keeper_turn_resume.t)
      ~official_client
      (answers : Keeper_gate_replay.model_message)
      input
  =
  let request_has_own_blocks =
    match resume with
    | Gate_decision _ -> false
    | Admitted_input | Native_call _ | Checkpoint _ | Runtime_retry _ ->
      Option.is_some input.user_blocks
  in
  if official_client || request_has_own_blocks
  then None
  else (
    match answers.resolutions, answers.replay_evidence with
    | _ :: _, first :: rest -> Some (first, rest)
    | [], _ | _ :: _, [] -> None)
;;

let save_evidence
      ~answered_asks
      ~keeper_name
      ~(session : Keeper_types.session_context)
      input
      (first, rest)
  =
  let open Result.Syntax in
  let* identity, message = input_of_evidence first in
  let* co_evidence = Masc_result_list.map input_of_evidence rest in
  let* co_asks = Masc_result_list.map input_of_ask answered_asks in
  let checkpoint =
    { (Keeper_context_runtime.checkpoint_of_context input.context) with
      Agent_core.Checkpoint.session_id = session.session_id
    }
  in
  Keeper_approval_input_checkpoint.admit ~co_inputs:(co_evidence @ co_asks) ~keeper_name
    ~session_dir:session.session_dir ~identity ~message
    (Keeper_turn_history.with_checkpoint input.history checkpoint)
;;

(* A checkpoint saved with answers is whole, whatever part of its history the
   turn read. Otherwise the turn goes on from the history it holds. *)
let go_on_from history input =
  let checkpoint = Keeper_turn_history.checkpoint history in
  { input with
    context = Keeper_context_runtime.context_of_turn_history history
  ; history
  ; messages = checkpoint.Agent_core.Checkpoint.messages
  ; demotion_seed =
      (match history with
       | Keeper_turn_history.Full whole ->
         Keeper_turn_history.from_message_zero input.history ~whole input.demotion_seed
       | Keeper_turn_history.Tail _ -> input.demotion_seed)
  ; checkpoint = Some checkpoint
  ; already_in_history = true
  }
;;

(* A person's words with the outcome of an approval after them are the host's
   text: it sends the request again. *)
let speaker_with_answers (answers : Keeper_gate_replay.model_message) ~request speaker =
  match speaker, answers.resolutions with
  | Keeper_input_speaker.Person requested_by, _ :: _ ->
    Keeper_input_speaker.sent_again ~requested_by ~request
  | Keeper_input_speaker.Person _, [] | Keeper_input_speaker.Host_prompt _, (_ :: _ | []) ->
    speaker
;;

(* The prompt left this turn's user message out of the history, because the
   answers were still to be added to it. *)
let append_answers ~metadata (answers : Keeper_gate_replay.model_message) input =
  match answers.resolutions with
  | [] -> input
  | _ :: _ ->
    let message =
      Agent_core.Types.make_message ~metadata:(metadata input.speaker)
        ~role:Agent_core.Types.User
        [ Agent_core.Types.Text input.user_message ]
    in
    { input with context = Keeper_context_runtime.append input.context message }
;;

let admit_answers
      ~(resume : Keeper_turn_resume.t)
      ~(answers : Keeper_gate_replay.model_message)
      ~answered_asks
      ~metadata
      ~keeper_name
      ~session
      ?on_evidence_admitted
      input
  =
  let open Result.Syntax in
  let official_client = Option.is_some (Keeper_turn_resume.official_client resume) in
  let* saved =
    match evidence_to_save ~resume ~official_client answers input with
    | None -> Ok None
    | Some evidence ->
      save_evidence ~answered_asks ~keeper_name ~session input evidence
      |> Result.map Option.some
  in
  let goes_on_from =
    match resume, saved with
    (* A native call goes on from the checkpoint its journal is bound to. The
       turn holds what it goes on from, which may be more of the history than
       was read when the continuation was admitted. *)
    | Native_call _, _ | _, None ->
      Option.map
        (fun (_ : Keeper_turn_start.admitted) -> input.history)
        (Keeper_turn_resume.admitted resume)
    | (Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _), Some checkpoint ->
      Some (Keeper_turn_history.Full checkpoint)
  in
  let* () =
    match on_evidence_admitted, goes_on_from with
    | None, _ -> Ok ()
    | Some callback, Some history -> callback (Keeper_turn_history.checkpoint history)
    | Some _, None -> Error "direct Gate continuation has no admitted checkpoint"
  in
  let input =
    { input with
      user_message = answers.text
    ; speaker = speaker_with_answers answers ~request:input.user_message input.speaker
    ; user_blocks = Option.map (blocks_with_answers ~official_client answers) input.user_blocks
    }
  in
  Ok
    (match goes_on_from with
     | Some history -> go_on_from history input
     | None -> append_answers ~metadata answers input)
;;
