module Context = Keeper_librarian_context
module Decision = System_one_types

type verdict = Faithful | Needs_revision | Insufficient_evidence
let label = function
  | Faithful -> "faithful"
  | Needs_revision -> "needs_revision"
  | Insufficient_evidence -> "insufficient_evidence"
let choices ~describe = Decision.choice_set
  ~options:[Faithful; Needs_revision; Insufficient_evidence] ~label
  ~describe
let question_id = "meaning_preservation"
let question () =
  let open Result.Syntax in
  let* faithful = Prompt_registry.render_prompt_template Prompt_names.librarian_context_review_faithful [] in
  let* needs_revision = Prompt_registry.render_prompt_template Prompt_names.librarian_context_review_needs_revision [] in
  let* insufficient_evidence = Prompt_registry.render_prompt_template Prompt_names.librarian_context_review_insufficient_evidence [] in
  let* choices = choices ~describe:(function
    | Faithful -> Some faithful
    | Needs_revision -> Some needs_revision
    | Insufficient_evidence -> Some insufficient_evidence) in
  let* instructions =
    Prompt_registry.render_prompt_template Prompt_names.librarian_context_review []
  in
  Ok (choices, Decision.choice_of_set ~instructions choices)

type request = { destinations : System_one_client.destination_id list; state : Yojson.Safe.t; question : Decision.question }
type result =
  | Judged of { receipt : System_one_client.evaluated; verdict : verdict }
  | Invalid_answer of { receipt : System_one_client.evaluated; detail : string }
  | Stopped of System_one_client.failure
  | Failed of System_one_client.failure
type skip_reason = No_contexts | Unavailable of System_one_config.unavailable_reason
  | Invalid_question of string
type observation =
  | Skipped of skip_reason
  | Checking of request
  | Complete of
      { request : request
      ; result : result
      ; elapsed_s : float
      ; resumed_after_settings_change : bool
      }

let source_json (s : Context.source) =
  `Assoc ["reference", `String s.reference; "content", (Context.public_source s).content]
module String_set = Set.Make (String)

