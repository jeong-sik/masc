(** Shared trust classification for LLM usage telemetry.

    This module validates provider-reported usage shape without inferring
    provider/model-specific behavior. Concrete runtime identity and capability
    semantics belong to AGENT_CORE. *)

type t =
  | Usage_missing
  | Usage_trusted
  | Usage_untrusted of string list

let to_string = function
  | Usage_missing -> "missing"
  | Usage_trusted -> "trusted"
  | Usage_untrusted _ -> "untrusted"

let reasons = function
  | Usage_untrusted reasons -> reasons
  | Usage_missing | Usage_trusted -> []

let warns_operator = function
  | Usage_missing | Usage_trusted -> false
  | Usage_untrusted _ -> true

let json_fields trust =
  [
    ("usage_trust", `String (to_string trust));
    ( "usage_anomaly",
      `Bool
        (match trust with
         | Usage_untrusted _ -> true
         | Usage_missing | Usage_trusted -> false) );
    ( "usage_anomaly_reasons",
      `List (List.map (fun reason -> `String reason) (reasons trust)) );
  ]

let add_reason reason reasons =
  if List.mem reason reasons then reasons else reason :: reasons

let reported_usage (response : Agent_core.Types.api_response) =
  match response.telemetry with
  | Some { reported_token_usage = Some _; _ } ->
    let counts = Agent_core.Types.reported_tokens response in
    (match counts.reported_input_tokens, counts.reported_output_tokens with
     | Some input_tokens, Some output_tokens ->
       let reported = Option.value response.usage ~default:Agent_core.Types.zero_api_usage in
       Some { reported with input_tokens; output_tokens }
     | None, _ | Some _, None -> None)
  | Some { reported_token_usage = None; _ } | None ->
    (* A typed transport supplies a whole record. Keep invalid signs for
       classification rather than turning a bad report into an omission. *)
    response.usage
;;

let classify ~(usage_reported : bool)
    ~(usage : Agent_core.Types.api_usage) : t =
  if not usage_reported then Usage_missing
  else
    let reasons = ref [] in
    let add reason = reasons := add_reason reason !reasons in
    if usage.input_tokens < 0 then add "negative_input_tokens";
    if usage.output_tokens < 0 then add "negative_output_tokens";
    if usage.cache_creation_input_tokens < 0 then
      add "negative_cache_creation_tokens";
    if usage.cache_read_input_tokens < 0 then add "negative_cache_read_tokens";
    match List.rev !reasons with
    | [] -> Usage_trusted
    | reasons -> Usage_untrusted reasons

let of_usage = function
  | Some usage -> classify ~usage_reported:true ~usage
  | None -> Usage_missing
;;
