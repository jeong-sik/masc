open Result.Syntax

type asked_for =
  { keeper : Keeper_id.Keeper_name.t
  ; called : bool
  }

let not_called =
  "this server had not seen the Keeper call a tool of this installation when the question was asked"

type ask =
  { ask_id : string
  ; declaration_id : string
  ; title : string
  ; questions : Keeper_ask.question list
  ; context : string option
  ; study_notes : Shared_types.Study_notes.t list
  ; asked_for : asked_for option
  ; visibility : Lane_addon_visibility.visibility
  ; asked_at : float
  }

let ask ~ask_id ~declaration_id ~title ~questions ?context ?(study_notes = []) ?asked_for
    ?(visibility = Lane_addon_visibility.Operator_only) ~asked_at () =
  let ids = List.map (fun (question : Keeper_ask.question) -> question.question_id) questions in
  if String_util.is_blank ask_id then Error "an installation question requires a non-blank request id"
  else if String_util.is_blank declaration_id then Error "an installation question requires its declaration id"
  else if String_util.is_blank title then Error "an installation question requires the package title"
  else if questions = [] then Error "an installation question requires at least one question"
  else if List.length (List.sort_uniq String.compare ids) <> List.length ids
  then Error "an installation question names a question id twice"
  else if study_notes <> [] && (visibility <> Lane_addon_visibility.Operator_only || Option.is_some asked_for)
  then Error "study notes are for an operator-only installation asking for itself"
  else
    let* () = Shared_types.Study_notes.validate ~question_ids:ids study_notes in
    Ok { ask_id; declaration_id; title; questions; context; study_notes; asked_for; visibility; asked_at }

let questions_of_json = function
  | `List (_ :: _ as values) ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | value :: rest ->
        let* question = Keeper_ask.question_of_json value in
        loop (question :: acc) rest
    in
    loop [] values
  | _ -> Error "questions requires a non-empty array"

type event = ask Keeper_ask.lifecycle_event
type row = string * (ask * Keeper_ask.resolution)

let field key fields = List.assoc_opt key fields

let text key fields =
  match field key fields with Some (`String value) -> Ok value | _ -> Error (key ^ " requires a string")

let number key fields =
  match field key fields with
  | Some (`Float value) -> Ok value
  | Some (`Int value) -> Ok (float_of_int value)
  | _ -> Error (key ^ " requires a number")

