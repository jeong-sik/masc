open Result.Syntax

type t =
  | Exact_output of Lane_addon_exact.request
  | Read_records of { request_id : string; source_id : string; start : Lane_addon_records.start }
  | Read_file of { request_id : string; source_id : string; commit : string; path : string }
  | Read_result of { request_id : string; original_request_id : string; source_id : string option;
                     sha256 : string; offset : int }
  | Ask of { request_id : string; questions : Keeper_ask.question list; context : string option;
             study_notes : Shared_types.Study_notes.t list;
             keeper : Keeper_id.Keeper_name.t option }
  | Withdraw_ask of { request_id : string; ask_id : string; reason : string }
  | Web_search of Lane_addon_search_result.request
  | Storage of Lane_addon_storage.request

let request_id = function
  | Storage request -> Lane_addon_storage.request_id request
  | Exact_output request -> request.Lane_addon_exact.request_id
  | Read_records { request_id; _ } | Read_file { request_id; _ }
  | Read_result { request_id; _ } | Ask { request_id; _ }
  | Withdraw_ask { request_id; _ } | Web_search { request_id; _ } -> request_id

let to_json = function
  | Storage request -> Lane_addon_storage.request_to_json request
  | Exact_output request -> Lane_addon_exact.request_to_json request
  | Read_records {request_id; source_id; start} ->
      (* The two older shapes keep their exact JSON: it is the identity a
         retained oversized result was stored under. *)
      let position = match start with
        | Lane_addon_records.From_beginning -> ["after", `Null]
        | After cursor -> ["after", `String cursor]
        | Since at -> ["after", `Null; "since", `Float at] in
      `Assoc (["kind", `String "read_records"; "request_id", `String request_id;
        "source_id", `String source_id] @ position)
  | Read_file {request_id; source_id; commit; path} ->
      `Assoc ["kind", `String "read_file"; "request_id", `String request_id;
        "source_id", `String source_id; "commit", `String commit; "path", `String path]
  | Read_result {request_id; original_request_id; source_id; sha256; offset} ->
      `Assoc ["kind", `String "read_result"; "request_id", `String request_id;
        "original_request_id", `String original_request_id;
        "source_id", Option.fold ~none:`Null ~some:(fun s -> `String s) source_id;
        "sha256", `String sha256; "offset", `Int offset]
  | Ask {request_id; questions; context; study_notes; keeper} ->
      (* A question for nobody keeps the JSON it had before a question could
         name a Keeper: a result retained for it was stored under that. *)
      let asked_for = match keeper with
        | None -> []
        | Some keeper -> ["keeper", `String (Keeper_id.Keeper_name.to_string keeper)] in
      `Assoc (["kind", `String "ask"; "request_id", `String request_id;
        "questions", `List (List.map Keeper_ask.question_to_json questions);
        "context", Option.fold ~none:`Null ~some:(fun value -> `String value) context]
        @ Shared_types.Study_notes.fields study_notes @ asked_for)
  | Withdraw_ask {request_id; ask_id; reason} ->
      `Assoc ["kind", `String "withdraw_ask"; "request_id", `String request_id;
        "ask_id", `String ask_id; "reason", `String reason]
  | Web_search request -> Lane_addon_search_result.request_to_json request

let text fields key =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | Some _ | None -> Error (key ^ " requires a non-blank string")

let read_records fields =
  let* () = Json_decode_fields.object_members ~context:"read_records request"
    ~required:[ "kind"; "request_id"; "source_id" ] ~optional:[ "after"; "since" ] fields in
  let* request_id = text fields "request_id" in
  let* source_id = text fields "source_id" in
  let* after =
    match List.assoc_opt "after" fields with
    | None | Some `Null -> Ok None
    | Some (`String cursor) -> Ok (Some cursor)
    | Some _ -> Error "after must be a cursor string or null"
  in
  let* since =
    match List.assoc_opt "since" fields with
    | None | Some `Null -> Ok None
    | Some (`Int at) when at >= 0 -> Ok (Some (Float.of_int at))
    | Some (`Float at) when Float.is_finite at && at >= 0. -> Ok (Some at)
    | Some _ -> Error "since must be a Unix time from 0, or null"
  in
  let* start =
    match after, since with
    | None, None -> Ok Lane_addon_records.From_beginning
    | Some cursor, None -> Ok (Lane_addon_records.After cursor)
    | None, Some at -> Ok (Lane_addon_records.Since at)
    | Some _, Some _ -> Error "a read_records request names after or since, not both"
  in
  Ok (Read_records { request_id; source_id; start })

let read_file fields =
  let* () = Json_decode_fields.object_members ~context:"read_file request"
    ~required:[ "kind"; "request_id"; "source_id"; "commit"; "path" ] fields in
  let* request_id = text fields "request_id" in
  let* source_id = text fields "source_id" in
  let* commit = text fields "commit" in
  let* path = text fields "path" in
  Ok (Read_file { request_id; source_id; commit; path })

let read_result fields =
  let* () = Json_decode_fields.object_members ~context:"read_result request"
    ~required:[ "kind"; "request_id"; "original_request_id"; "source_id"; "sha256"; "offset" ] fields in
  let* request_id = text fields "request_id" in
  let* original_request_id = text fields "original_request_id" in
  let* source_id = match List.assoc_opt "source_id" fields with
    | Some `Null -> Ok None
    | Some (`String source) when String.trim source <> "" -> Ok (Some source)
    | Some _ | None -> Error "source_id must name the original source or be null for source-free requests" in
  let* sha256 = text fields "sha256" in
  let* () = if String_util.is_lowercase_sha256_hex sha256 then Ok ()
    else Error "sha256 requires the advertised lowercase SHA-256" in
  let* offset = match List.assoc_opt "offset" fields with
    | Some (`Int offset) when offset >= 0 -> Ok offset
    | Some _ | None -> Error "offset must be a nonnegative integer" in
  Ok (Read_result {request_id; original_request_id; source_id; sha256; offset})

let ask fields =
  let* () = Json_decode_fields.object_members ~context:"ask request"
    ~required:[ "kind"; "request_id"; "questions" ] ~optional:[ "context"; "study_notes"; "keeper" ] fields in
  let* request_id = text fields "request_id" in
  let* questions = Lane_addon_asks.questions_of_json (List.assoc "questions" fields) in
  let question_ids = List.map (fun (q : Keeper_ask.question) -> q.question_id) questions in
  let* study_notes = Shared_types.Study_notes.read ~question_ids (`Assoc fields) in
  let* context =
    match List.assoc_opt "context" fields with
    | None | Some `Null -> Ok None
    | Some (`String context) -> Ok (Some context)
    | Some _ -> Error "context must be a string or null"
  in
  let* keeper =
    match List.assoc_opt "keeper" fields with
    | None | Some `Null -> Ok None
    | Some (`String name) -> Result.map Option.some (Keeper_id.Keeper_name.of_string name)
    | Some _ -> Error "keeper must be a Keeper's name or null"
  in
  Ok (Ask { request_id; questions; context; study_notes; keeper })

let withdraw_ask fields =
  let* () = Json_decode_fields.object_members ~context:"withdraw_ask request"
    ~required:[ "kind"; "request_id"; "ask_id"; "reason" ] fields in
  let* request_id = text fields "request_id" in
  let* ask_id = text fields "ask_id" in
  let* reason = text fields "reason" in
  Ok (Withdraw_ask { request_id; ask_id; reason })

let request_of_json = function
  | `Assoc fields as json ->
    (match List.assoc_opt "kind" fields with
     | Some (`String "exact_output") ->
       Lane_addon_exact.request_of_json json |> Result.map (fun request -> Exact_output request)
     | Some (`String "read_records") -> read_records fields
     | Some (`String "read_file") -> read_file fields
     | Some (`String "read_result") -> read_result fields
     | Some (`String "ask") -> ask fields
     | Some (`String "withdraw_ask") -> withdraw_ask fields
     | Some (`String ("storage_list" | "storage_files" | "storage_read" | "storage_add")) ->
       Lane_addon_storage.request_of_json json |> Result.map (fun request -> Storage request)
     | Some (`String "web_search") ->
       Lane_addon_search_result.request_of_json json
       |> Result.map (fun request -> Web_search request)
     | Some (`String kind) -> Error ("this host has no request kind " ^ kind)
     | Some _ | None -> Error "a host request requires a string kind")
  | _ -> Error "a host request must be an object"

let requests_of_json = function
  | `Assoc [ "requests", `List values ] ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | value :: rest ->
        let* request = request_of_json value in
        loop (request :: acc) rest
    in
    loop [] values
  | _ -> Error "a host request listing must be exactly {\"requests\": [...]}"

let listing_of_json json =
  let* requests = requests_of_json json in
  let ids = List.map request_id requests in
  if List.length (List.sort_uniq String.compare ids) <> List.length ids
  then Error "a listing names the same request id twice"
  else Ok requests

let page_of_json ~after json =
  let* requests = requests_of_json json in
  (* Each id rises above the one before it and the first above the cursor.
     The next page is read after this page's last id, so no page of one
     listing repeats a request of another. *)
  let rec rising below = function
    | [] -> Ok requests
    | request :: rest ->
      let id = request_id request in
      (match below with
       | Some below when String.compare below id >= 0 ->
         Error (Printf.sprintf "request id %S does not rise above %S" id below)
       | Some _ | None -> rising (Some id) rest)
  in
  rising after requests

type first_page = { requests : t list; preparing : bool }

let first_page_of_json json =
  let* preparing, page = match json with
    | `Assoc fields ->
        (match List.assoc_opt "preparing" fields with
         | None -> Ok (false, json)
         | Some (`Bool flag) -> Ok (flag, `Assoc (List.remove_assoc "preparing" fields))
         | Some _ -> Error "preparing must be a boolean on the first host request page")
    | _ -> Ok (false, json) in
  let+ requests = page_of_json ~after:None page in
  { requests; preparing }

let listing_arguments ~after = match after with
  | None -> `Assoc []
  | Some id -> `Assoc [ "after", `String id ]

let result_arguments ~request_id ~result = `Assoc [ "request_id", `String request_id; "result", result ]

let accepted_of_json = function
  | `Assoc [ "accepted", `Bool accepted ] -> Ok accepted
  | _ -> Error "lane_host_result must answer exactly {\"accepted\": bool}"
