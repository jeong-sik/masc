open Workspace_utils
open Result.Syntax

type decode_error = Malformed of string | Incompatible of string

let unique_fields fields =
  let seen = Hashtbl.create (List.length fields) in
  List.for_all (fun (key, _) ->
    if Hashtbl.mem seen key then false
    else (Hashtbl.add seen key (); true)) fields

let decode_document ~context raw =
  match Safe_ops.parse_json_off_fiber_with_repair_count ~context raw with
  | Error detail -> Error (Malformed detail)
  | Ok (_, repaired) when repaired <> 0 -> Error (Malformed "invalid UTF-8")
  | Ok (`Assoc fields, _) when not (unique_fields fields) ->
      Error (Incompatible "duplicate message field")
  | Ok (json, _) ->
      match Masc_domain.message_of_yojson json with
      | Error detail -> Error (Incompatible detail)
      | Ok message when message.seq <= 0 -> Error (Incompatible "a message sequence must be positive")
      | Ok message -> Ok (message, json)

let decode ~context raw = decode_document ~context raw |> Result.map fst

let routing_for_delivery (message : Masc_domain.message) : Masc_domain.broadcast_routing =
  match message.routing, message.sender_origin with
  | Routing_unrecorded, Some _ -> Resolve_mentions []
  | Routing_unrecorded, None | (Resolve_mentions _ | Exact_keeper), _ -> message.routing
;;

let read config path =
  match config.backend, key_of_path config path with
  | Memory _, Some key -> backend_get config ~key |> Result.map_error Backend_types.show_error
  | (FileSystem _, _) | (Memory _, None) ->
      (* A directory listing already supplied the exact leaf. Re-encoding it
         as a colon-separated backend key could select another file. *)
      Workspace_document_presence.local_contents path

let committed_request name =
  if not (Filename.check_suffix name committed_message_suffix) then None
  else
    let stop = String.length name - String.length committed_message_suffix in
    match String.rindex_from_opt name (stop - 1) '_' with
    | None -> None
    | Some i -> Some (String.sub name (i + 1) (stop - i - 1))

let committed_names_in ~local config requested =
  let directory = messages_dir config in
  let index () =
    let table = Hashtbl.create (List.length requested) in
    List.iter (fun id -> Hashtbl.replace table id String_assoc.Missing) requested;
    let add id name =
      match Hashtbl.find_opt table id with
      | None -> ()
      | Some old -> Hashtbl.replace table id (String_assoc.observe old name) in
    let visit = match requested with
      | [id] ->
          (* The usual retry looks for one id. Do not allocate a substring
             for every other message in the workspace. *)
          let suffix = "_" ^ id ^ committed_message_suffix in
          (fun name -> if String.ends_with ~suffix name then add id name)
      | [] | _ :: _ :: _ ->
          (fun name -> match committed_request name with
             | None -> ()
             | Some id -> add id name) in
    let* () =
      if local then Workspace_document_presence.iter_local_names directory visit
      else Result.map (List.iter visit) (list_dir_result config directory)
    in
    Ok (Hashtbl.find table)
  in
  match requested with
  | [] -> Ok (fun _ -> String_assoc.Missing)
  | _ :: _ when local ->
      Fs_compat.Systhread_host.run ~label:"workspace-mention-identities" index
  | _ :: _ -> index ()

let committed_names config requested =
  let local = match config.backend with FileSystem _ -> true | Memory _ -> false in
  committed_names_in ~local config requested

let outbox_dirname = Masc_entry.(name Message_mention_outbox)
let outbox_dir config = Filename.concat (masc_dir config) outbox_dirname
let with_delivery_mutex config f = File_lock_eio.with_mutex (outbox_dir config) f

let with_delivery_lock config ~unavailable f =
  let acquired = ref false in
  let run () = acquired := true; f () in
  try File_lock_eio.with_lock (outbox_dir config) run
  with
  | (Unix.Unix_error _ | Sys_error _ | File_lock_eio.Flock_timeout _) as exn
    when not !acquired -> unavailable (Printexc.to_string exn)

(* A Memory mirror may be absent, already current, or the exact predecessor
   of this transition. An unrelated local document never grants permission
   to replace it. Compare JSON objects independently of their key order. *)
let local_document path =
  let* local = Workspace_document_presence.local_contents path in
  match local with
  | None -> Ok None
  | Some raw ->
      let+ row = decode_document ~context:path raw
        |> Result.map_error (function Malformed detail | Incompatible detail -> detail) in
      Some row

let plan_for ?previous ?(precedes = fun _ _ -> false) next = function
  | None -> Ok `Write
  | Some (message, current) ->
      if Yojson.Safe.equal current next then Ok `Current
      else if Option.exists (Yojson.Safe.equal current) previous || precedes message current
      then Ok `Write
      else Error "local receipt disagrees with the expected transition"

let mirror_plan ?previous ?precedes path next =
  let* local = local_document path in
  plan_for ?previous ?precedes next local

let repair_mirror ?precedes ~previous path next =
  let* plan = mirror_plan ?precedes ~previous path next in
  match plan with `Current -> Ok () | `Write -> write_json_local path next

let commit_document ?precedes ?previous config path json =
  match config.backend with
  | FileSystem _ -> write_json_commit_result config path json
  | Memory _ ->
      let* plan = mirror_plan ?precedes ?previous path json in
      match plan with
      | `Write -> write_json_commit_result config path json
      | `Current ->
          let* key = key_of_path config path |> Option.to_result ~none:"missing storage key" in
          let+ () = backend_set config ~key ~value:(encode_json_pretty json :> string)
            |> Result.map_error Backend_types.show_error in
          {mirror_error = None}

module Name = Keeper_id.Keeper_name
let owner_key = "resolved_primary_keeper"

let assignment = function
  | `Assoc fields ->
      (match List.assoc_opt owner_key fields with
       | None -> Ok None
       | Some (`String name) ->
           Name.of_string name |> Result.map Option.some
           |> Result.map_error (fun _ -> "invalid assigned Keeper")
       | Some _ -> Error "invalid assigned Keeper")
  | _ -> Error "expected a workspace message"

