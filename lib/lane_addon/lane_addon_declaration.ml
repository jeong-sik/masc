type document = {
  file_name : string; source_path : string; source_text : string;
  source_revision : Agent_core_sha256.t; desired_revision : string option;
  enabled : bool option; run_id : string option; binding : Yojson.Safe.t option;
  storage_private : bool; messages : string list;
  installation_id : string option;
  webhooks : Lane_webhook_config.t list option;
}
type error_code = Invalid_request | Not_found | Revision_conflict | Invalid_declaration | Io_error
type error = { code : error_code; message : string; current : document option }
type change =
  | Create of { source_text : string }
  | Save of { source_text : string; expected_source_revision : Agent_core_sha256.t }
  | Remove of { expected_source_revision : Agent_core_sha256.t }
type write_request = { file_name : string; change : change }
type write_state = Created | Saved | Unchanged | Removed
type durability = Durable | Unconfirmed of string
type receipt = { document : document; state : write_state; durability : durability }
open Result.Syntax
let reject ?current code message = Error {code;message;current}
let code = function Invalid_request -> "invalid_request" | Not_found -> "not_found"
  | Revision_conflict -> "revision_conflict" | Invalid_declaration -> "invalid_declaration" | Io_error -> "io_error"
let webhook_port (hook : Lane_webhook_config.t) =
  let direction, port = match hook.direction with
    | Inbound {output_id} -> "inbound", output_id
    | Outbound {action_id; destination = _} -> "outbound", action_id in
  `Assoc ["id",`String hook.id; "direction",`String direction; "port",`String port]

let document_to_json (d : document) = `Assoc ["file_name",`String d.file_name;
  "source_path",`String d.source_path; "source_text",`String d.source_text;
  "source_revision",`String (Agent_core_sha256.to_hex d.source_revision); "desired_revision",Json_encode.string_opt d.desired_revision;
  "enabled",(match d.enabled with None -> `Null | Some flag -> `Bool flag);
  "run_id",Json_encode.string_opt d.run_id; "binding",Option.value d.binding ~default:`Null;
  "installation_id",Json_encode.string_opt d.installation_id;
  "webhook_ports",(match d.webhooks with None -> `Null | Some ports -> `List (List.map webhook_port ports));
  "validation",`Assoc ["valid",`Bool (d.messages=[]);
    "messages",`List (List.map (fun text -> `String text) d.messages)]]
let error_to_json error = `Assoc ["error",`String error.message;"code",`String (code error.code);
  "current",(match error.current with None -> `Null | Some d -> document_to_json d)]
let state_name = function
  | Created -> "created" | Saved -> "saved" | Unchanged -> "unchanged" | Removed -> "removed"
let durability_name = function Durable -> "durable" | Unconfirmed _ -> "unconfirmed"

let receipt_to_json ?(owner_recheck_required=false) ?(include_document=true) receipt =
  let detail = match receipt.durability with Durable -> None | Unconfirmed detail -> Some detail in
  `Assoc ["document",(if include_document then document_to_json receipt.document else `Null);
    "write",`Assoc ["state",`String (state_name receipt.state);
                    "owner_recheck_required",`Bool owner_recheck_required;
                    "durability",`String (durability_name receipt.durability);
                    "detail",Json_encode.string_opt (if include_document then detail else None)];
    "application",`String "pending_reconciliation"]

(* Report the file change independently of any later worker transition.
   A broken file may have no installation. Neither its name nor an earlier
   occupant can establish one. The fsync error may contain a private path. *)
type change_source = Document_write of durability | Instance_detach of string

let log_change ~installation_id state source =
  let context, note = match source with
    | Document_write durability ->
        ["durability", `String (durability_name durability)],
        (match durability with Durable -> "" | Unconfirmed _ -> ", durability unconfirmed")
    | Instance_detach id -> ["instance_id", `String id], " on detach"
  in
  let level = match state, source with
    | Removed, _ | _, Document_write (Unconfirmed _) -> Log.Warn
    | (Created | Saved | Unchanged), (Document_write Durable | Instance_detach _) -> Log.Info
  in
  let outcome = state_name state in
  Log.LaneAddon.emit level
    ~details:(`Assoc (["event", `String "declaration"; "outcome", `String outcome;
                      "installation_id", Json_encode.string_opt installation_id] @ context))
    ("declaration " ^ outcome ^ note)

