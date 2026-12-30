type t = Not_assessed | Trusted | Missing | Partial | Untrusted of string list

let label = function
  | Not_assessed -> None
  | Trusted -> Some "trusted"
  | Missing -> Some "missing"
  | Partial -> Some "partial"
  | Untrusted _ -> Some "untrusted"
;;

let reasons = function
  | Untrusted reasons -> reasons
  | Not_assessed | Trusted | Missing | Partial -> []
;;

let permits_counters = function
  | Not_assessed | Trusted -> true
  | Missing | Partial | Untrusted _ -> false
;;

let values fields key =
  List.filter_map (fun (name, value) -> if String.equal key name then Some value else None) fields
;;

let declaration fields =
  let claims = match values fields "usage_trust" with
    | [] -> Not_assessed
    | [ `String "trusted" ] -> Trusted
    | [ `String "missing" ] -> Missing
    | [ `String "partial" ] -> Partial
    | [ `String "untrusted" ] -> Untrusted []
    | _ -> Untrusted [ "invalid_usage_trust" ]
  in
  let reported = match values fields "usage_anomaly_reasons" with
    | [] -> []
    | [ `List entries ] ->
      List.map (function
        | `String reason when String.trim reason <> "" -> reason
        | _ -> "invalid_usage_anomaly_reason") entries
    | _ -> [ "invalid_usage_anomaly_reasons" ]
  in
  let anomalies = match values fields "usage_anomaly" with
    | [] | [ `Bool false ] -> reported
    | [ `Bool true ] -> if reported = [] then [ "usage_anomaly" ] else reported
    | _ -> "invalid_usage_anomaly" :: reported
  in
  if anomalies = [] then claims else Untrusted (reasons claims @ anomalies)
;;

let read ~reported fields =
  let claim = declaration fields in
  let invalid = ref (reasons claim) in
  let reject reason =
    if not (List.mem reason !invalid) then invalid := !invalid @ [reason]
  in
  let count key =
    match values fields key with
    | [] | [ `Null ] -> None
    | [ `Int n ] when n >= 0 -> Some n
    | [ `Int _ ] -> reject ("negative_" ^ key); None
    | _ -> reject ("invalid_" ^ key); None
  in
  let input = count "input_tokens" in
  let output = count "output_tokens" in
  let cached = count "cache_read_tokens" in
  let created = count "cache_creation_tokens" in
  ignore (count "reasoning_tokens" : int option);
  (match input, cached, created with
   | Some input, Some _, _ ->
     if Option.is_none (Prompt_cache_counts.make ~input ~read:cached ~write:created)
     then reject "cache_tokens_exceed_input"
   | Some input, None, Some write when write > input -> reject "cache_tokens_exceed_input"
   | None, _, _ | Some _, None, _ -> ());
  match !invalid, claim with
  | (_ :: _ as reasons), _ -> Untrusted reasons
  | [], (Untrusted _ | Missing | Partial) -> claim
  | [], (Not_assessed | Trusted) ->
    if not reported then Missing
    else match input, output with
      | Some _, Some _ -> claim
      | None, _ | Some _, None -> Not_assessed
;;
