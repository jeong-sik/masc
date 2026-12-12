open Result.Syntax
module Sql = Keeper_sqlite_observation_io
module Scopes = Map.Make (String)

type owner = Installation | Keeper of { name : string; principal : string }
type channel = Discord | Slack | Telegram | Imessage
type outcome = Confirmed | Not_sent | Unconfirmed
type interaction = Message | Ambient | Reply of outcome | Post of outcome
type webhook = Received | Acknowledged of int | Not_dispatched | Unknown of int option
type event =
  | Chat of { channel : channel; room : string option; interaction : interaction }
  | Webhook of { installation : string; binding : string; delivery : webhook }

type error = Invalid_cursor | Unavailable

let keeper name =
  match Lane_webhook_grant.keeper_subject name with
  | Ok principal -> Some (Keeper { name; principal })
  | Error _ -> None

let digest values =
  let bytes = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) values)) in
  Agent_core_sha256.(to_hex (digest_string bytes))

let scope = function
  | Installation -> "installation"
  | Keeper { name; principal } -> digest [name; principal]

let service = function
  | Discord -> "discord" | Slack -> "slack" | Telegram -> "telegram" | Imessage -> "imessage"

let status = function
  | Confirmed -> "confirmed" | Not_sent -> "not_sent" | Unconfirmed -> "unconfirmed"

let fields = function
  | Chat { channel; room; interaction } ->
      let kind, state = match interaction with
        | Message -> "message", "received" | Ambient -> "ambient", "received"
        | Reply result -> "reply", status result | Post result -> "post", status result in
      service channel, kind, state, room, None, None
  | Webhook { installation; binding; delivery } ->
      let kind, state, http = match delivery with
        | Received -> "webhook_in", "received", None
        | Acknowledged code -> "webhook_out", "confirmed", Some code
        | Not_dispatched -> "webhook_out", "not_sent", None
        | Unknown code -> "webhook_out", "unconfirmed", code in
      "webhook", kind, state, Some binding, Some installation, http

(* No body, URL, headers, user handle, request id or diagnostic text. *)
let schema = {|
  CREATE TABLE IF NOT EXISTS activity (
    id TEXT PRIMARY KEY, scope TEXT NOT NULL, at REAL NOT NULL CHECK(at>0),
    service TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL,
    label TEXT, installation TEXT, http INTEGER,
    CHECK (service IN ('slack','discord','telegram','imessage','webhook')),
    CHECK (CASE WHEN service='webhook'
      THEN kind IN ('webhook_in','webhook_out') AND installation IS NOT NULL AND label IS NOT NULL
      ELSE kind IN ('message','ambient','reply','post') AND installation IS NULL AND http IS NULL END),
    CHECK (CASE WHEN kind IN ('message','ambient','webhook_in')
      THEN state='received' ELSE state IN ('confirmed','not_sent','unconfirmed') END),
    CHECK (CASE WHEN kind='webhook_out' AND state='confirmed'
      THEN http IS NOT NULL AND http BETWEEN 200 AND 299
      WHEN kind='webhook_out' AND state='unconfirmed'
      THEN http IS NULL OR (http BETWEEN 100 AND 599 AND http NOT BETWEEN 200 AND 299)
      ELSE http IS NULL END)
  ) STRICT;
  CREATE INDEX IF NOT EXISTS by_time ON activity(at DESC, id DESC);
  CREATE INDEX IF NOT EXISTS by_scope ON activity(scope, at DESC, id DESC);
|}

let storage_failure ~operation ~detail =
  Log.Keeper.warn "external activity %s: %s" operation detail;
  Unavailable

let cleanup ~operation ~detail = ignore (storage_failure ~operation ~detail : error)
let exec db = Sql.exec ~error:storage_failure db
let statement db = Sql.statement ~error:storage_failure ~on_cleanup:cleanup db
let bind db = Sql.bind ~error:storage_failure db
let text s = Sqlite3.Data.TEXT s
let optional f = function None -> Sqlite3.Data.NULL | Some v -> f v

let private_file path =
  match Unix.lstat path with
  | st when st.st_kind = Unix.S_REG && st.st_nlink = 1
            && st.st_uid = Unix.geteuid () && st.st_perm land 0o077 = 0 -> Ok true
  | _ -> Error Unavailable
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false