let state (input : Context.input) (proposed : Context.pocket list) =
  let selected_set =
    List.fold_left
      (fun acc (p : Context.pocket) ->
         List.fold_left (fun acc s -> String_set.add s acc) acc p.sources)
      String_set.empty
      proposed
  in
  let targets_set =
    List.fold_left
      (fun acc (p : Context.pocket) ->
         List.fold_left (fun acc id -> String_set.add id acc) acc p.merge_contexts)
      String_set.empty
      proposed
  in
  let previous = match input.previous with
    | None -> []
    | Some previous -> List.filter_map (fun (p : Context.pocket) ->
        if not (String_set.mem p.id targets_set) then None else
        let pocket_sources_set = String_set.of_list p.sources in
        Some (`Assoc ["id", `String p.id; "context", `String p.context;
          "next_steps", Json_encode.string_list p.next_steps;
          "completeness", `String (match p.completeness with
            | Context.Current -> "current" | Needs_reconsideration -> "needs_reconsideration");
          "sources", `List (List.filter_map (fun (s : Context.source) ->
            if String_set.mem s.reference pocket_sources_set then Some (source_json s) else None) previous.sources)])) previous.pockets
  in
  `Assoc ["proposed_contexts", Context.pockets_to_json proposed;
    "selected_sources", `List (List.filter_map (fun (s : Context.source) ->
      if String_set.mem s.reference selected_set then Some (source_json s) else None) input.sources);
    "merged_previous", `List previous;
    "observed_references", Json_encode.string_list (List.map (fun (s : Context.source) -> s.reference) input.sources);
    "unavailable", Json_encode.string_list input.unavailable;
    "execution_basis", `Assoc [
      "previous", Json_encode.string_opt (Option.bind input.previous (fun s -> s.Context.execution_basis));
      "current", Json_encode.string_opt input.execution_basis]]

let receipt_json (r : System_one_client.evaluated) =
  `Assoc ["model", `String r.response.model;
    "destination_uri", `String r.destination.destination_uri;
    "requested_model", `String r.destination.model;
    "passed_over", `List (List.map System_one_client.attempt_to_yojson r.passed_over);
    "request_body_sha256", `String r.request_body_sha256;
    "answers", `Assoc (List.map (fun (id, answer) -> id, Decision.answer_to_yojson answer) r.response.answers);
    "usage", (match r.response.usage with None -> `Null | Some u ->
      `Assoc ["input_tokens", `Int u.input_tokens; "output_tokens", `Int u.output_tokens])]
let request_json request = `Assoc [
  "destinations", `List (List.map System_one_client.destination_id_to_yojson request.destinations);
  "state", request.state;
  "questions", `Assoc [question_id, Decision.question_to_yojson request.question]]
let observation_to_yojson = function
  | Skipped reason -> `Assoc ["status", `String "skipped"; "reason", `String (match reason with
      | No_contexts -> "no_contexts"
      | Unavailable r -> System_one_config.unavailable_reason_to_string r
      | Invalid_question detail -> detail)]
  | Checking request -> `Assoc ["status", `String "incomplete"; "request", request_json request]
  | Complete {request; result; elapsed_s; resumed_after_settings_change} ->
    let fields = match result with
      | Judged {receipt; verdict} -> ["status", `String "judged"; "verdict", `String (label verdict); "response", receipt_json receipt]
      | Invalid_answer {receipt; detail} -> ["status", `String "invalid_answer"; "detail", `String detail; "response", receipt_json receipt]
      | Stopped failure -> ["status", `String "withdrawn"; "failure", System_one_client.failure_to_yojson failure]
      | Failed failure -> ["status", `String "failed"; "failure", System_one_client.failure_to_yojson failure]
    in `Assoc (fields @
      [ "elapsed_s", `Float elapsed_s
      ; "resumed_after_settings_change", `Bool resumed_after_settings_change
      ; "request", request_json request ])

type withholding_kind =
  | Not_withheld
  | Withdrawn
  | Needs_revision
  | Review_failed of string

let withholding_kind = function
  | Skipped _
  | Complete { result = Judged { verdict = Faithful | Insufficient_evidence; _ }; _ } ->
    Not_withheld
  | Checking _ -> Review_failed "review incomplete"
  | Complete { result = Stopped _; _ } -> Withdrawn
  | Complete { result = Judged { verdict = Needs_revision; _ }; _ } -> Needs_revision
  | Complete { result = Invalid_answer { detail; _ }; _ } ->
    Review_failed ("invalid review answer: " ^ detail)
  | Complete { result = Failed failure; _ } ->
    Review_failed
      ("review failed: " ^ Yojson.Safe.to_string (System_one_client.failure_to_yojson failure))

let run ?withdrawal ?(observe = fun _ -> ()) ~clock ~keeper_id ~input ~proposed () =
  let finish observation = observe observation; observation in
  if proposed = [] then finish (Skipped No_contexts) else
  let policy = System_one_config.current () in
  match System_one_config.for_keeper policy Context_review ~keeper_id with
  | Error reason -> finish (Skipped (Unavailable reason))
  | Ok armed ->
    match question () with
    | Error detail -> finish (Skipped (Invalid_question detail))
    | Ok (choices, question) ->
    let first, rest = System_one_client.identify_all armed in
    let request = { destinations = first :: rest;
      state = state input proposed; question } in
    observe (Checking request);
    let now () = Eio.Time.now clock in
    let started = now () in
    let ask destinations =
      System_one_client.evaluate ?withdrawal ~clock ~destinations
        ~state:request.state ~questions:[question_id, request.question] ()
    in
    let reviewed, resumed_after_settings_change =
      match ask armed with
      | Ok _ as answered -> answered, false
      | Error failure as original ->
        (match System_one_config.refresh_unsent policy Context_review ~keeper_id armed failure with
         | None -> original, false
         | Some fresh -> ask fresh, true)
    in
    let complete result =
      finish (Complete {request; result; elapsed_s = now () -. started; resumed_after_settings_change})
    in
    match reviewed with
      | Error failure when System_one_client.withdrawn_before_dispatch failure ->
        finish (Skipped (Unavailable Policy_changed))
      | Error failure ->
        let stopped (attempt : System_one_client.attempt) =
          attempt.refusal = System_one_client.Not_dispatched Request_withdrawn
        in
        if List.exists stopped (System_one_client.attempts failure)
        then complete (Stopped failure)
        else complete (Failed failure)
      | Ok receipt ->
        let decoded = match receipt.response.answers with
          | [id, answer] when String.equal id question_id -> Decision.decode_choice choices answer
          | _ -> Error "context review requires exactly one meaning_preservation answer" in
        match decoded with
        | Ok answer -> complete (Judged {receipt; verdict = answer.choice})
        | Error detail -> complete (Invalid_answer {receipt; detail})
