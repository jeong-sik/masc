module S = Mcp_protocol.Mcp_types
module Context = Lane_addon_call_context

let observe = "lane_observe"
let appraise = "candle_appraise"
let host_requests = "lane_host_requests"
let host_result = "lane_host_result"

let text : Yojson.Safe.t = `Assoc [ "type", `String "string"; "minLength", `Int 1 ]
let object_ : Yojson.Safe.t = `Assoc [ "type", `String "object"; "properties", `Assoc []; "additionalProperties", `Bool true ]
let only value : Yojson.Safe.t = `Assoc [ "type", `String "string"; "const", `String value ]
let either values : Yojson.Safe.t =
  `Assoc [ "type", `String "string"; "enum", `List (List.map (fun value -> `String value) values) ]

let closed ?required properties : Yojson.Safe.t =
  let required = Option.value required ~default:(List.map fst properties) in
  `Assoc [ "type", `String "object"; "additionalProperties", `Bool false; "properties", `Assoc properties;
           "required", `List (List.map (fun key -> `String key) required) ]

let one_of alternatives : Yojson.Safe.t = `Assoc [ "type", `String "object"; "oneOf", `List alternatives ]

let request =
  let given = [
    "request_id", text;
    "identity", closed [ "goal_id", text; "request_id", text; "verification_run_id", text ];
    "input", object_; "schema", object_; "prompt", text ] in
  one_of [
    closed (given @ [ "stage", either [ "grade"; "weights" ] ]);
    closed (given @ [ "stage", either [ "relation" ]; "task_id", text ]) ]

let appraisal = one_of [
    closed [ "kind", only "submit"; "request", request ];
    closed [ "kind", only "read"; "request_id", text ] ]

let status = one_of [
    closed [ "request_id", text; "state", either [ "absent"; "pending" ] ];
    closed [ "request_id", text; "state", only "finished"; "result", object_ ] ]

let tool ?output_schema name description input_schema : S.tool =
  { name; description = Some description; input_schema; output_schema; title = None; icon = None; execution = None;
    annotations = None }

let all = [
  tool observe "How many appraisals wait and how many are kept." Addon_worker.input_schema
    ~output_schema:Addon_worker.output_schema;
  tool appraise "Read what became of an appraisal request. Only the server submits one." appraisal
    ~output_schema:status;
  tool Context.tool_name "The host's caller envelope. Never exported." Context.input_schema;
  tool host_requests "The appraisals that wait for a model, one page at a time." (closed ~required:[] [ "after", text ]);
  tool host_result "Keep the judgment of one waiting appraisal." (closed [ "request_id", text; "result", object_ ]) ]
