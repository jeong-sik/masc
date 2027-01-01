(* 심판 모델의 JSON 출력과 judge_synthesis 사이의 변환.
   계약: panel_judge_parse.mli *)

open Result.Syntax

let wire_field_consensus = "consensus"
let wire_field_consensus_text = "text"
let wire_field_supporting_models = "supporting_models"
let wire_field_contradictions = "contradictions"
let wire_field_topic = "topic"
let wire_field_positions = "positions"
let wire_field_model = "model"
let wire_field_stance = "stance"
let wire_field_evidence = "evidence"
let wire_field_partial_coverage = "partial_coverage"
let wire_field_addressed_by = "addressed_by"
let wire_field_missing = "missing"
let wire_field_unique_insights = "unique_insights"
let wire_field_blind_spots = "blind_spots"
let wire_field_resolved_answer = "resolved_answer"
let wire_field_decision = "decision"
let wire_field_decision_kind = "kind"
let wire_field_answer = "answer"
let wire_decision_answer = "answer"
let wire_decision_recommend = "recommend"
let wire_decision_insufficient = "insufficient"
let wire_field_recommend_action = "action"
let wire_field_recommend_rationale = "rationale"

let wire_strings values = `List (List.map (fun value -> `String value) values)

let decision_to_wire (decision : Panel_types.judge_decision) =
  let tagged tag fields = `Assoc ((wire_field_decision_kind, `String tag) :: fields) in
  match decision with
  | Answer answer -> tagged wire_decision_answer [wire_field_answer, `String answer]
  | Recommend {action; rationale} ->
      tagged wire_decision_recommend
        [wire_field_recommend_action, `String action; wire_field_recommend_rationale, `String rationale]
  | Insufficient {missing_for_decision} ->
      tagged wire_decision_insufficient [wire_field_missing, wire_strings missing_for_decision]

(* One typed field definition supplies both the JSON schema and its decoder.
   A present malformed array element fails the whole synthesis; no element is
   silently omitted while constructing a judge result. *)

type 'a codec =
  { schema : Yojson.Safe.t
  ; decode : string -> Yojson.Safe.t -> ('a, string) result
  }

type 'a field =
  { key : string
  ; value : 'a codec
  ; required : bool
  ; default : 'a option
  }

type packed_field = Field : 'a field -> packed_field

let required key value = { key; value; required = true; default = None }
let optional ?default key value = { key; value; required = false; default }

let string_codec =
  { schema = `Assoc [ "type", `String "string" ]
  ; decode =
      (fun path -> function
        | `String value -> Ok value
        | _ -> Error (path ^ ": expected string"))
  }

(* Unicode White_Space is the single classification authority. Derive the
   schema character class from the same property used by the decoder, once at
   module initialization. Preserve any supported answer bytes unchanged. *)
let nonblank_pattern =
  let pattern = Buffer.create 64 in
  Buffer.add_string pattern "[^";
  for code = Uchar.to_int Uchar.min to Uchar.to_int Uchar.max do
    if Uchar.is_valid code then begin
      let uchar = Uchar.of_int code in
      if Uucp.White.is_white_space uchar then Buffer.add_utf_8_uchar pattern uchar
    end
  done;
  Buffer.add_char pattern ']';
  Buffer.contents pattern

