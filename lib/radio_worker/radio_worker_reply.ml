module Call = Lane_addon_call_context
module Frame = Lane_worker_reply
module Laws = Radio_worker_laws
module Wire = Lane_action_wire

type port = Operator | Keeper

let text ?meta ?summary value =
  let line = match summary with Some line -> line | None -> Yojson.Safe.to_string value in
  Frame.text ~structured:value ?meta ~is_error:(Option.is_some meta) line

let envelope status answer =
  [ "status", Wire.status_json status; "result", answer ]

let confirmed port desk observation answer =
  match port with
  | Keeper -> text answer
  | Operator ->
    let summary = match (desk : Laws.desk) with
      | Settings -> Some "Radio station settings"
      | Voices -> Some "Radio voice settings"
      | Configure | Listeners | Shifts | Request_reply | Newsroom -> None in
    let fields = match (observation : Laws.observation) with
      | Reads_only -> [ Call.operator_effect Reads_only ]
      | Observe | Reload -> [] in
    text ?summary (`Assoc (envelope Package_confirmed answer @ fields))

(* The desk accounts for the voice page. Reserve everything else, including
   the summary, the observation marker and the widest id sent by the host. *)
let voice_room ~max_reply_bytes =
  let reply = confirmed Operator Voices Reads_only `Null in
  let overhead = Frame.bytes reply - String.length (Yojson.Safe.to_string `Null) in
  Int.max 0 (max_reply_bytes - overhead)

let failure port ~status ~meta ~code ~message =
  let reason = `Assoc [ "code", `String code; "message", `String message ] in
  match port with
  | Operator -> text (`Assoc (envelope status reason))
  | Keeper -> text ~meta reason

let unavailable port =
  let meta = Lane_addon_tool_result.of_failure Tool_result.Runtime_failure Effect_outcome_unknown in
  failure port ~status:Package_outcome_unknown ~meta ~code:"unavailable" ~message:"Radio service temporarily unavailable"

let unavailable_before_effect port =
  let meta = Lane_addon_tool_result.of_failure Tool_result.Runtime_failure Proven_pre_effect in
  failure port ~status:Package_failed_before_effect ~meta ~code:"unavailable"
    ~message:"Radio service unavailable before any change to the station"

let refused port ~code ~reason =
  let meta = Lane_addon_tool_result.of_failure Tool_result.Workflow_rejection Proven_pre_effect in
  failure port ~status:Package_failed_before_effect ~meta ~code ~message:(Radio_station.Text.beginning ~most:240 reason)
