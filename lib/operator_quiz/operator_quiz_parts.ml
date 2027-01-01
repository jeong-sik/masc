module Field = Addon_records.Field
module Json = Addon_records.Json

type log_error = Addon_records.Errors.log_error

open Result.Syntax
let refuse text = Error (`Log_error text)

(* The string under [key] of an object, the tag a reader dispatches on, and
   the value itself for the refusal's repr. Not an object: [label] refuses. *)
let tag value ~key ~label =
  match value with
  | `Assoc fields ->
    let named = Field.get fields key in
    let text = match named with
      | `String text -> Some text
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None in
    Ok (text, named)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " must be an object")

let only_kind value label = let* _ = Field.exact value [ "kind" ] label in Ok ()

let request_id fields label = Field.text (Field.get fields "request_id") (label ^ ".request_id")

module Study = struct
  type format = Mixed | Quick | Explain
  type 'targets mode =
    | Read of { format : format; initial_window_hours : int option }
    | Review of 'targets

  type scopes = (string * string) list
  type target = { ask_id : string; question_id : string }
  type file_versions = All_versions | Last_read
  type t = { mode : target list mode; scopes : scopes; file_versions : file_versions }

  let version_key = "repository_file_versions"

  let file_versions fields = match List.assoc_opt version_key fields with
    | None | Some (`String "all") -> Ok All_versions
    | Some (`String "last_read") -> Ok Last_read
    | Some _ -> Error "repository_file_versions must be all or last_read"

  let file_versions_field = function
    | All_versions -> version_key, `String "all"
    | Last_read -> version_key, `String "last_read"

  let formats = [ Mixed; Quick; Explain ]
  let mixed = Read { format = Mixed; initial_window_hours = None }

  let name = function
    | Read { format = Mixed; _ } -> "mixed"
    | Read { format = Quick; _ } -> "quick"
    | Read { format = Explain; _ } -> "explain"
    | Review _ -> "review"

  let of_string text =
    let modes = List.map (fun format -> Read { format; initial_window_hours = None }) formats in
    List.find_opt (fun mode -> String.equal text (name mode)) (Review () :: modes)

  let requested study = match study.mode with
    | Read { format; initial_window_hours } -> Read { format; initial_window_hours }
    | Review _ -> Review ()

  (* The prompt may draw on uncited material too. A missing scope is not
     permission to send a session to a model under a new binding. *)
  let covers scopes = function
    | None -> false
    | Some study ->
      List.for_all (fun (id, digest) -> List.assoc_opt id scopes = Some digest) study.scopes

  let target_json target =
    `Assoc [ "ask_id", `String target.ask_id; "question_id", `String target.question_id ]

  let to_json { mode; scopes; file_versions } =
    let settings = match mode with
      | Read { initial_window_hours; _ } ->
        "initial_window_hours", (match initial_window_hours with None -> `Null | Some n -> `Int n)
      | Review targets -> "targets", `List (List.map target_json targets) in
    (* The default and direct reviews retain the original log format. *)
    let versions = match file_versions with
      | All_versions -> []
      | Last_read -> [file_versions_field file_versions] in
    `Assoc ([ "mode", `String (name mode);
              "scopes", `Assoc (List.map (fun (id, digest) -> id, `String digest) scopes); settings ] @ versions)

  let target_of_json value =
    let* fields = Field.exact value [ "ask_id"; "question_id" ] "study.target" in
    let* ask_id = Field.text (Field.get fields "ask_id") "study.target.ask_id" in
    let* question_id = Field.text (Field.get fields "question_id") "study.target.question_id" in
    Ok { ask_id; question_id }

  let of_json ~grants value =
    let* mode, _ = tag value ~key:"mode" ~label:"study" in
    let* mode = match Option.bind mode of_string with
      | None -> refuse "unknown study mode"
      | Some mode -> Ok mode in
    let field = match mode with Read _ -> "initial_window_hours" | Review () -> "targets" in
    let optional = match mode, value with
      | Read _, `Assoc fields when List.mem_assoc version_key fields -> [version_key]
      | (Read _ | Review ()), _ -> [] in
    let* fields = Field.exact value ("mode" :: "scopes" :: field :: optional) "study" in
    let* file_versions = Result.map_error (fun message -> `Log_error message) (file_versions fields) in
    let ids = List.map (fun (grant : Addon_records.Grant.t) -> grant.source_id) grants in
    let* raw = Field.exact (Field.get fields "scopes") ids "study.scopes" in
    let* scopes = Masc_result_list.map (fun (key, raw) ->
        let* digest = Field.text raw "study.scope" in
        match Digestif.SHA256.consistent_of_hex_opt digest with
        | Some hash when String.equal digest (Digestif.SHA256.to_hex hash) -> Ok (key, digest)
        | Some _ | None -> refuse "study.scope must be a canonical SHA-256 digest") raw in
    let* mode = match mode, Field.get fields field with
      | Read { format; _ }, `Null -> Ok (Read { format; initial_window_hours = None })
      | Read { format; _ }, hours ->
        let* hours = Field.count hours "study.initial_window_hours" in
        Ok (Read { format; initial_window_hours = Some hours })
      | Review (), `List targets ->
        let* targets = Masc_result_list.map target_of_json targets in
        Ok (Review targets)
      | Review (), (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) ->
        refuse "study.targets must be an array" in
    Ok { mode; scopes; file_versions }
end

module Response = struct
  type t = Chose of string list | Wrote of string | Skipped

  let to_json = function
    | Chose ids -> `Assoc [ "kind", `String "chose"; "choice_ids", Json_encode.string_list ids ]
    | Wrote text -> `Assoc [ "kind", `String "wrote"; "text", `String text ]
    | Skipped -> `Assoc [ "kind", `String "skipped" ]

  let of_json value =
    let* kind, named = tag value ~key:"kind" ~label:"response" in
    match kind with
    | Some "chose" ->
      let* fields = Field.exact value [ "kind"; "choice_ids" ] "response" in
      let* ids = Field.texts (Field.get fields "choice_ids") "response.choice_ids" in
      Ok (Chose ids)
    | Some "wrote" ->
      let* fields = Field.exact value [ "kind"; "text" ] "response" in
      (match Field.get fields "text" with
       | `String text -> Ok (Wrote text)
       | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
         refuse "response.text must be a string")
    | Some "skipped" -> let* () = only_kind value "response" in Ok Skipped
    | Some _ | None -> refuse (Printf.sprintf "response.kind %s is not chose, wrote or skipped" (Json.repr named))
end

module Answer = struct
  type t = { question_id : string; response : Response.t }

  let to_json answer =
    `Assoc [ "question_id", `String answer.question_id; "response", Response.to_json answer.response ]

  let of_json value =
    let* fields = Field.exact value [ "question_id"; "response" ] "answer" in
    let* question_id = Field.text (Field.get fields "question_id") "answer.question_id" in
    let* response = Response.of_json (Field.get fields "response") in
    Ok { question_id; response }
end

module Key = struct
  type t = Choices of string list | Rubric of string list

  let to_json = function
    | Choices ids -> `Assoc [ "kind", `String "choices"; "choice_ids", Json_encode.string_list ids ]
    | Rubric points -> `Assoc [ "kind", `String "rubric"; "points", Json_encode.string_list points ]

  let of_json value =
    let* kind, named = tag value ~key:"kind" ~label:"key" in
    match kind with
    | Some "choices" ->
      let* fields = Field.exact value [ "kind"; "choice_ids" ] "key" in
      let* ids = Field.texts (Field.get fields "choice_ids") "key.choice_ids" in
      (match ids with [] -> refuse "key.choice_ids must name a choice" | _ :: _ -> Ok (Choices ids))
    | Some "rubric" ->
      let* fields = Field.exact value [ "kind"; "points" ] "key" in
      let* points = Field.texts (Field.get fields "points") "key.points" in
      (match points with [] -> refuse "key.points must name a point" | _ :: _ -> Ok (Rubric points))
    | Some _ | None -> refuse (Printf.sprintf "key.kind %s is not choices or rubric" (Json.repr named))
end

module Judgment = struct
  type t = Correct | Incorrect | Void

  let name = function Correct -> "correct" | Incorrect -> "incorrect" | Void -> "void"
  let to_json judgment = `Assoc [ "kind", `String (name judgment) ]

  let of_json value =
    let* kind, named = tag value ~key:"kind" ~label:"judgment" in
    let read judgment = let* () = only_kind value "judgment" in Ok judgment in
    match kind with
    | Some "correct" -> read Correct
    | Some "incorrect" -> read Incorrect
    | Some "void" -> read Void
    | Some _ | None -> refuse (Printf.sprintf "judgment.kind %s is not correct, incorrect or void" (Json.repr named))
end

module Grade_failure = struct
  type t =
    | Invalid_output
    | Input_refused
    | Outcome_unknown
    | Not_allowed
    | Result_exceeds_frame
    | Request_exceeds_frame

  let all = [ Invalid_output; Input_refused; Outcome_unknown; Not_allowed; Result_exceeds_frame; Request_exceeds_frame ]

  let to_string = function
    | Invalid_output -> "invalid_output"
    | Input_refused -> "input_refused"
    | Outcome_unknown -> "outcome_unknown"
    | Not_allowed -> "not_allowed"
    | Result_exceeds_frame -> "result_exceeds_frame"
    | Request_exceeds_frame -> "request_exceeds_frame"

  let of_string text = List.find_opt (fun kind -> String.equal (to_string kind) text) all
end

module Failure = struct
  type t =
    | Not_allowed of { request_id : string; reason : string }
    | Author_invalid_output of { request_id : string }
    | Author_input_refused of { request_id : string; refusal : string }
    | Author_outcome_unknown of { request_id : string }
    | No_note_passed
    | No_question_passed
    | No_material
    | Result_exceeds_frame of { request_id : string }
    | Author_request_exceeds_frame of { request_id : string }
    | Ask_request_exceeds_frame of { request_id : string }

  let kind_name = function
    | Not_allowed _ -> "not_allowed"
    | Author_invalid_output _ -> "author_invalid_output"
    | Author_input_refused _ -> "author_input_refused"
    | Author_outcome_unknown _ -> "author_outcome_unknown"
    | No_note_passed -> "no_note_passed"
    | No_question_passed -> "no_question_passed"
    | No_material -> "no_material"
    | Result_exceeds_frame _ -> "result_exceeds_frame"
    | Author_request_exceeds_frame _ -> "author_request_exceeds_frame"
    | Ask_request_exceeds_frame _ -> "ask_request_exceeds_frame"

  let to_json failure =
    let kind = "kind", `String (kind_name failure) in
    match failure with
    | Not_allowed { request_id; reason } -> `Assoc [ kind; "request_id", `String request_id; "reason", `String reason ]
    | Author_input_refused { request_id; refusal } ->
      `Assoc [ kind; "request_id", `String request_id; "refusal", `String refusal ]
    | Author_invalid_output { request_id } | Author_outcome_unknown { request_id } | Result_exceeds_frame { request_id }
    | Author_request_exceeds_frame { request_id } | Ask_request_exceeds_frame { request_id } ->
      `Assoc [ kind; "request_id", `String request_id ]
    | No_note_passed | No_question_passed | No_material -> `Assoc [ kind ]

  let of_json value =
    let* kind, named = tag value ~key:"kind" ~label:"reason" in
    let with_request make =
      let* fields = Field.exact value [ "kind"; "request_id" ] "reason" in
      let* request_id = request_id fields "reason" in
      Ok (make request_id) in
    match kind with
    | Some "not_allowed" ->
      let* fields = Field.exact value [ "kind"; "request_id"; "reason" ] "reason" in
      let* request_id = request_id fields "reason" in
      let* reason = Field.text (Field.get fields "reason") "reason.reason" in
      Ok (Not_allowed { request_id; reason })
    | Some "author_invalid_output" -> with_request (fun request_id -> Author_invalid_output { request_id })
    | Some "author_input_refused" ->
      let* fields = Field.exact value [ "kind"; "request_id"; "refusal" ] "reason" in
      let* request_id = request_id fields "reason" in
      let* refusal = Field.text (Field.get fields "refusal") "reason.refusal" in
      Ok (Author_input_refused { request_id; refusal })
    | Some "author_outcome_unknown" -> with_request (fun request_id -> Author_outcome_unknown { request_id })
    | Some "no_note_passed" -> let* () = only_kind value "reason" in Ok No_note_passed
    | Some "no_question_passed" -> let* () = only_kind value "reason" in Ok No_question_passed
    | Some "no_material" -> let* () = only_kind value "reason" in Ok No_material
    | Some "result_exceeds_frame" -> with_request (fun request_id -> Result_exceeds_frame { request_id })
    | Some "author_request_exceeds_frame" ->
      with_request (fun request_id -> Author_request_exceeds_frame { request_id })
    | Some "ask_request_exceeds_frame" -> with_request (fun request_id -> Ask_request_exceeds_frame { request_id })
    | Some _ | None -> refuse (Printf.sprintf "reason.kind %s is not a session failure" (Json.repr named))
end

module History_scope = struct
  type t = Quiz_course_laws.scope = All | Open_debt_only

  let to_string = function All -> "all" | Open_debt_only -> "open_debt_only"
  let of_string = function "all" -> Some All | "open_debt_only" -> Some Open_debt_only | _ -> None
end

module Author_phase = struct
  type t = Prepare_notes | Write_questions

  let to_string = function Prepare_notes -> "prepare_notes" | Write_questions -> "write_questions"
  let of_string = function
    | "prepare_notes" -> Some Prepare_notes
    | "write_questions" -> Some Write_questions
    | _ -> None
end

module Exact_output = struct
  type t = Author | Grade

  let to_string = function Author -> "author" | Grade -> "grade"
  let of_string = function "author" -> Some Author | "grade" -> Some Grade | _ -> None
end