let nonblank_string_codec =
  { schema =
      `Assoc
        [ "type", `String "string"
        ; "pattern", `String nonblank_pattern
        ]
  ; decode =
      (fun path json ->
        let* value = string_codec.decode path json in
        let* has_content = Uutf.String.fold_utf_8
            (fun result _ char ->
              let* found = result in
              match char with
              | `Uchar uchar -> Ok (found || not (Uucp.White.is_white_space uchar))
              | `Malformed _ -> Error (path ^ ": expected UTF-8 string"))
            (Ok false) value in
        if has_content then Ok value
        else Error (path ^ ": expected nonblank string"))
  }

let enum_codec values =
  { schema =
      `Assoc
        [ "type", `String "string"
        ; "enum", `List (List.map (fun value -> `String value) values)
        ]
  ; decode =
      (fun path json ->
        let* value = string_codec.decode path json in
        if List.mem value values then Ok value
        else Error (path ^ ": unknown value " ^ value))
  }

let list_codec item =
  let rec collect path index acc = function
    | [] -> Ok (List.rev acc)
    | value :: rest ->
      let* parsed =
        item.decode (Printf.sprintf "%s[%d]" path index) value
      in
      collect path (index + 1) (parsed :: acc) rest
  in
  { schema = `Assoc [ "type", `String "array"; "items", item.schema ]
  ; decode =
      (fun path -> function
        | `List values -> collect path 0 [] values
        | _ -> Error (path ^ ": expected array"))
  }

let object_codec fields construct =
  let properties =
    List.map (fun (Field field) -> field.key, field.value.schema) fields
  in
  let required_fields =
    fields
    |> List.filter (fun (Field field) -> field.required)
    |> List.map (fun (Field field) -> `String field.key)
  in
  let allowed = List.map fst properties in
  let rec check_keys path seen = function
    | [] -> Ok ()
    | (key, _) :: rest ->
      if List.mem key seen then Error (path ^ "." ^ key ^ ": duplicate field")
      else if List.mem key allowed then check_keys path (key :: seen) rest
      else Error (path ^ "." ^ key ^ ": unknown field")
  in
  { schema =
      `Assoc
        [ "type", `String "object"
        ; "additionalProperties", `Bool false
        ; "properties", `Assoc properties
        ; "required", `List required_fields
        ]
  ; decode =
      (fun path -> function
        | `Assoc kvs ->
          let* () = check_keys path [] kvs in
          construct path kvs
        | _ -> Error (path ^ ": expected object"))
  }

let get path kvs field =
  let location = path ^ "." ^ field.key in
  match List.assoc_opt field.key kvs with
  | Some value -> field.value.decode location value
  | None ->
    (match field.default with
     | Some value -> Ok value
     | None -> Error (location ^ ": missing"))

let get_optional path kvs field =
  match List.assoc_opt field.key kvs with
  | None -> Ok None
  | Some value ->
    let* value = field.value.decode (path ^ "." ^ field.key) value in
    Ok (Some value)

let string_array_codec = list_codec string_codec
let model_ids = list_codec nonblank_string_codec

let claim_text = required wire_field_consensus_text string_codec
let claim_models = optional ~default:[] wire_field_supporting_models model_ids

let claim_codec =
  object_codec [ Field claim_text; Field claim_models ] (fun path kvs ->
    let* text = get path kvs claim_text in
    let* supporting_models = get path kvs claim_models in
    Ok { Panel_types.text; supporting_models })

let position_model = required wire_field_model nonblank_string_codec
let position_stance = required wire_field_stance string_codec

let position_codec =
  object_codec [ Field position_model; Field position_stance ] (fun path kvs ->
    let* model = get path kvs position_model in
    let* stance = get path kvs position_stance in
    Ok (model, stance))

let contradiction_topic = required wire_field_topic string_codec
let contradiction_positions =
  optional ~default:[] wire_field_positions (list_codec position_codec)
let contradiction_evidence =
  optional ~default:[] wire_field_evidence string_array_codec

let contradiction_codec =
  object_codec
    [ Field contradiction_topic
    ; Field contradiction_positions
    ; Field contradiction_evidence
    ]
    (fun path kvs ->
      let* topic = get path kvs contradiction_topic in
      let* positions = get path kvs contradiction_positions in
      let* evidence = get path kvs contradiction_evidence in
      Ok { Panel_types.topic; positions; evidence })

let coverage_topic = required wire_field_topic string_codec
let coverage_models =
  optional ~default:[] wire_field_addressed_by model_ids
let coverage_missing = optional wire_field_missing string_codec

let coverage_codec =
  object_codec
    [ Field coverage_topic; Field coverage_models; Field coverage_missing ]
    (fun path kvs ->
      let* gap_topic = get path kvs coverage_topic in
      let* addressed_by = get path kvs coverage_models in
      let* missing = get_optional path kvs coverage_missing in
      Ok { Panel_types.gap_topic; addressed_by; missing })

let insight_text = required wire_field_consensus_text string_codec
let insight_model = required wire_field_model nonblank_string_codec

let insight_codec =
  object_codec [ Field insight_text; Field insight_model ] (fun path kvs ->
    let* insight_text = get path kvs insight_text in
    let* from_model = get path kvs insight_model in
    Ok { Panel_types.insight_text; from_model })

let decision_case kind fields construct =
  let tag = required wire_field_decision_kind (enum_codec [ kind ]) in
  object_codec (Field tag :: fields) (fun path kvs ->
    let* _ = get path kvs tag in
    construct path kvs)

let decision_answer = required wire_field_answer nonblank_string_codec
let decision_action = required wire_field_recommend_action nonblank_string_codec
let decision_rationale = required wire_field_recommend_rationale nonblank_string_codec
let decision_missing =
  optional ~default:[] wire_field_missing string_array_codec

let decision_answer_codec =
  decision_case wire_decision_answer [ Field decision_answer ] (fun path kvs ->
    let* answer = get path kvs decision_answer in
    Ok (Panel_types.Answer answer))

let decision_recommend_codec =
  decision_case wire_decision_recommend
    [ Field decision_action; Field decision_rationale ]
    (fun path kvs ->
      let* action = get path kvs decision_action in
      let* rationale = get path kvs decision_rationale in
      Ok (Panel_types.Recommend { action; rationale }))

let decision_insufficient_codec =
  decision_case wire_decision_insufficient [ Field decision_missing ]
    (fun path kvs ->
      let* missing_for_decision = get path kvs decision_missing in
      Ok (Panel_types.Insufficient { missing_for_decision }))

let consensus = optional ~default:[] wire_field_consensus (list_codec claim_codec)
let contradictions =
  optional ~default:[] wire_field_contradictions (list_codec contradiction_codec)
let partial_coverage =
  optional ~default:[] wire_field_partial_coverage (list_codec coverage_codec)
let unique_insights =
  optional ~default:[] wire_field_unique_insights (list_codec insight_codec)
let blind_spots = optional ~default:[] wire_field_blind_spots string_array_codec
let synthesis_case ~resolved_value ~decision_value =
  let resolved_answer = required wire_field_resolved_answer resolved_value in
  let decision = required wire_field_decision decision_value in
  object_codec
    [ Field consensus
    ; Field contradictions
    ; Field partial_coverage
    ; Field unique_insights
    ; Field blind_spots
    ; Field resolved_answer
    ; Field decision
    ]
    (fun path kvs ->
      let* consensus = get path kvs consensus in
      let* contradictions = get path kvs contradictions in
      let* partial_coverage = get path kvs partial_coverage in
      let* unique_insights = get path kvs unique_insights in
      let* blind_spots = get path kvs blind_spots in
      let* resolved_answer = get path kvs resolved_answer in
      let* decision = get path kvs decision in
      Ok
        { Panel_types.consensus
        ; contradictions
        ; partial_coverage
        ; unique_insights
        ; blind_spots
        ; resolved_answer
        ; decision
        })

let synthesis_codec =
  let cases =
    [ wire_decision_answer,
      synthesis_case ~resolved_value:nonblank_string_codec
        ~decision_value:decision_answer_codec
    ; wire_decision_recommend,
      synthesis_case ~resolved_value:nonblank_string_codec
        ~decision_value:decision_recommend_codec
    ; wire_decision_insufficient,
      synthesis_case ~resolved_value:string_codec
        ~decision_value:decision_insufficient_codec
    ]
  in
  { schema =
      `Assoc [ "oneOf", `List (List.map (fun (_, codec) -> codec.schema) cases) ]
  ; decode =
      (fun path -> function
        | `Assoc kvs as json ->
          let decision_path = path ^ "." ^ wire_field_decision in
          let* fields =
            match List.assoc_opt wire_field_decision kvs with
            | Some (`Assoc fields) -> Ok fields
            | Some _ -> Error (decision_path ^ ": expected object")
            | None -> Error (decision_path ^ ": missing")
          in
          let kind_path = decision_path ^ "." ^ wire_field_decision_kind in
          let* kind =
            match List.assoc_opt wire_field_decision_kind fields with
            | Some value -> string_codec.decode kind_path value
            | None -> Error (kind_path ^ ": missing")
          in
          (match List.assoc_opt kind cases with
           | Some codec -> codec.decode path json
           | None -> Error (kind_path ^ ": unknown value " ^ kind))
        | _ -> Error (path ^ ": expected object"))
  }

let output_schema = synthesis_codec.schema

let synthesis_to_wire (synthesis : Panel_types.judge_synthesis) : Yojson.Safe.t =
  let items encode rows = `List (List.map encode rows) in
  let claim (row : Panel_types.claim) =
    `Assoc [ claim_text.key, `String row.text
           ; claim_models.key, wire_strings row.supporting_models ]
  in
  let position (model, stance) =
    `Assoc [ position_model.key, `String model; position_stance.key, `String stance ]
  in
  let contradiction (row : Panel_types.contradiction) =
    `Assoc [ contradiction_topic.key, `String row.topic
           ; contradiction_positions.key, items position row.positions
           ; contradiction_evidence.key, wire_strings row.evidence ]
  in
  let coverage (row : Panel_types.coverage_gap) =
    let missing = match row.missing with
      | None -> []
      | Some text -> [coverage_missing.key, `String text]
    in
    `Assoc ((coverage_topic.key, `String row.gap_topic)
            :: (coverage_models.key, wire_strings row.addressed_by) :: missing)
  in
  let insight (row : Panel_types.insight) =
    `Assoc [ insight_text.key, `String row.insight_text; insight_model.key, `String row.from_model ]
  in
  `Assoc
    [ consensus.key, items claim synthesis.consensus
    ; contradictions.key, items contradiction synthesis.contradictions
    ; partial_coverage.key, items coverage synthesis.partial_coverage
    ; unique_insights.key, items insight synthesis.unique_insights
    ; blind_spots.key, wire_strings synthesis.blind_spots
    ; wire_field_resolved_answer, `String synthesis.resolved_answer
    ; wire_field_decision, decision_to_wire synthesis.decision
    ]

let of_json (json : Yojson.Safe.t) : (Panel_types.judge_synthesis, string) result =
  synthesis_codec.decode "judge" json

type parse_failure = Invalid_json of string | Invalid_synthesis of string

(* A truncated answer can still contain an entire JSON object. Only unwrap
   the two supported forms after observing the end of the response. *)
let response_body text =
  let s = String.trim text in
  let fence = "```" in
  if not (String.starts_with ~prefix:fence s) then Ok s
  else
    match String.index_opt s '\n', String.rindex_opt s '\n' with
    | Some first, Some last when first < last ->
      let marker = String.length fence in
      let language =
        String.sub s marker (first - marker) |> String.trim |> String.lowercase_ascii
      in
      let closing = String.sub s (last + 1) (String.length s - last - 1) |> String.trim in
      if not (String.equal closing fence) then Error (Invalid_json "missing closing judge fence")
      else if String.equal language "" || String.equal language "json" then
        Ok (String.sub s (first + 1) (last - first - 1))
      else Error (Invalid_json "unexpected judge fence language")
    | _ -> Error (Invalid_json "incomplete judge fence")

let of_string_detailed (s : string) =
  let* s = response_body s in
  match Yojson.Safe.from_string s with
  | json -> Result.map_error (fun detail -> Invalid_synthesis detail) (of_json json)
  | exception Yojson.Json_error detail -> Error (Invalid_json detail)

let of_string s =
  of_string_detailed s
  |> Result.map_error (function
    | Invalid_json detail -> "invalid JSON: " ^ detail
    | Invalid_synthesis detail -> detail)