let log_detach_removal ~installation_id ~instance_id =
  log_change ~installation_id:(Some installation_id) Removed (Instance_detach instance_id)

let log_write ~previous receipt =
  match receipt.state with
  | Unchanged -> ()
  | Created | Saved | Removed ->
      let source = Document_write receipt.durability in
      let installation_id = receipt.document.installation_id in
      (* Changing the id retires the old declaration. Each installation's
         history names only itself. *)
      if Option.is_some previous && previous <> installation_id then
        log_change ~installation_id:previous Removed source;
      log_change ~installation_id receipt.state source

let fields allowed = function
  | `Assoc fields ->
      let names = List.map fst fields in
      if List.length names <> List.length (List.sort_uniq String.compare names)
        || List.exists (fun name -> not (List.mem name allowed)) names
      then reject Invalid_request "duplicate or unknown declaration request field" else Ok fields
  | _ -> reject Invalid_request "declaration request must be an object"
let text fields key = match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> reject Invalid_request (key ^ " requires a non-blank string")
let file_name name =
  if name <> Filename.basename name || String.contains name '\\' || String.contains name '\000'
    || String.length name < String.length ".toml" || not (Filename.check_suffix name ".toml")
  then reject Invalid_request "file_name must be one direct-child .toml filename" else Ok name
let read_request ?operator_directory json =
  match operator_directory, json with
  | Some directory, `Assoc ["file_name", `String name] ->
      let+ name = file_name name in
      Filename.concat directory name
  | _ ->
      let* fields = fields ["source_path"] json in
      text fields "source_path"
let source_revision_of_text text =
  Agent_core_sha256.of_hex text |> Result.map_error (fun error ->
    "expected_source_revision: " ^ Agent_core_sha256.hex_error_to_string error)
let write_request json =
  let* fields = fields ["mode";"file_name";"source_text";"expected_source_revision"] json in
  let* name = text fields "file_name" in let* file_name = file_name name in
  let field name = List.assoc_opt name fields in
  let revision text = source_revision_of_text text
    |> Result.map_error (fun message -> {code=Invalid_request;message;current=None}) in
  let* change = match field "mode", field "source_text", field "expected_source_revision" with
    | Some (`String "create"), Some (`String source_text), None -> Ok (Create {source_text})
    | Some (`String "save"), Some (`String source_text), Some (`String text) ->
        let+ expected_source_revision = revision text in Save {source_text;expected_source_revision}
    | Some (`String "remove"), None, Some (`String text) ->
        let+ expected_source_revision = revision text in Remove {expected_source_revision}
    | _ -> reject Invalid_request "mode=create requires source_text and forbids expected_source_revision; mode=save requires both; mode=remove requires expected_source_revision and forbids source_text; a revision is a lowercase SHA-256" in
  Ok {file_name;change}
let protect f = try f () with
  | Unix.Unix_error (error,call,path) -> reject Io_error (call ^ " " ^ path ^ ": " ^ Unix.error_message error)
  | Sys_error message -> reject Io_error message
let same_identity a b = a.Unix.st_dev=b.Unix.st_dev && a.Unix.st_ino=b.Unix.st_ino
  && a.Unix.st_size=b.Unix.st_size && a.Unix.st_mtime=b.Unix.st_mtime && a.Unix.st_ctime=b.Unix.st_ctime
let read_bytes path = protect (fun () ->
  let before = try Some (Unix.lstat path) with Unix.Unix_error (Unix.ENOENT,_,_) -> None in
  match before with
  | None -> Ok None
  | Some before when before.Unix.st_kind <> Unix.S_REG ->
      reject Invalid_request "declaration must be a regular file, not a symlink or directory"
  | Some before ->
      let fd = Unix.openfile path [Unix.O_RDONLY;Unix.O_NONBLOCK;Unix.O_CLOEXEC] 0 in
      let channel = Unix.in_channel_of_descr fd in
      Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
        if not (same_identity before (Unix.fstat fd)) then reject Io_error "declaration changed while opening"
        else
          try
            let bytes = really_input_string channel before.Unix.st_size in
            if same_identity before (Unix.fstat fd) && same_identity before (Unix.lstat path)
            then Ok (Some bytes) else reject Io_error "declaration changed while reading"
          with End_of_file -> reject Io_error "declaration changed while reading"))