let with_store ~base_path ~write ~missing f =
  let path = Filename.concat (Common.masc_dir_from_base_path ~base_path) "external-activity.sqlite3" in
  let prepare () =
    (if write then
       match Unix.openfile path [Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC] 0o600 with
       | fd -> Unix.close fd
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let* present = private_file path in
    if present then Ok () else Error Unavailable in
  try
    Eio_guard.run_in_systhread ~label:"external-activity" (fun () ->
      let* exists = private_file path in
      if not (write || exists) then missing
      else
        Sql.with_database ~label:"external-activity-io" ~before_open:prepare
          ~open_writer:(fun file -> Sqlite3.db_open ~mode:`NO_CREATE file)
          ~error:storage_failure ~on_cleanup:cleanup ~close:Sqlite3.db_close
          ~journal:Sqlite_file.Delete ~create:write ~path (fun db ->
            let* () =
              if not write then Ok ()
              else
                let* () = Sqlite_file.configure_lock_wait db |> Result.map_error (fun _ -> Unavailable) in
                let* () = Sqlite_file.set_journal db Delete |> Result.map_error (fun _ -> Unavailable) in
                exec db ~operation:"initialize" schema in
            f db))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error _ | Sys_error _ | Sqlite3.Error _ | Sqlite3.SqliteError _
  | Sqlite3.DataTypeError _ | Sqlite3.InternalError _ -> Error Unavailable

let write_row ~base_path ~owner ~key ~at event =
  let service, kind, state, label, installation, http = fields event in
  let visibility = scope owner in
  let id = digest [visibility; service; kind; key] in
  let valid_scope = match owner, event with
    | Installation, Chat _ -> false
    | Installation, Webhook _ -> true
    | Keeper { name; principal }, (Chat _ | Webhook _) -> name <> "" && principal <> "" in
  if not valid_scope || key = "" || not (Float.is_finite at) then Error Unavailable
  else
    with_store ~base_path ~write:true ~missing:(Error Unavailable) (fun db ->
      let operation = "record" in
      statement db ~operation
        {|INSERT INTO activity(id,scope,at,service,kind,state,label,installation,http)
          VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING|} (fun st ->
        let* () = bind db st [text id; text visibility; Sqlite3.Data.FLOAT at;
          text service; text kind; text state; optional text label; optional text installation;
          optional (fun n -> Sqlite3.Data.INT (Int64.of_int n)) http] in
        Sql.done_ ~error:storage_failure db st ~operation))

let observe ~base_path ~owner ~key ~at event =
  let warn () = Log.Keeper.warn "external activity observation unavailable" in
  match write_row ~base_path ~owner ~key ~at event with
  | Ok () -> ()
  | Error (Unavailable | Invalid_cursor) -> warn ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> warn ()

(* Bound the response to a page. Only authorized rows consume the window.
   The id breaks ties when events share the same provider timestamp. *)
let page_size = 100
let response entries next =
  `Assoc ["schema", `String "masc.external_activity.v1"; "entries", `List entries;
          "next", (match next with None -> `Null | Some id -> `String id)]

let row_json scopes st =
  let col = Sqlite3.column_text st in
  let optional_string i = match Sqlite3.column st i with
    | Sqlite3.Data.TEXT value -> `String value
    | NULL -> `Null
    | NONE | INT _ | FLOAT _ | BLOB _ -> raise (Sqlite3.Error "invalid activity label") in
  let http = match Sqlite3.column st 8 with
    | Sqlite3.Data.INT code -> `Int (Int64.to_int code)
    | NULL -> `Null
    | NONE | FLOAT _ | TEXT _ | BLOB _ -> raise (Sqlite3.Error "invalid activity status") in
  let at = Sqlite3.column_double st 2 in
  let* owner = Scopes.find_opt (col 1) scopes |> Option.to_result ~none:Unavailable in
  if not (Float.is_finite at) || at <= 0. then Error Unavailable
  else
    let keeper = match owner with Installation -> `Null | Keeper { name; _ } -> `String name in
    Ok (`Assoc ["id", `String (col 0); "keeper", keeper; "ts", `Float at;
      "service", `String (col 3); "kind", `String (col 4); "state", `String (col 5);
      "label", optional_string 6; "installation", optional_string 7; "http_status", http])

let cursor db scopes = function
  | None -> Ok ("", [])
  | Some id ->
      statement db ~operation:"resolve cursor" "SELECT scope,at FROM activity WHERE id=?" (fun st ->
        let* () = bind db st [text id] in
        match Sql.step st with
        | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation:"cursor" rc)
        | Done -> Error Invalid_cursor
        | Row ->
            if not (Scopes.mem (Sqlite3.column_text st 0) scopes) then Error Invalid_cursor
            else Ok (" AND (at,id)<(?,?)", [Sqlite3.column st 1; text id]))

let page ~base_path ~readers ~before =
  let scopes = List.fold_left (fun m owner -> Scopes.add (scope owner) owner m) Scopes.empty readers in
  let empty = match before with None -> Ok (response [] None) | Some _ -> Error Invalid_cursor in
  if Scopes.is_empty scopes then empty
  else
    with_store ~base_path ~write:false ~missing:empty (fun db ->
      let* more, cursor_params = cursor db scopes before in
      let params = Scopes.bindings scopes |> List.map (fun (key, _) -> text key) in
      let slots = String.concat "," (List.map (fun _ -> "?") params) in
      (* Keep a fleet read in time order. Sorting each scope's entire history
         before applying LIMIT grows with the age of the workspace. *)
      let index = if Scopes.cardinal scopes = 1 then "by_scope" else "by_time" in
      let query = "SELECT id,scope,at,service,kind,state,label,installation,http FROM activity \
        INDEXED BY " ^ index ^ " WHERE scope IN (" ^ slots ^ ")" ^ more ^
        " ORDER BY at DESC,id DESC LIMIT ?" in
      let operation = "page" in
      statement db ~operation query (fun st ->
        let* () = bind db st (params @ cursor_params @ [Sqlite3.Data.INT (Int64.of_int (page_size + 1))]) in
        let rec collect left last rows =
          match Sql.step st with
          | Failed rc -> Error (Sql.failure ~error:storage_failure db ~operation rc)
          | Done -> Ok (response (List.rev rows) None)
          | Row when left = 0 -> Ok (response (List.rev rows) last)
          | Row ->
              let* row = row_json scopes st in
              collect (left - 1) (Some (Sqlite3.column_text st 0)) (row :: rows) in
        collect page_size None []))