let without_owner = function
  | `Assoc fields -> `Assoc (List.remove_assoc owner_key fields)
  | _ -> invalid_arg "workspace assignment"

let create_document ~precedes config path json =
  let* owner = assignment json in
  match config.backend, key_of_path config path with
  | _, None -> Error "message has no storage key"
  | FileSystem storage, Some key ->
      let value = (encode_json_pretty json :> string) in
      (match Backend.FileSystem.set_if_not_exists storage key value with
       | Ok true -> Ok {mirror_error = None}
       | Ok false -> Error "another writer committed the message"
       | Error error -> Error (Backend_types.show_error error))
  | Memory storage, Some key ->
      (* Every writer of an addressed Memory row takes the same local lock. *)
      if Backend.Memory.exists storage key then Error "another writer committed the message"
      else
        let previous = Option.map (fun _ -> without_owner json) owner in
        commit_document ~precedes ?previous config path json

let suffix = ".json"
let filename request_id = request_id ^ suffix
let file config request_id = Filename.concat (outbox_dir config) (filename request_id)

let confirm_fresh_request config ~request_id =
  match config.backend with
  | FileSystem _ -> Ok () (* the locked lookup already used the same directory *)
  | Memory _ ->
      let conflict = Error "another workspace store already holds this request" in
      match Workspace_document_presence.local_presence (file config request_id) with
      | Present -> conflict
      | Unavailable detail -> Error detail
      | Absent ->
          let* claims = committed_names_in ~local:true config [request_id] in
          match claims request_id with
          | Missing -> Ok ()
          | One _ | Duplicate -> conflict

type rejection =
  | Malformed_filename
  | Malformed_json
  | Invalid_current_schema
  | Request_identity_mismatch

type entry = (Masc_domain.message, rejection * string) result

let document name raw =
  match Workspace_request_id.of_string (Filename.chop_suffix name suffix) with
  | Error _ -> Error (Malformed_filename, "filename is not a current request id")
  | Ok id ->
      let expected = Workspace_request_id.to_string id in
      match decode_document ~context:"workspace mention outbox" raw with
      | Error (Malformed detail) -> Error (Malformed_json, detail)
      | Error (Incompatible detail) -> Error (Invalid_current_schema, detail)
      | Ok (message, _) when not (String.equal message.request_id expected) ->
          Error (Request_identity_mismatch,
            Printf.sprintf "filename_request_id=%s payload_request_id=%s" expected message.request_id)
      | Ok message -> Ok message

let entry name raw : entry = document name raw |> Result.map fst

let read_outbox_document config ~request_id =
  let* raw = read config (file config request_id) in
  match raw with
  | None -> Ok None
  | Some raw ->
      document (filename request_id) raw
      |> Result.map Option.some |> Result.map_error snd

