type failed_steps = string Failure_progress_laws.items

let step_names = Failure_progress_laws.named

type progress =
  | First
  | Shrunk
  | Unread

type stop =
  | By_check of string
  | Not_shrinking of { previous : failed_steps; current : failed_steps }

type verdict =
  | Passed
  | Failed of { steps : failed_steps; progress : progress }
  | Stopped of stop

type t =
  | Judged of verdict
  | Not_judged of string
  | Timed_out of { limit_sec : int }

(* --- In words --- *)

(* Long enough for a check's own reason. The record has the whole text. *)
let reason_max_chars = 600

let reason_text text =
  String_util.compact_text ~max_len:reason_max_chars (String_util.sanitize_utf8 text)
;;

let steps_text steps = String.concat ", " (step_names steps)

(* --- As JSON --- *)

let object_fields = function
  | `Assoc fields -> Ok fields
  | _ -> Error "expected an object"
;;

(* The object holds these fields, each once, and nothing else. *)
let exactly names fields =
  let given = List.map fst fields in
  let missing = List.filter (fun name -> not (List.mem name given)) names in
  let unknown = List.filter (fun name -> not (List.mem name names)) given in
  match missing, unknown with
  | [], [] when List.compare_lengths given names = 0 -> Ok ()
  | name :: _, _ -> Error (Printf.sprintf "%S is missing" name)
  | [], name :: _ -> Error (Printf.sprintf "%S is not a field here" name)
  | [], [] -> Error "a field is given twice"
;;

let field name fields =
  Option.to_result (List.assoc_opt name fields)
    ~none:(Printf.sprintf "%S is missing" name)
;;

let string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ -> Error (Printf.sprintf "%S is not a string" name)
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let int_field name fields =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | Some _ -> Error (Printf.sprintf "%S is not an integer" name)
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let failed_steps_to_yojson failed =
  `List (List.map (fun step -> `String step) (step_names failed))
;;

let failed_steps_of_yojson = function
  | `List items ->
    let rec collect seen = function
      | [] ->
        (match List.rev seen with
         | [] -> Error "no failed step is named"
         | step :: rest -> Ok (Failure_progress_laws.Items (step, rest)))
      | `String step :: _ when List.mem step seen ->
        (* Not [%S]: it would write every byte of Korean text as [\ddd]. *)
        Error (Printf.sprintf "step %s is named twice" (Yojson.Safe.to_string (`String step)))
      | `String step :: rest -> collect (step :: seen) rest
      | _ :: _ -> Error "a failed step is not a string"
    in
    collect [] items
  | _ -> Error "the failed steps are not a list"
;;

let failed_steps_field name fields = Result.bind (field name fields) failed_steps_of_yojson

let progress_to_string = function
  | First -> "first"
  | Shrunk -> "shrunk"
  | Unread -> "unread"
;;

let progress_of_string = function
  | "first" -> Ok First
  | "shrunk" -> Ok Shrunk
  | "unread" -> Ok Unread
  | other -> Error (Printf.sprintf "unknown progress %S" other)
;;

let kind_field = "kind"

let stop_to_yojson = function
  | By_check text -> `Assoc [ kind_field, `String "check"; "text", `String text ]
  | Not_shrinking { previous; current } ->
    `Assoc
      [ kind_field, `String "not_shrinking"
      ; "previous", failed_steps_to_yojson previous
      ; "current", failed_steps_to_yojson current
      ]
;;

let stop_of_yojson json =
  let open Result.Syntax in
  let* fields = object_fields json in
  let* kind = string_field kind_field fields in
  match kind with
  | "check" ->
    let* () = exactly [ kind_field; "text" ] fields in
    let* text = string_field "text" fields in
    if String_util.is_blank text then Error "\"text\" is blank" else Ok (By_check text)
  | "not_shrinking" ->
    let* () = exactly [ kind_field; "previous"; "current" ] fields in
    let* previous = failed_steps_field "previous" fields in
    let* current = failed_steps_field "current" fields in
    Ok (Not_shrinking { previous; current })
  | other -> Error (Printf.sprintf "unknown reason to stop %S" other)
;;

let result_field = "result"

