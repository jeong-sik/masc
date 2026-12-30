module Judgment = Keeper_board_attention_judgment

type assessment =
  | Decided of Judgment.t
  | Needs_review of string

type decision = Settled of Judgment.decision | Uncertain

let decision_label = function
  | Settled decision -> Judgment.decision_to_string decision
  | Uncertain -> "uncertain"
;;

type judged =
  { assessment : assessment
  ; confidence : float option
  }

type review_reason = Low_confidence | Comment_relevance
type settlement = Settle | Review of review_reason

let settlement ~floor ~confidence ~(signal : Board_dispatch.board_signal) (verdict : Judgment.t) =
  match confidence with
  | Some value when Float.compare value floor < 0 -> Review Low_confidence
  | None | Some _ ->
    match verdict.decision, signal.kind with
    | Judgment.Relevant, Board_dispatch.Board_comment_added _ -> Review Comment_relevance
    | Judgment.Not_relevant, _
    | Judgment.Relevant, (Board_dispatch.Board_post_created | Board_post_updated _
        | Board_reaction_changed _ | Board_vote_cast _) -> Settle
;;

open Result.Syntax

(* The explicit uncertainty choice delegates to the full lane. A decided
   answer's confidence goes back to the caller, which sends a decision below
   its settle floor to the full lane as well. *)
let relevance_choices () =
  let* relevant = Prompt_registry.render_prompt_template Prompt_names.judge_board_policy_relevant [] in
  let* not_relevant = Prompt_registry.render_prompt_template Prompt_names.judge_board_policy_not_relevant [] in
  let* uncertain = Prompt_registry.render_prompt_template Prompt_names.judge_board_system_one_uncertain [] in
  let* board_policy = Prompt_registry.render_prompt_template Prompt_names.judge_board_policy
      ["relevant_rule", relevant; "not_relevant_rule", not_relevant] in
  let* choices = System_one_types.choice_set
    ~options:(List.map (fun decision -> Settled decision) Judgment.all_of_decision @ [Uncertain])
    ~label:decision_label
    ~describe:(function
      | Settled Judgment.Relevant -> Some relevant
      | Settled Judgment.Not_relevant -> Some not_relevant
      | Uncertain -> Some uncertain)
  in
  Ok (choices, board_policy)
;;

let relevance_question_id = "relevance"

(* The keeper and its interests are in the question, and the state carries
   only the signal. Putting the role in the state led to more positive
   decisions in a 2026-10-01 comparison. Over 26 cases where the two shapes
   disagreed, a blind judge reading the production rule sided with this
   shape 23 times. The same shape lets one request carry a question per
   keeper for the same signal. *)