let read_outbox config ~request_id =
  read_outbox_document config ~request_id |> Result.map (Option.map fst)

let fold_entries dir ~list ~read ~init ~f =
  let* names = list dir in
  let rec loop acc = function
    | [] -> Ok acc
    | name :: rest when not (Filename.check_suffix name suffix) -> loop acc rest
    | name :: rest ->
        Eio_guard.fair_yield ();
        let path = Filename.concat dir name in
        match read path with
        | Error detail ->
            Error (Printf.sprintf "workspace mention outbox read failed file=%s: %s" name detail)
        | Ok None ->
            Error (Printf.sprintf "workspace mention outbox entry disappeared: %s" name)
        | Ok (Some raw) ->
            let* next = f acc ~name ~raw (entry name raw) in
            loop next rest
  in
  loop init names

let fold_outbox config =
  fold_entries (outbox_dir config) ~list:(list_dir_result config) ~read:(read config)

let reserved_sequence config =
  let highest floor ~name:_ ~raw:_ = function
    | Ok (message : Masc_domain.message) -> Ok (max floor message.seq)
    | Error _ -> Ok floor in
  let* floor = fold_outbox config ~init:0 ~f:highest in
  match config.backend with
  | FileSystem _ -> Ok floor
  | Memory _ ->
      (* Do not merge the stores by name. Their contents can differ, and
         reserving a number never grants permission to replay the copy. *)
      fold_entries (outbox_dir config) ~list:Workspace_document_presence.local_names
        ~read:Workspace_document_presence.local_contents ~init:floor ~f:highest

module Directory = Fs_compat.Retention_directory

(* Bind the cleanup to the same directory, inode and bytes used for the
   decision. A storage key is not a filesystem name. In particular, [a:b]
   and [a/b] describe two different paths in a local store. *)
let with_copies root dirname f =
  match Directory.with_root root (fun dir ->
    Directory.with_child dir dirname (fun held -> f (Some held))) with
  | Some (Some result) -> result
  | None | Some None -> f None

let load_copy root dirname copies ~name ~capture =
  let directory = Filename.concat root dirname in
  match copies with
  | None ->
      (match Workspace_document_presence.local_presence directory with
       | Absent -> Ok None
       | Present -> Error "cannot open the document directory"
       | Unavailable detail -> Error detail)
  | Some held ->
      let owner_uid = Unix.geteuid () in
      let path = Filename.concat directory name in
      Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true ~owner_uid
        ~ownership_root:root path
      |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
      |> Result.map (Option.map (fun ({content; snapshot} : Fs_compat.owned_regular_file_contents) ->
          content, fun () ->
            Directory.remove_if_unchanged held name ~capture ~owner_uid
              ~device:snapshot.device ~inode:snapshot.inode ~expected:content))

let removable config root dirname copies ~name ~capture =
  let copy () = load_copy root dirname copies ~name ~capture in
  match config.backend with
  | FileSystem _ -> copy ()
  | Memory store ->
      let path = Filename.concat (Filename.concat (masc_dir config) dirname) name in
      let* key = key_of_path config path |> Option.to_result ~none:"missing storage key" in
      let* value = backend_get config ~key |> Result.map_error Backend_types.show_error in
      let candidate expected =
        let remove () =
          (* Keep the authoritative key if its matching mirror could not be
             retired. A different local document belongs to its own store. *)
          let ready = match copy () with
            | Ok None -> true
            | Ok (Some (bytes, retire)) -> not (String.equal bytes expected) || retire ()
            | Error _ -> false in
          ready && Backend.Memory.delete_if_value store key ~expected in
        expected, remove in
      Ok (Option.map candidate value)

let capture_suffix = ".retiring"

let with_messages config ~root f =
  with_copies root messages_dirname (fun held ->
    let read name =
      let capture = Filename.chop_suffix name committed_message_suffix ^ capture_suffix in
      match removable config root messages_dirname held ~name ~capture with
      | Ok value -> value
      | Error _ -> None in
    f read)

let retire_marker config name ~missing ~matches =
  try
    let root = Fs_compat.realpath (masc_dir config) in
    with_copies root outbox_dirname (fun held ->
      (* The capture fits even for a malformed name at NAME_MAX. *)
      let capture = Filename.chop_suffix name suffix ^ ".held" in
      let* row = removable config root outbox_dirname held ~name ~capture in
      match row with
      | None -> missing
      | Some (raw, remove) ->
          if matches raw && String.equal root (Fs_compat.realpath (masc_dir config)) && remove ()
          then Ok () else Error "outbox marker changed or could not be retired")
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