let verdict_to_yojson = function
  | Passed -> `Assoc [ result_field, `String "passed" ]
  | Failed { steps; progress } ->
    `Assoc
      [ result_field, `String "failed"
      ; "steps", failed_steps_to_yojson steps
      ; "progress", `String (progress_to_string progress)
      ]
  | Stopped stop ->
    `Assoc [ result_field, `String "stopped"; "reason", stop_to_yojson stop ]
;;

let verdict_of_yojson json =
  let open Result.Syntax in
  let* fields = object_fields json in
  let* result = string_field result_field fields in
  match result with
  | "passed" ->
    let* () = exactly [ result_field ] fields in
    Ok Passed
  | "failed" ->
    let* () = exactly [ result_field; "steps"; "progress" ] fields in
    let* steps = failed_steps_field "steps" fields in
    let* progress = Result.bind (string_field "progress" fields) progress_of_string in
    Ok (Failed { steps; progress })
  | "stopped" ->
    let* () = exactly [ result_field; "reason" ] fields in
    let* stop = Result.bind (field "reason" fields) stop_of_yojson in
    Ok (Stopped stop)
  | other -> Error (Printf.sprintf "unknown check verdict %S" other)
;;

(* --- As its event --- *)

module Event = struct
  type t =
    | Passed
    | Failed of { steps : failed_steps; progress : progress }
    | Stopped_by_check
    | Not_shrinking of { previous : failed_steps; current : failed_steps }
    | No_verdict
    | Timed_out of { limit_sec : int }

  let text = function
    | Passed -> "passed"
    | Failed { steps; progress = First } -> "failed at " ^ steps_text steps
    | Failed { steps; progress = Shrunk } ->
      Printf.sprintf "failed at %s, only some of the steps of its last recorded failure"
        (steps_text steps)
    | Failed { steps; progress = Unread } ->
      Printf.sprintf
        "failed at %s; the record of check runs did not read whole, so masc could not compare that with earlier failures"
        (steps_text steps)
    | Stopped_by_check -> "stopped, for a reason that fixing the work will not mend"
    | Not_shrinking { previous; current } ->
      Printf.sprintf
        "stopped, because the steps it fails at did not shrink: they were %s, and now they are %s"
        (steps_text previous) (steps_text current)
    | No_verdict -> "ended without a verdict"
    | Timed_out { limit_sec } ->
      Printf.sprintf "ended without a verdict: it ran past its limit of %d seconds" limit_sec
  ;;

  let to_yojson event =
    let kind name fields = `Assoc ((kind_field, `String name) :: fields) in
    match event with
    | Passed -> kind "passed" []
    | Failed { steps; progress } ->
      kind "failed"
        [ "steps", failed_steps_to_yojson steps
        ; "progress", `String (progress_to_string progress)
        ]
    | Stopped_by_check -> kind "stopped_by_check" []
    | Not_shrinking { previous; current } ->
      kind "not_shrinking"
        [ "previous", failed_steps_to_yojson previous
        ; "current", failed_steps_to_yojson current
        ]
    | No_verdict -> kind "no_verdict" []
    | Timed_out { limit_sec } -> kind "timed_out" [ "limit_sec", `Int limit_sec ]
  ;;

  let of_yojson json =
    let open Result.Syntax in
    let* fields = object_fields json in
    let* kind = string_field kind_field fields in
    let only names = exactly (kind_field :: names) fields in
    match kind with
    | "passed" ->
      let* () = only [] in
      Ok Passed
    | "failed" ->
      let* () = only [ "steps"; "progress" ] in
      let* steps = failed_steps_field "steps" fields in
      let* progress = Result.bind (string_field "progress" fields) progress_of_string in
      Ok (Failed { steps; progress })
    | "stopped_by_check" ->
      let* () = only [] in
      Ok Stopped_by_check
    | "not_shrinking" ->
      let* () = only [ "previous"; "current" ] in
      let* previous = failed_steps_field "previous" fields in
      let* current = failed_steps_field "current" fields in
      Ok (Not_shrinking { previous; current })
    | "no_verdict" ->
      let* () = only [] in
      Ok No_verdict
    | "timed_out" ->
      let* () = only [ "limit_sec" ] in
      let* limit_sec = int_field "limit_sec" fields in
      Ok (Timed_out { limit_sec })
    | other -> Error (Printf.sprintf "unknown check ending %S" other)
  ;;
end

let event : t -> Event.t = function
  | Judged Passed -> Passed
  | Judged (Failed { steps; progress }) -> Failed { steps; progress }
  | Judged (Stopped (By_check (_ : string))) -> Stopped_by_check
  | Judged (Stopped (Not_shrinking { previous; current })) ->
    Not_shrinking { previous; current }
  | Not_judged (_ : string) -> No_verdict
  | Timed_out { limit_sec } -> Timed_out { limit_sec }
;;

let words = function
  | Judged (Stopped (By_check reason)) | Not_judged reason -> Some (reason_text reason)
  | Judged (Passed | Failed _ | Stopped (Not_shrinking _)) | Timed_out _ -> None
;;

let text ending =
  let said = Event.text (event ending) in
  match words ending with
  | None -> said
  | Some words -> said ^ ": " ^ words
;;