let describe ~packages ~workspace ~snapshot ~path source_text =
  let parsed = Lane_addon_config.load_source ~packages ~manifest_scope:(Lane_addon_config.Declared_authority workspace) ~source_path:path ~source_text in
  let desired_revision, messages = match parsed with
    | Error message -> None,[message]
    | Ok declaration ->
        let messages = snapshot.Lane_addon_config.issues |> List.filter_map (fun (issue : Lane_addon_config.issue) ->
          (* Ignore the old target's parse error when validating its replacement.
             A matching identity at another path is still a collision. *)
          if issue.source_path <> path && issue.id=Some declaration.id then Some issue.message else None) in
        let collision = List.exists (fun (other : Lane_addon_config.declaration) ->
          other.source_path <> path && other.id=declaration.id) snapshot.declarations in
        Some declaration.revision,
        (if collision then "another declaration has the same installation id" :: messages else messages) in
  let messages = if snapshot.complete then messages
    else "configuration inventory is incomplete" :: messages in
  let file = {file_name=Filename.basename path;source_path=path;source_text;source_revision=Agent_core_sha256.digest_string source_text;
    desired_revision;messages;installation_id=None;enabled=None;run_id=None;binding=None;
    storage_private=false;webhooks=None} in
  match parsed with
  | Error _ -> file
  | Ok declaration ->
      {file with installation_id=Some declaration.id; enabled=Some declaration.enabled;
        run_id=Some declaration.run_id; binding=Some declaration.binding;
        storage_private=declaration.package.shared_storage; webhooks=Some declaration.webhooks}

let read ~packages ~workspace ~directory ~source_path =
  let* name = file_name (Filename.basename source_path) in
  if source_path <> Filename.concat directory name
  then reject Invalid_request "source_path must identify a direct declaration in the resolved Lane directory"
  else
    let* bytes = read_bytes source_path in
    match bytes with
    | None -> reject Not_found "declaration file is absent"
    | Some bytes -> protect (fun () ->
        let snapshot = Lane_addon_config.load ~packages ~workspace ~directory in
        Ok (describe ~packages ~workspace ~snapshot ~path:source_path bytes))

let replacement_result ~document ~state = function
  | Ok () -> Ok {document;state;durability=Durable}
  | Error (failure : Fs_compat.atomic_replace_failure) ->
      (match failure.exception_ with
       | Eio.Cancel.Cancelled _ ->
           Printexc.raise_with_backtrace failure.exception_ failure.backtrace
       | _ ->
           match failure.stage with
           | Fs_compat.After_rename -> Ok {document;state;
               durability=Unconfirmed (Fs_compat.atomic_replace_failure_to_string failure)}
           | Fs_compat.Before_rename ->
               reject Io_error (Fs_compat.atomic_replace_failure_to_string failure))

(* A fully written, synced sibling is linked into an absent target. link(2)
   cannot replace a concurrently created declaration. The staging filename is
   outside the *.toml inventory; the final path retains relative-path meaning. *)
let create ~replace_file ~directory ~(document : document) =
  let staged = Filename.concat directory (".lane-create-" ^ Random_id.uuid_v7 ()) in
  let remove_stage () = try Unix.unlink staged with Unix.Unix_error (Unix.ENOENT,_,_) -> () in
  match replace_file staged document.source_text with
  | Error (failure : Fs_compat.atomic_replace_failure) ->
      remove_stage ();
      (match failure.Fs_compat.exception_ with
       | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
       | _ -> reject Io_error (Fs_compat.atomic_replace_failure_to_string failure))
  | Ok () ->
      let linked = try Unix.link staged document.source_path; Ok () with
        | Unix.Unix_error (Unix.EEXIST,_,_) -> reject Revision_conflict "declaration appeared before create could publish"
        | Unix.Unix_error (error,call,path) -> reject Io_error (call ^ " " ^ path ^ ": " ^ Unix.error_message error) in
      (match linked with
       | Error error -> remove_stage (); Error error
       | Ok () ->
           try
             remove_stage ();
             Directory_fsync.run directory;
             Ok {document;state=Created;durability=Durable}
           with Unix.Unix_error (error,call,path) ->
             Ok {document;state=Created;durability=Unconfirmed (call ^ " " ^ path ^ ": " ^ Unix.error_message error)})