let remove_quarantined config ~name ~raw =
  retire_marker config name ~missing:(Error "outbox entry disappeared")
    ~matches:(String.equal raw)

let same_submission ~(marker : Masc_domain.message) ~(committed : Masc_domain.message) =
  let can_bind = marker.mention_delivery = Mention_pending
    && Option.is_some marker.mention && marker.sender_origin = None
    && marker.routing = Routing_unrecorded && committed.routing = Exact_keeper in
  let status_agrees = match marker.mention_delivery, committed.mention_delivery with
    | Mention_pending, (Mention_pending | Mention_accepted | Mention_rejected) -> true
    | Mention_pending, Mention_passive -> false
    | (Mention_passive | Mention_accepted | Mention_rejected), _ ->
        marker.mention_delivery = committed.mention_delivery in
  (marker.routing = committed.routing || can_bind)
  && status_agrees
  && {marker with routing = committed.routing; mention_delivery = committed.mention_delivery}
     = committed

let receipt_path config ~request_id ~seq ~from_agent =
  Filename.concat (messages_dir config)
    (Printf.sprintf "%09d_%s_%s%s" seq (safe_filename from_agent)
       request_id committed_message_suffix)

let message_file config (message : Masc_domain.message) =
  receipt_path config ~request_id:message.request_id ~seq:message.seq ~from_agent:message.from_agent

let read_receipt config path =
  let* raw = read config path in
  let* raw = Option.to_result ~none:"missing committed message" raw in
  decode_document ~context:path raw
  |> Result.map_error (function Malformed detail | Incompatible detail -> detail)

let receipt_owner config ~request_id ~seq ~from_agent =
  let* _ = Workspace_request_id.of_string request_id in
  let* message, json = read_receipt config (receipt_path config ~request_id ~seq ~from_agent) in
  if message.seq = seq && String.equal message.request_id request_id
     && String.equal message.from_agent from_agent && message.mention_delivery = Mention_accepted
  then assignment json
  else Error "unconfirmed workspace receipt"

let read_pair config ~request_id =
  let* marker = read_outbox_document config ~request_id in
  let* marker, source = Option.to_result ~none:"missing pending mention" marker in
  let path = message_file config marker in
  let* committed, receipt = read_receipt config path in
  if same_submission ~marker ~committed then Ok (marker, source, committed, receipt)
  else Error "disputed mention"

let confirm_assignment config (message : Masc_domain.message) =
  if message.mention_delivery = Mention_pending then
    (* Pending assignments are checked immediately before intake. Invalid
       owner metadata remains recoverable and must not trigger quarantine. *)
    Ok ()
  else
    let* _, source, committed, receipt = read_pair config ~request_id:message.request_id in
    let* () = if message = committed then Ok () else Error "committed message changed" in
    let* expected = assignment receipt in
    let* actual = assignment source in
    if actual = expected then Ok () else Error "outbox and receipt disagree on the Keeper"

let update_field key value = function
  | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
  | _ -> invalid_arg "workspace message envelope"

let with_status status =
  update_field "mention_delivery" (Masc_domain.message_mention_delivery_to_yojson status)

let settle config (message : Masc_domain.message) status =
  let* _, marker, current, receipt = read_pair config ~request_id:message.request_id in
  let* owner = assignment marker in
  let* recorded = assignment receipt in
  if current <> message || owner <> recorded then Error "pending workspace assignment changed"
  else commit_document ~previous:receipt config (message_file config message) (with_status status receipt)