let relevance_question ~board_policy ~choices ~interests candidate =
  let* instructions =
    Prompt_registry.render_prompt_template Prompt_names.judge_board_system_one
      [ "board_policy", board_policy
      ; "keeper_name_json", Yojson.Safe.to_string (`String candidate.Keeper_board_attention_candidate.keeper_name)
      ; "board_interests_json", Yojson.Safe.to_string (`List (List.map (fun interest -> `String interest) interests))
      ]
  in
  Ok (System_one_types.choice_of_set ~instructions choices)
;;

let assessed (decided : decision System_one_types.decoded_choice) =
  let label = decision_label decided.choice in
  let rationale, confidence =
    match decided.distribution with
    | None -> "Model choice: " ^ label, None
    | Some { reported_probabilities; reported_probability_sum; confidence } ->
      let probabilities =
        List.map
          (fun (decision, probability) ->
             Printf.sprintf "%s:%.17g" (decision_label decision) probability)
          reported_probabilities
        |> String.concat ", "
      in
      Printf.sprintf
        "System One: %s (confidence=%.2f, reported_sum=%.17g, reported_values=%s)"
        label confidence reported_probability_sum probabilities,
      Some confidence
  in
  let assessment =
    match decided.choice with
    | Settled decision -> Decided { Judgment.decision; rationale }
    | Uncertain -> Needs_review rationale
  in
  { assessment; confidence }
;;

module Candidate = Keeper_board_attention_candidate
module Client = System_one_client

type route = Servers | Order of string

type receipt =
  { route : route
  ; requested_model : string
  ; provenance : Candidate.system_one_provenance
  ; passed_over : Client.visit list
  }

type answer_error = Missing_answer | Invalid_choice

let answer_error_to_string = function
  | Missing_answer -> "missing_answer"
  | Invalid_choice -> "invalid_choice"
;;

type failure =
  | Route_unavailable of System_one_config.unavailable_reason
  | Policy_unavailable
  | Invalid_interests
  | Question_unavailable
  | Duplicate_candidate
  | Different_signals
  | Unanswered of route * Client.visit list
  | Invalid_answer of receipt * answer_error

let provenance receipt = receipt.provenance
let before_request reason = Route_unavailable reason

let route_fields = function
  | Servers -> [ "kind", `String "servers" ]
  | Order name -> [ "kind", `String "order"; "order", `String name ]
;;

let receipt_fields receipt =
  route_fields receipt.route
  @ [ "requested_model", `String receipt.requested_model
    ; "provenance", Candidate.system_one_provenance_to_yojson
        ~requested_model:receipt.requested_model receipt.provenance
    ; "passed_over", `List (List.map Client.visit_to_yojson receipt.passed_over)
    ]
;;

let failure_detail = function
  | Route_unavailable reason -> System_one_config.unavailable_reason_to_string reason
  | Policy_unavailable -> "board_policy_unavailable"
  | Invalid_interests -> "invalid_board_interests"
  | Question_unavailable -> "board_question_unavailable"
  | Duplicate_candidate -> "duplicate_candidate"
  | Different_signals -> "different_signals"
  | Invalid_answer (_, reason) -> answer_error_to_string reason
  | Unanswered _ -> "no_usable_answer"
;;

let failure_fields failure =
  let evidence =
    match failure with
    | Route_unavailable _ | Policy_unavailable | Invalid_interests
    | Question_unavailable | Duplicate_candidate | Different_signals -> []
    | Unanswered (route, visits) ->
      route_fields route @ [ "attempts", `List (List.map Client.visit_to_yojson visits) ]
    | Invalid_answer (receipt, _) -> receipt_fields receipt
  in
  ("reason", `String (failure_detail failure)) :: evidence
;;

let prepared reason result = Result.map_error (fun (_ : string) -> reason) result

let question ~board_policy ~choices candidate =
  let* interests = prepared Invalid_interests (Candidate.board_interests candidate) in
  prepared Question_unavailable (relevance_question ~board_policy ~choices ~interests candidate)
;;

(* Capture the route that actually served this request. The next settings
   publication can change both the order and the accounts behind its name. *)
let evaluate ~clock ~(destinations : Client.destinations) ~state ~questions =
  let route =
    match destinations.route with
    | Client.Order order -> Order (System_one_order.name order)
    | Client.Servers _ -> Servers
  in
  match Client.evaluate ~clock ~destinations ~state ~questions () with
  | Error failure -> Error (Unanswered (route, List.map Client.visit (Client.attempts failure)))
  | Ok evaluated ->
    let provenance =
      { Candidate.destination_uri = evaluated.destination.destination_uri
      ; answering_model_id = evaluated.response.model
      ; request_body_sha256 = evaluated.request_body_sha256
      }
    in
    let receipt =
      { route
      ; requested_model = evaluated.destination.model
      ; provenance
      ; passed_over = List.map Client.visit evaluated.passed_over
      }
    in
    Ok (receipt, evaluated.response.answers)
;;

let decode choices answers id =
  match List.assoc_opt id answers with
  | None -> Error Missing_answer
  | Some answer ->
    (* Decoder diagnostics can contain the server's untrusted labels. *)
    match System_one_types.decode_choice choices answer with
    | Error (_ : string) -> Error Invalid_choice
    | Ok decided -> Ok (assessed decided)
;;

let judge_candidate ~clock ~destinations ~candidate () =
  let* choices, board_policy = prepared Policy_unavailable (relevance_choices ()) in
  let* question = question ~board_policy ~choices candidate in
  let state = `Assoc [ "signal", Candidate.judgment_signal candidate ] in
  let* receipt, answers =
    evaluate ~clock ~destinations ~state ~questions:[ relevance_question_id, question ]
  in
  let* judgment =
    decode choices answers relevance_question_id
    |> Result.map_error (fun detail -> Invalid_answer (receipt, detail))
  in
  Ok (receipt, judgment)
;;

let judge_candidates ~clock ~destinations ~candidates:(first, rest) () =
  let* choices, board_policy = prepared Policy_unavailable (relevance_choices ()) in
  let signal = Candidate.judgment_signal first in
  let rec questions seen = function
    | [] -> Ok []
    | candidate :: rest ->
      let id = candidate.Candidate.candidate_id in
      if List.mem id seen then Error Duplicate_candidate
      else if Candidate.judgment_signal candidate <> signal
      then Error Different_signals
      else
        let* question = question ~board_policy ~choices candidate in
        let* tail = questions (id :: seen) rest in
        Ok ((id, question) :: tail)
  in
  let candidates = first :: rest in
  let* questions = questions [] candidates in
  let* receipt, answers =
    evaluate ~clock ~destinations ~state:(`Assoc [ "signal", signal ]) ~questions
  in
  let per_candidate (candidate : Candidate.candidate) =
    candidate, decode choices answers candidate.candidate_id
  in
  Ok (receipt, List.map per_candidate candidates)
;;