(* [expected_source_revision] is [None] for a file that must not exist yet. *)
let create_or_save ~replace_file ~packages ~workspace ~directory ~path ~source_text ~expected_source_revision =
  Fs_compat.mkdir_p directory;
  let* bytes = read_bytes path in
  let snapshot = Lane_addon_config.load ~packages ~workspace ~directory in
  let current = Option.map (describe ~packages ~workspace ~snapshot ~path) bytes in
  let* () = match expected_source_revision,current with
    | None,None -> Ok ()
    | Some revision,Some observed when Agent_core_sha256.equal revision observed.source_revision -> Ok ()
    | None,Some _ | Some _,(None | Some _) -> reject ?current Revision_conflict "declaration source changed; read the current document before saving" in
  if not snapshot.complete then reject ?current Io_error "configuration inventory is unreadable; no declaration was written"
  else
    let document = describe ~packages ~workspace ~snapshot ~path source_text in
    if document.messages <> [] then reject ?current Invalid_declaration (String.concat "; " document.messages)
    else
      (* Recheck after manifest/inventory I/O. This detects an external editor's
         intervening save; uncoordinated filesystem writers are not an atomic
         compare-and-swap participant with this process's serializer. *)
      let* latest = read_bytes path in
      if latest <> bytes then
        let current = Option.map (describe ~packages ~workspace ~snapshot ~path) latest in
        reject ?current Revision_conflict "declaration changed while its candidate was validated"
      else
        let* receipt = match current with
          | None -> create ~replace_file ~directory ~document
          | Some observed when observed.source_text=source_text ->
              let sync = try
                let fd = Unix.openfile path [Unix.O_RDONLY;Unix.O_CLOEXEC] 0 in
                Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd);
                Directory_fsync.run directory;
                Durable
              with Unix.Unix_error (error,call,path) -> Unconfirmed (call ^ " " ^ path ^ ": " ^ Unix.error_message error) in
              Ok {document;state=Unchanged;durability=sync}
          | Some _ -> replacement_result ~document ~state:Saved (replace_file path source_text) in
        Ok (Option.bind current (fun d -> d.installation_id), receipt)

(* The text need not load and the inventory need not be complete: a broken
   declaration must be removable too. The inventory is read before the bytes
   that decide, so the limit is the one a save has: a writer outside this
   process's serializer can still save between that read and the unlink. *)
let remove ~packages ~workspace ~directory ~path ~expected_source_revision =
  let snapshot = Lane_addon_config.load ~packages ~workspace ~directory in
  let* bytes = read_bytes path in
  match bytes with
  | None -> reject Not_found "declaration file is absent"
  | Some bytes ->
      let document = describe ~packages ~workspace ~snapshot ~path bytes in
      if not (Agent_core_sha256.equal document.source_revision expected_source_revision) then
        reject ~current:document Revision_conflict "declaration source changed; read the current document before removing it"
      else begin
        Unix.unlink path;
        let durability = try Directory_fsync.run directory; Durable
          with Unix.Unix_error (error,call,path) -> Unconfirmed (call ^ " " ^ path ^ ": " ^ Unix.error_message error) in
        Ok {document;state=Removed;durability}
      end

let write_with ~replace_file ~packages ~workspace ~directory request =
  let* previous, receipt = protect (fun () ->
    let path = Filename.concat directory request.file_name in
    let create_or_save = create_or_save ~replace_file ~packages ~workspace ~directory ~path in
    match request.change with
    | Create {source_text} -> create_or_save ~source_text ~expected_source_revision:None
    | Save {source_text;expected_source_revision} ->
        create_or_save ~source_text ~expected_source_revision:(Some expected_source_revision)
    | Remove {expected_source_revision} ->
        let* receipt = remove ~packages ~workspace ~directory ~path ~expected_source_revision in
        Ok (None, receipt)) in
  log_write ~previous receipt;
  Ok receipt

let write ~packages ~workspace ~directory request =
  write_with ~replace_file:Fs_compat.save_file_atomic_strict_staged ~packages ~workspace ~directory request
module For_testing = struct let write = write_with end