let list key decode fields =
  match field key fields with
  | Some (`List values) ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | value :: rest ->
        let* item = decode value in
        loop (item :: acc) rest
    in
    loop [] values
  | _ -> Error (key ^ " requires an array")

let event_to_json : event -> Yojson.Safe.t = function
  | Keeper_ask.Asked a ->
    let asked_for =
      match a.asked_for with
      | None -> []
      | Some { keeper; called } ->
        [ "keeper", `Assoc [ "name", `String (Keeper_id.Keeper_name.to_string keeper); "called", `Bool called ] ]
    in
    `Assoc
      ([ "kind", `String "asked"; "ask_id", `String a.ask_id; "declaration_id", `String a.declaration_id
       ; "title", `String a.title; "questions", `List (List.map Keeper_ask.question_to_json a.questions)
       ; "context", (match a.context with None -> `Null | Some context -> `String context)
       ; "visibility", Lane_addon_visibility.visibility_to_json a.visibility
       ; "asked_at", `Float a.asked_at ]
       @ Shared_types.Study_notes.fields a.study_notes @ asked_for)
  | Keeper_ask.Answered { ask_id; answers; responder; answered_at } ->
    `Assoc
      [ "kind", `String "answered"; "ask_id", `String ask_id
      ; "answers", `List (List.map Keeper_ask.answer_to_json answers)
      ; "responder", Keeper_ask.responder_to_json responder; "answered_at", `Float answered_at ]
  | Keeper_ask.Withdrawn { ask_id; reason; withdrawn_at } ->
    `Assoc
      [ "kind", `String "withdrawn"; "ask_id", `String ask_id; "reason", `String reason
      ; "withdrawn_at", `Float withdrawn_at ]

let asked_for_of_json = function
  | `Assoc fields ->
    let* () =
      Json_decode_fields.object_members ~context:"installation question event keeper"
        ~required:[ "name"; "called" ] fields
    in
    let* name = text "name" fields in
    let* keeper = Keeper_id.Keeper_name.of_string name in
    (match field "called" fields with
     | Some (`Bool called) -> Ok { keeper; called }
     | _ -> Error "called requires a boolean")
  | _ -> Error "keeper requires an object"

let event_of_json : Yojson.Safe.t -> (event, string) result = function
  | `Assoc fields ->
    let* kind = text "kind" fields in
    let exact ?optional required =
      Json_decode_fields.object_members ~context:"installation question event" ~required ?optional fields
    in
    (match kind with
     | "asked" ->
       let* () =
         exact [ "kind"; "ask_id"; "declaration_id"; "title"; "questions"; "context"; "asked_at" ]
           ~optional:[ "keeper"; "visibility"; "study_notes" ]
       in
       let* ask_id = text "ask_id" fields in
       let* declaration_id = text "declaration_id" fields in
       let* title = text "title" fields in
       let* questions = list "questions" Keeper_ask.question_of_json fields in
       let question_ids = List.map (fun (q : Keeper_ask.question) -> q.question_id) questions in
       let* study_notes = Shared_types.Study_notes.read ~question_ids (`Assoc fields) in
       let* context =
         match field "context" fields with
         | Some `Null -> Ok None
         | Some (`String context) -> Ok (Some context)
         | _ -> Error "context requires a string or null"
       in
       let* asked_for =
         match field "keeper" fields with
         | None -> Ok None
         | Some json -> Result.map Option.some (asked_for_of_json json)
       in
       let* asked_at = number "asked_at" fields in
       let* visibility =
         match field "visibility" fields with
         | None -> Ok Lane_addon_visibility.Operator_only
         | Some _ -> Lane_addon_visibility.visibility_of_fields fields
       in
       let* a = ask ~ask_id ~declaration_id ~title ~questions ?context ~study_notes ?asked_for ~visibility ~asked_at () in
       Ok (Keeper_ask.Asked a)
     | "answered" ->
       let* () = exact [ "kind"; "ask_id"; "answers"; "responder"; "answered_at" ] in
       let* ask_id = text "ask_id" fields in
       let* answers = list "answers" Keeper_ask.answer_of_json fields in
       let* responder =
         match field "responder" fields with
         | Some json -> Keeper_ask.responder_of_json json
         | None -> Error "responder requires an object"
       in
       let* answered_at = number "answered_at" fields in
       Ok (Keeper_ask.Answered { ask_id; answers; responder; answered_at })
     | "withdrawn" ->
       let* () = exact [ "kind"; "ask_id"; "reason"; "withdrawn_at" ] in
       let* ask_id = text "ask_id" fields in
       let* reason = text "reason" fields in
       let* withdrawn_at = number "withdrawn_at" fields in
       Ok (Keeper_ask.Withdrawn { ask_id; reason; withdrawn_at })
     | other -> Error ("an installation question event has no kind " ^ other))
  | _ -> Error "an installation question event must be an object"

let dirname = "asks"
let directory store = Filename.concat (Lane_addon_store.root store) dirname
let log_path store ~declaration_id =
  Filename.concat (directory store) (Agent_core_sha256.hex declaration_id ^ ".jsonl")

(* As the Keeper question log: only newline-complete lines count, and only the
   last of them may be cut short by a crash. *)
let decode content =
  let complete = match List.rev (String.split_on_char '\n' content) with [] -> [] | _tail :: lines -> List.rev lines in
  let lines = List.filter (fun line -> not (String_util.is_blank line)) complete in
  let count = List.length lines in
  let rec go index acc = function
    | [] -> Ok (List.rev acc)
    | line :: rest ->
      let decoded =
        match Yojson.Safe.from_string line with
        | exception Yojson.Json_error detail -> Error detail
        | json -> event_of_json json
      in
      (match decoded with
       | Ok event -> go (index + 1) (event :: acc) rest
       | Error _ when index = count -> Ok (List.rev acc)
       | Error detail -> Error (Printf.sprintf "installation question log line %d: %s" index detail))
  in
  go 1 [] lines

let load_path store path =
  match
    Fs_compat.load_owned_regular_file_with_snapshot_locked ~owner_uid:(Unix.getuid ())
      ~ownership_root:(Lane_addon_store.root store) path
  with
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> Ok []
  | Ok (Some { content; _ }) -> decode content

let checked_rows ~declaration_id events =
  (* A log holds one declaration's questions; another's would be misfiled. *)
  match
    List.find_opt
      (function
        | Keeper_ask.Asked (a : ask) -> not (String.equal a.declaration_id declaration_id)
        | Keeper_ask.Answered _ | Keeper_ask.Withdrawn _ -> false)
      events
  with
  | Some _ -> Error "an installation question log holds another declaration's question"
  | None -> Ok (Keeper_ask.fold_lifecycle ~ask_id:(fun (a : ask) -> a.ask_id) events)

let rows store ~declaration_id =
  let* events = load_path store (log_path store ~declaration_id) in
  checked_rows ~declaration_id events

let all_rows store =
  let dir = directory store in
  let* entries =
    try Ok (Array.to_list (Sys.readdir dir)) with
    | Sys_error _ when not (Sys.file_exists dir) -> Ok []
    | Sys_error detail -> Error detail
  in
  let* groups =
    entries
    |> List.filter (fun name -> Filename.check_suffix name ".jsonl")
    |> List.fold_left
         (fun acc name ->
            let* acc = acc in
            let path = Filename.concat dir name in
            let* events = load_path store path in
            match
              List.find_map
                (function
                  | Keeper_ask.Asked (a : ask) -> Some a.declaration_id
                  | Keeper_ask.Answered _ | Keeper_ask.Withdrawn _ -> None)
                events
            with
            | Some declaration_id ->
              if String.equal path (log_path store ~declaration_id) then
                let* rows = checked_rows ~declaration_id events in
                Ok ((declaration_id, rows) :: acc)
              else Error "installation question log is filed under a different declaration id"
            | None -> Ok acc)
         (Ok [])
  in
  Ok (List.sort (fun (a, _) (b, _) -> String.compare a b) groups)

let append_durable store ~declaration_id event =
  let path = log_path store ~declaration_id in
  try
    Fs_compat.mkdir_p (directory store);
    match Fs_compat.append_private_jsonl_durable_locked_result path (Yojson.Safe.to_string (event_to_json event) ^ "\n") with
    | Fs_compat.Private_file_succeeded () -> Ok ()
    | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = (); cleanup_failure } ->
      Log.Misc.warn "installation question append committed; descriptor cleanup failed: %s"
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      Ok ()
    | Fs_compat.Private_file_failed error -> Error (Fs_compat.private_jsonl_append_error_to_string error)
    | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      Error
        (Fs_compat.private_jsonl_append_error_to_string error ^ "; "
         ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | (Unix.Unix_error _ | Sys_error _ | Failure _) as exn -> Error (Printexc.to_string exn)

let append store ~declaration_id event =
  let appended = append_durable store ~declaration_id event in
  (match appended with
   | Ok () -> Lane_addon_ask_broadcast.asks_changed ~declaration_id
   | Error _ -> ());
  appended

let find rows ask_id = List.find_map (fun (id, row) -> if String.equal id ask_id then Some row else None) rows

type record_outcome = Recorded | Already_recorded | Id_reused

let same_keeper left right =
  Option.equal
    (fun left right -> Keeper_id.Keeper_name.equal left.keeper right.keeper)
    left right

let record store (a : ask) =
  (* The title comes from the package manifest, which an update may change
     while the question is open. Whether the Keeper had called is what the
     host saw, not a part of the request: a package that lists its request
     again asks the same question. *)
  let classify_existing recorded =
    (* A replay can deliver a previously recorded answer. Its audience
       must stay inside the one that first asked the question. *)
    if Lane_addon_visibility.visibility_covers a.visibility recorded.visibility
       && recorded.questions = a.questions && recorded.context = a.context && recorded.study_notes = a.study_notes
       && same_keeper recorded.asked_for a.asked_for
    then Already_recorded
    else Id_reused
  in
  let* current = rows store ~declaration_id:a.declaration_id in
  match find current a.ask_id with
  | Some (recorded, _) -> Ok (classify_existing recorded)
  | None ->
    let* () = append store ~declaration_id:a.declaration_id (Keeper_ask.Asked a) in
    (* Another writer may have recorded this ask_id between the read and the
       append; re-read the log so the first committed ask decides the outcome. *)
    let* after = rows store ~declaration_id:a.declaration_id in
    (match find after a.ask_id with
     | Some (recorded, _) when recorded = a -> Ok Recorded
     | Some (recorded, _) -> Ok (classify_existing recorded)
     | None -> Error "the committed installation question has no recorded row")

type answer_failure =
  | Ask_not_found
  | Already_answered of { answered_at : float }
  | Already_withdrawn of { withdrawn_at : float }
  | Rejected of Keeper_ask.invalid_answer list
  | Store_failed of string

let answer_failure_to_string = function
  | Ask_not_found -> "no such installation question"
  | Already_answered { answered_at } -> Printf.sprintf "already answered at %.3f" answered_at
  | Already_withdrawn { withdrawn_at } -> Printf.sprintf "withdrawn by the package at %.3f" withdrawn_at
  | Rejected errors -> String.concat "; " (List.map Keeper_ask.invalid_answer_to_string errors)
  | Store_failed detail -> detail

let answer store ~declaration_id ~ask_id ~submissions ~responder ~now =
  let* before = rows store ~declaration_id |> Result.map_error (fun detail -> Store_failed detail) in
  match find before ask_id with
  | None -> Error Ask_not_found
  | Some (_, Keeper_ask.Answered_by { answered_at; _ }) -> Error (Already_answered { answered_at })
  | Some (_, Keeper_ask.Withdrawn_because { withdrawn_at; _ }) -> Error (Already_withdrawn { withdrawn_at })
  | Some (asked, Keeper_ask.Open) ->
    let* answers =
      Keeper_ask.parse_question_answers ~questions:asked.questions ~submissions
      |> Result.map_error (fun errors -> Rejected errors)
    in
    let* () =
      append store ~declaration_id (Keeper_ask.Answered { ask_id; answers; responder; answered_at = now })
      |> Result.map_error (fun detail -> Store_failed detail)
    in
    (* Another surface may have answered between the read and the append; the
       log's first terminal event is the answer. *)
    let* after = rows store ~declaration_id |> Result.map_error (fun detail -> Store_failed detail) in
    (match find after ask_id with
     | Some (_, Keeper_ask.Answered_by canonical) when canonical.answered_at = now && canonical.answers = answers ->
       Ok (asked, answers)
     | Some (_, Keeper_ask.Answered_by { answered_at; _ }) -> Error (Already_answered { answered_at })
     | Some (_, Keeper_ask.Withdrawn_because { withdrawn_at; _ }) -> Error (Already_withdrawn { withdrawn_at })
     | Some (_, Keeper_ask.Open) | None -> Error (Store_failed "the committed answer has no answered row"))

type withdraw_outcome = Withdrawn | Was_answered | Was_withdrawn | Not_asked

let withdraw store ~declaration_id ~ask_id ~reason ~now =
  let* current = rows store ~declaration_id in
  match find current ask_id with
  | None -> Ok Not_asked
  | Some (_, Keeper_ask.Answered_by _) -> Ok Was_answered
  | Some (_, Keeper_ask.Withdrawn_because _) -> Ok Was_withdrawn
  | Some (_, Keeper_ask.Open) ->
    let* () = append store ~declaration_id (Keeper_ask.Withdrawn { ask_id; reason; withdrawn_at = now }) in
    (* Another surface may have answered or withdrawn between the read and the
       append; the log's first terminal event decides the outcome. *)
    let* after = rows store ~declaration_id in
    (match find after ask_id with
     | Some (_, Keeper_ask.Withdrawn_because canonical)
       when String.equal canonical.reason reason && canonical.withdrawn_at = now ->
       Ok Withdrawn
     | Some (_, Keeper_ask.Withdrawn_because _) -> Ok Was_withdrawn
     | Some (_, Keeper_ask.Answered_by _) -> Ok Was_answered
     | Some (_, Keeper_ask.Open) | None -> Error "the committed withdrawal has no withdrawn row")