let with_owner owner = update_field owner_key (`String (Name.to_string owner))

(* Failure after the Memory key has advanced must be repeatable. Before
   appending to chat, repair only a missing or still-unassigned mirror of
   the same request. An already verified projection requires no write. *)
let bind config path json owner =
  let* previous = assignment json in
  match previous, config.backend with
  | Some name, _ when name <> owner -> Error "Keeper assignment changed"
  | Some _, FileSystem _ -> Ok ()
  | Some _, Memory _ ->
      repair_mirror ~previous:(without_owner json) path json
  | None, _ ->
      let bound = with_owner owner json in
      let* written = commit_document ~previous:json config path bound in
      match written.mirror_error with None -> Ok () | Some detail -> Error detail

(* Assignment commits to the marker first. Only that direction of
   interruption can be repaired without making a new routing decision. *)
let recorded_owner source receipt =
  let* owner = assignment source in
  let* projected = assignment receipt in
  match projected with
  | None -> Ok owner
  | Some _ when owner = projected -> Ok owner
  | Some _ -> Error "disputed assigned Keeper"

let exact_destination (message : Masc_domain.message) owner =
  match message.mention with
  | None -> Error "missing exact Keeper"
  | Some target ->
      let* keeper = Name.of_string target in
      if Option.for_all ((=) keeper) owner then Ok keeper
      else Error "the assigned Keeper differs from the requested Keeper"

let require_mirror {mirror_error} =
  match mirror_error with None -> Ok () | Some detail -> Error detail

module Pending_copy = struct
  let with_route (message : Masc_domain.message) envelope =
    let bound = {message with routing = Exact_keeper} in
    let routing = Yojson.Safe.Util.member "routing" (Masc_domain.message_to_yojson bound) in
    update_field "routing" routing envelope

  (* A storage interruption can leave the Memory key ahead of its file
     by a route, an assignment, or both. Allow only those field changes,
     including on old records that omitted the routing field entirely. *)
  let precedes (message : Masc_domain.message) json (local : Masc_domain.message) fields =
    message.routing = Exact_keeper && message.mention_delivery = Mention_pending
    && local.routing = Routing_unrecorded && local.sender_origin = None
    && local.mention_delivery = Mention_pending
    && let advanced = with_route local fields in
       Yojson.Safe.equal advanced json || Yojson.Safe.equal advanced (without_owner json)

  let confirm config path (message, json) =
    match config.backend with
    | FileSystem _ -> Ok ()
    | Memory _ ->
        repair_mirror ~precedes:(precedes message json) ~previous:(without_owner json) path json

  (* One Memory key is missing. Establish that both disk documents can
     belong to the surviving key before changing either store. An entry
     with the same request ID at another sequence or sender is a conflict,
     even when the canonical path is absent. Neither key can bootstrap a
     request when both have disappeared. *)
  let inspect ~missing config (((message : Masc_domain.message), json) as surviving) =
    match config.backend with
    | FileSystem _ -> Ok None
    | Memory _ ->
        let request_id = message.request_id in
        let receipt = message_file config message in
        let* claims = committed_names_in ~local:true config [request_id] in
        let* present = match claims request_id with
          | Missing -> Ok false
          | One name when String.equal name (Filename.basename receipt) -> Ok true
          | One _ | Duplicate -> Error "another workspace receipt claims this request" in
        let* local = local_document receipt in
        let* () = if Option.is_some local = present then Ok ()
          else Error "workspace receipt changed during recovery" in
        let* recovered =
          match missing, local with
          | `Receipt, Some ((current, envelope) as row)
            when message.routing = Routing_unrecorded && message.sender_origin = None
                 && message.mention_delivery = Mention_pending && current.routing = Exact_keeper
                 && Yojson.Safe.equal (with_route message json) envelope ->
              (* The disk receipt committed first. This is the sole valid
                 forward route change. Never copy the old marker over it. *)
              let* owner = assignment envelope in
              let+ _ = exact_destination current owner in
              row
          | _ ->
              let+ _ = plan_for ~precedes:(precedes message json)
                  ~previous:(without_owner json) json local in
              surviving in
        let+ _ = mirror_plan ~precedes:(precedes message json) ~previous:(without_owner json)
            (file config request_id) json in
        if present then Some recovered else None

  let create config path (message, json) =
    create_document ~precedes:(precedes message json) config path json
end

let restore_receipt config message envelope =
  let pending = message, envelope in
  let* existing = Pending_copy.inspect ~missing:`Receipt config pending in
  let ((current, _) as receipt) = Option.value existing ~default:pending in
  let+ written = Pending_copy.create config (message_file config current) receipt in
  current, written

let restore_marker config (message : Masc_domain.message) =
  let* current, envelope = read_receipt config (message_file config message) in
  if current <> message || current.mention_delivery <> Mention_pending
     || Option.is_none message.mention then Error "expected the original pending request"
  else
    let* owner = assignment envelope in
    let* () = match message.routing, owner with
      | Exact_keeper, _ -> Result.map ignore (exact_destination message owner)
      | (Resolve_mentions _ | Routing_unrecorded), Some _ -> Ok ()
      | (Resolve_mentions _ | Routing_unrecorded), None ->
          Error "no recorded Keeper for the lost outbox marker" in
    let pending = current, envelope in
    let* _ = Pending_copy.inspect ~missing:`Marker config pending in
    let* () = Pending_copy.confirm config (message_file config message) pending in
    Pending_copy.create config (file config message.request_id) pending

module Exact = struct
  let advance config path ~owner (message, envelope) =
    let* () = Pending_copy.confirm config path (message, envelope) in
    let* recorded = assignment envelope in
    if message.routing = Exact_keeper && recorded = owner then Ok envelope
    else
      let assigned = match owner with None -> envelope | Some name -> with_owner name envelope in
      let next = Pending_copy.with_route message assigned in
      let* written = commit_document ~previous:envelope config path next in
      let+ () = require_mirror written in
      next

  (* [same_submission] permits exactly one intermediate state: a legacy
     marker with its new exact receipt. The reverse order is inadmissible
     even if the process stops between the two mirror publications. *)
  let pair config ~owner ((message : Masc_domain.message), _ as receipt) marker =
    let* () = match marker with
      | Some _ -> Ok ()
      | None -> Result.map ignore (Pending_copy.inspect ~missing:`Marker config receipt) in
    let* committed = advance config (message_file config message) ~owner receipt in
    let path = file config message.request_id in
    match marker with
    | Some pending -> Result.map ignore (advance config path ~owner pending)
    | None ->
        let* written = Pending_copy.create config path ({message with routing = Exact_keeper}, committed) in
        require_mirror written
end

let bind_exact config ~recipient ~source (message : Masc_domain.message) =
  let request_id = message.request_id in
  let changed = Error "expected the same unrouted pending message" in
  if message.routing <> Routing_unrecorded || message.mention_delivery <> Mention_pending
     || message.sender_origin <> None || message.mention <> Some (Name.to_string recipient)
  then changed
  else
    let* marker = read_outbox_document config ~request_id in
    let* () = match marker with Some (row, _) when row <> message -> changed | _ -> Ok () in
    let* () = match source, marker with
      | `Marker, None -> changed
      | `Marker, Some ((_, envelope) as pending) ->
          let* owner = assignment envelope in
          let* _ = exact_destination message owner in
          let* existing = Pending_copy.inspect ~missing:`Receipt config pending in
          (match existing with
           | Some receipt ->
               let* written = Pending_copy.create config (message_file config message) receipt in
               let* () = require_mirror written in
               Exact.pair config ~owner receipt marker
           | None -> Result.map ignore (Exact.advance config (file config request_id) ~owner pending))
      | `Receipt, _ ->
          let* ((current, fields) as receipt) = read_receipt config (message_file config message) in
          if current <> message then changed
          else
            let* owner = match marker with
              | None -> assignment fields
              | Some (_, source) -> recorded_owner source fields in
            let* _ = exact_destination message owner in
            Exact.pair config ~owner receipt marker in
    Ok {message with routing = Exact_keeper}

let pending_owner config ~request_id =
  let* _ = Workspace_request_id.of_string request_id in
  let* initial = read_pair config ~request_id in
  let marker, source, committed, receipt = initial in
  let* owner = recorded_owner source receipt in
  let assign owner =
    let* current = read_pair config ~request_id in
    if current <> initial then Error "pending mention changed during resolution"
    else
      let* () = bind config (file config request_id) source owner in
      bind config (message_file config committed) receipt owner
  in
  if committed.mention_delivery <> Mention_pending || marker.mention_delivery <> Mention_pending
  then Error "expected pending mention"
  else match committed.routing with
    | Exact_keeper ->
        let* keeper = exact_destination committed owner in
        let+ () = Exact.pair config ~owner (committed, receipt) (Some (marker, source)) in
        committed, `Assigned keeper
    | Resolve_mentions _ | Routing_unrecorded ->
        match owner with
        | None -> Ok (committed, `Assign assign)
        | Some name ->
            let+ () = assign name in
            committed, `Assigned name

let remove_settled config (message : Masc_domain.message) =
  let path = message_file config message in
  let* current, receipt = read_receipt config path in
  if current <> message || current.mention_delivery = Mention_pending
  then Error "settled receipt changed"
  else
    let* owner = assignment receipt in
    let* () = match config.backend with
      | FileSystem _ -> Ok ()
      | Memory _ -> repair_mirror ~previous:(with_status Mention_pending receipt) path receipt in
    let name = filename message.request_id in
    retire_marker config name ~missing:(Ok ()) ~matches:(fun raw ->
      match document name raw with
      | Ok (pending, fields) ->
          same_submission ~marker:pending ~committed:current && assignment fields = Ok owner
      | Error _ -> false)
