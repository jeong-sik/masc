type binding = {
  channel_id : string;
  keeper_name : string;
}

type guild_id_field =
  | Omit
  | Include_empty

type audit_event = {
  timestamp : string;
  action : string;
  channel_id : string;
  keeper_name : string;
  actor_id : string;
  actor_name : string;
  previous_keeper : string;
}

type t = {
  connector_id : string;
  binding_store_path : unit -> string;
  binding_store_read_path : unit -> string;
  binding_audit_path : unit -> string;
  binding_audit_read_path : unit -> string;
  guild_id_field : guild_id_field;
  mutation_lock : Cross_context_mutex.t;
}

let create ~connector_id ~binding_store_path ~binding_store_read_path
    ~binding_audit_path ~binding_audit_read_path ~guild_id_field =
  {
    connector_id;
    binding_store_path;
    binding_store_read_path;
    binding_audit_path;
    binding_audit_read_path;
    guild_id_field;
    mutation_lock = Cross_context_mutex.create ();
  }

type row_error =
  | Row_not_object
  | Missing_field of string
  | Unexpected_field of string
  | Field_not_object of string
  | Field_not_string of string
  | Blank_field of string
  | Non_canonical_field of { field : string; value : string }
  | Unknown_value of { field : string; value : string }

type binding_decode_error =
  | Expected_object
  | Blank_channel_id
  | Non_canonical_channel_id of string
  | Keeper_name_not_string of string
  | Blank_keeper_name of string
  | Non_canonical_keeper_name of {
      channel_id : string;
      keeper_name : string;
    }
  | Duplicate_channel_id of string
  | Expected_array
  | Row_decode_failed of { index : int; error : row_error }
  | Duplicate_target of { kind : string; id : string }

type binding_store_error =
  | Binding_store_io_failed of string
  | Binding_store_decode_failed of {
      path : string;
      error : binding_decode_error;
    }

type audit_append_error =
  | Audit_append_failed of Fs_compat.private_jsonl_append_error
  | Audit_append_failed_with_cleanup of {
      error : Fs_compat.private_jsonl_append_error;
      cleanup_failure : Fs_compat.private_jsonl_operation_failure;
    }
  | Audit_io_failed of string

type refusal =
  | Invalid_binding of string
  | Binding_missing
  | Binding_owner_changed

type mutation_error =
  | Mutation_refused of refusal
  | Mutation_superseded
  | Mutation_read_failed of binding_store_error
  | Mutation_write_failed of string
  | Mutation_audit_failed of {
      audit_error : audit_append_error;
      binding_rollback_error : string option;
    }

let row_error_to_string = function
  | Row_not_object -> "expected an object"
  | Missing_field field -> Printf.sprintf "missing field %S" field
  | Unexpected_field field -> Printf.sprintf "unknown or repeated field %S" field
  | Field_not_object field -> Printf.sprintf "field %S must be an object" field
  | Field_not_string field -> Printf.sprintf "field %S must be a string" field
  | Blank_field field -> Printf.sprintf "field %S must not be blank" field
  | Non_canonical_field { field; value } ->
    Printf.sprintf "field %S must not contain surrounding whitespace: %S" field value
  | Unknown_value { field; value } ->
    Printf.sprintf "field %S has an unknown value %S" field value

let binding_decode_error_to_string = function
  | Expected_object -> "expected a JSON object mapping channel ids to keeper names"
  | Blank_channel_id -> "channel id must not be blank"
  | Non_canonical_channel_id value ->
    Printf.sprintf "channel id must not contain surrounding whitespace: %S" value
  | Keeper_name_not_string channel_id ->
    Printf.sprintf "keeper name for channel %S must be a string" channel_id
  | Blank_keeper_name channel_id ->
    Printf.sprintf "keeper name for channel %S must not be blank" channel_id
  | Non_canonical_keeper_name { channel_id; keeper_name } ->
    Printf.sprintf
      "keeper name for channel %S must not contain surrounding whitespace: %S"
      channel_id
      keeper_name
  | Duplicate_channel_id channel_id ->
    Printf.sprintf "channel id %S must occur at most once" channel_id
  | Expected_array -> "expected a JSON array of binding rows"
  | Row_decode_failed { index; error } ->
    Printf.sprintf "binding row %d: %s" index (row_error_to_string error)
  | Duplicate_target { kind; id } ->
    Printf.sprintf "%s %S must be bound at most once" kind id

let binding_store_error_to_string = function
  | Binding_store_io_failed detail -> detail
  | Binding_store_decode_failed { path; error } ->
    Printf.sprintf "%s: %s" path (binding_decode_error_to_string error)

let audit_append_error_to_string = function
  | Audit_append_failed error -> Fs_compat.private_jsonl_append_error_to_string error
  | Audit_append_failed_with_cleanup { error; cleanup_failure } ->
    Printf.sprintf
      "%s; descriptor settlement failed: %s"
      (Fs_compat.private_jsonl_append_error_to_string error)
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  | Audit_io_failed detail -> detail

let mutation_error_to_string = function
  | Mutation_refused (Invalid_binding detail) -> detail
  | Mutation_refused Binding_missing -> "binding not found"
  | Mutation_refused Binding_owner_changed -> "binding changed"
  | Mutation_superseded -> "the binding changed"
  | Mutation_read_failed error ->
    Printf.sprintf "binding store read failed: %s"
      (binding_store_error_to_string error)
  | Mutation_write_failed detail ->
    Printf.sprintf "binding store write failed: %s" detail
  | Mutation_audit_failed { audit_error; binding_rollback_error = None } ->
    Printf.sprintf
      "binding audit append failed; binding rollback succeeded: %s"
      (audit_append_error_to_string audit_error)
  | Mutation_audit_failed
      { audit_error; binding_rollback_error = Some rollback_error } ->
    Printf.sprintf
      "binding audit append failed: %s; binding rollback failed: %s"
      (audit_append_error_to_string audit_error)
      rollback_error

let unix_error_message path fn arg code =
  let callsite =
    if String.equal arg "" then fn else Printf.sprintf "%s(%s)" fn arg
  in
  Printf.sprintf "%s: %s failed: %s" path callsite (Unix.error_message code)

let binding_json_cache : Yojson.Safe.t File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:32 ()

type cached_audit_rows = {
  covered_limit : int;
  rows : Yojson.Safe.t list;
}

let audit_cache : cached_audit_rows File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:32 ()

let forget_binding_paths store =
  File_version_cache.Strict.forget binding_json_cache (store.binding_store_path ());
  File_version_cache.Strict.forget binding_json_cache (store.binding_store_read_path ())

let forget_audit_paths store =
  File_version_cache.Strict.forget audit_cache (store.binding_audit_path ());
  File_version_cache.Strict.forget audit_cache (store.binding_audit_read_path ())

let read_json_file_uncached path =
  match
    try Ok (Unix.openfile path [ Unix.O_RDONLY ] 0) with
    | Unix.Unix_error (Unix.ENOENT, _, _) -> Error `Missing
    | Unix.Unix_error (code, fn, arg) ->
      Error (`Message (unix_error_message path fn arg code))
  with
  | Error `Missing -> Ok None
  | Error (`Message msg) -> Error msg
  | Ok fd ->
    let ic = Unix.in_channel_of_descr fd in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        try Ok (Some (Yojson.Safe.from_channel ic)) with
        | Yojson.Json_error msg ->
          Error (Printf.sprintf "%s: invalid JSON: %s" path msg)
        | Sys_error msg -> Error (Printf.sprintf "%s: %s" path msg)
        | Unix.Unix_error (code, fn, arg) ->
          Error (unix_error_message path fn arg code))

type json_file_cache_miss =
  | Json_file_missing
  | Json_file_error of string

let read_json_file_result path =
  match
    File_version_cache.Strict.load_regular binding_json_cache path
      ~decode:(fun () ->
        match read_json_file_uncached path with
        | Ok (Some json) -> Ok json
        | Ok None -> Error Json_file_missing
        | Error msg -> Error (Json_file_error msg))
  with
  | Ok json -> Ok (Some json)
  | Error Json_file_missing -> Ok None
  | Error (Json_file_error msg) -> Error msg

module String_set = Set.Make (String)

let normalize_bindings_json (json : Yojson.Safe.t) :
    (binding list, binding_decode_error) result =
  match json with
  | `Assoc items ->
    let rec decode seen acc = function
      | [] ->
        Ok
          (List.sort
             (fun (a : binding) (b : binding) ->
               String.compare a.channel_id b.channel_id)
             acc)
      | (raw_channel_id, raw_keeper_name) :: rest ->
        let channel_id = String.trim raw_channel_id in
        if String.equal channel_id "" then Error Blank_channel_id
        else if not (String.equal channel_id raw_channel_id) then
          Error (Non_canonical_channel_id raw_channel_id)
        else if String_set.mem channel_id seen then
          Error (Duplicate_channel_id channel_id)
        else
          (match raw_keeper_name with
           | `String raw_keeper_name ->
             let keeper_name = String.trim raw_keeper_name in
             if String.equal keeper_name "" then
               Error (Blank_keeper_name channel_id)
             else if not (String.equal keeper_name raw_keeper_name) then
               Error
                 (Non_canonical_keeper_name
                    { channel_id; keeper_name = raw_keeper_name })
             else
               decode
                 (String_set.add channel_id seen)
                 (({ channel_id; keeper_name } : binding) :: acc)
                 rest
           | _ -> Error (Keeper_name_not_string channel_id))
    in
    decode String_set.empty [] items
  | _ -> Error Expected_object

let read_document_result store ~decode ~empty =
  let path = store.binding_store_read_path () in
  match read_json_file_result path with
  | Error msg -> Error (Binding_store_io_failed msg)
  | Ok None -> Ok empty
  | Ok (Some json) ->
    decode json
    |> Result.map_error (fun error ->
         Binding_store_decode_failed { path; error })

let read_bindings_result store : (binding list, binding_store_error) result =
  read_document_result store ~decode:normalize_bindings_json ~empty:[]

let bound_channels_result store ~keeper_name =
  let normalized = String.trim keeper_name in
  if String.equal normalized "" then Ok []
  else
    read_bindings_result store
    |> Result.map (fun bindings ->
         List.filter_map
           (fun (binding : binding) ->
             if String.equal binding.keeper_name normalized then
               Some binding.channel_id
             else None)
           bindings)

let find_binding_by_channel_id (bindings : binding list) ~channel_id =
  List.find_map
    (fun (binding : binding) ->
      if String.equal binding.channel_id channel_id then Some binding else None)
    bindings

let binding_json (binding : binding) =
  `Assoc
    [
      ("channel_id", `String binding.channel_id);
      ("keeper_name", `String binding.keeper_name);
    ]

(* Durable atomic write delegated to the Fs_compat durability SSOT:
   tmp -> fsync(tmp) -> rename -> best-effort fsync(parent dir), the same
   primitive board/event-queue/Memory-OS persistence use. *)
let channel_map_json (bindings : binding list) =
  bindings
  |> List.sort (fun (a : binding) (b : binding) ->
         String.compare a.channel_id b.channel_id)
  |> List.map (fun (binding : binding) ->
         binding.channel_id, `String binding.keeper_name)
  |> fun items -> `Assoc items

let save_document_result store (document : Yojson.Safe.t) =
  forget_binding_paths store;
  Fun.protect
    ~finally:(fun () -> forget_binding_paths store)
    (fun () ->
      let path = store.binding_store_path () in
      let dir = Filename.dirname path in
      let content = Yojson.Safe.pretty_to_string document ^ "\n" in
      try
        Fs_compat.mkdir_p dir;
        Fs_compat.save_file_atomic path content
      with
      | Sys_error detail -> Error detail
      | Unix.Unix_error (code, fn, arg) ->
        Error (unix_error_message path fn arg code))

let guild_id_items store =
  match store.guild_id_field with
  | Omit -> []
  | Include_empty -> [ ("guild_id", `String "") ]

let audit_event_json store event =
  `Assoc
    ([
       ("timestamp", `String event.timestamp);
       ("action", `String event.action);
     ]
    @ guild_id_items store
    @ [
        ("channel_id", `String event.channel_id);
        ("keeper_name", `String event.keeper_name);
        ("actor_id", `String event.actor_id);
        ("actor_name", `String event.actor_name);
        ("previous_keeper", `String event.previous_keeper);
      ])

let append_audit_row_result store (row : Yojson.Safe.t) =
  forget_audit_paths store;
  Fun.protect
    ~finally:(fun () -> forget_audit_paths store)
    (fun () ->
      let path = store.binding_audit_path () in
      let suffix = Yojson.Safe.to_string row ^ "\n" in
      try
        match Fs_compat.append_private_jsonl_durable_locked_result path suffix with
        | Private_file_succeeded () -> Ok ()
        | Private_file_succeeded_with_cleanup_failure
            { value = (); cleanup_failure } ->
          Log.Gate.error
            "binding audit append succeeded with descriptor settlement failure path=%s: %s"
            path
            (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
          Ok ()
        | Private_file_failed error -> Error (Audit_append_failed error)
        | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
          Error (Audit_append_failed_with_cleanup { error; cleanup_failure })
      with
      | Sys_error detail -> Error (Audit_io_failed detail)
      | Unix.Unix_error (code, fn, arg) ->
        Error (Audit_io_failed (unix_error_message path fn arg code)))

(* A mutation that reached the write may have replaced the bindings file
   even when it then reports an error, so every such attempt is announced. *)
let mutate_document ?still store ~decode ~empty ~encode ~decide =
  let reached_write = ref false in
  Fun.protect
    ~finally:(fun () ->
      if !reached_write then
        Gate_connector_announce.changed ~connector_id:store.connector_id)
  @@ fun () ->
  Cross_context_mutex.with_durable_lock store.mutation_lock (fun () ->
    match read_document_result store ~decode ~empty with
    | Error error -> Error (Mutation_read_failed error)
    | Ok original
      when not (Option.fold ~none:true ~some:(fun still -> still original) still) ->
      Error Mutation_superseded
    | Ok original ->
      (match decide original with
       | Error refusal -> Error (Mutation_refused refusal)
       | Ok (updated, audit_row, committed_value) ->
         reached_write := true;
         (match save_document_result store (encode updated) with
          | Error detail -> Error (Mutation_write_failed detail)
          | Ok () ->
            (match append_audit_row_result store audit_row with
             | Ok () -> Ok committed_value
             | Error audit_error ->
               let binding_rollback_error =
                 match save_document_result store (encode original) with
                 | Ok () -> None
                 | Error detail -> Some detail
               in
               Error
                 (Mutation_audit_failed
                    { audit_error; binding_rollback_error })))))

let mutate_bindings ?still store ~decide =
  mutate_document
    ?still
    store
    ~decode:normalize_bindings_json
    ~empty:[]
    ~encode:channel_map_json
    ~decide:(fun bindings ->
      Result.map
        (fun (updated, event, value) -> updated, audit_event_json store event, value)
        (decide bindings))

let binding_audit_event ~action ~channel_id ~keeper_name ~actor_name
    ~previous_keeper =
  {
    (* NDT-OK: audit wall-clock is operator-facing telemetry. This helper is
       called only by the decision callback inside the durable mutation. *)
    timestamp = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ());
    action;
    channel_id;
    keeper_name;
    actor_id = actor_name;
    actor_name;
    previous_keeper;
  }

let bind ?still store ~channel_id ~keeper_name ~actor_name =
  let channel_id = String.trim channel_id in
  let keeper_name = String.trim keeper_name in
  if String.equal channel_id "" then
    Error (Mutation_refused (Invalid_binding "channel_id is required"))
  else if String.equal keeper_name "" then
    Error (Mutation_refused (Invalid_binding "keeper_name is required"))
  else
    let still =
      Option.map
        (fun still bindings -> still (find_binding_by_channel_id bindings ~channel_id))
        still
    in
    mutate_bindings ?still store ~decide:(fun original_bindings ->
      let previous_keeper =
        match find_binding_by_channel_id original_bindings ~channel_id with
        | Some previous -> previous.keeper_name
        | None ->
          (* DET-OK: the audit wire contract represents no previous binding
             with an empty string; this does not affect the decision. *)
          ""
      in
      let updated_bindings =
        (({ channel_id; keeper_name } : binding)
         :: List.filter
              (fun (binding : binding) ->
                not (String.equal binding.channel_id channel_id))
              original_bindings)
        |> List.sort (fun (a : binding) (b : binding) ->
             String.compare a.channel_id b.channel_id)
      in
      let event =
        binding_audit_event ~action:"bind" ~channel_id ~keeper_name ~actor_name
          ~previous_keeper
      in
      Ok (updated_bindings, event, ()))

let unbind store ?expected_keeper_name ~channel_id ~actor_name () =
  let channel_id = String.trim channel_id in
  if String.equal channel_id "" then
    Error (Mutation_refused (Invalid_binding "channel_id is required"))
  else
    mutate_bindings store ~decide:(fun original_bindings ->
      match find_binding_by_channel_id original_bindings ~channel_id with
      | None -> Error Binding_missing
      | Some removed
        when (match expected_keeper_name with
              | Some expected -> not (String.equal expected removed.keeper_name)
              | None -> false) ->
        Error Binding_owner_changed
      | Some removed ->
        let updated_bindings =
          List.filter
            (fun (binding : binding) ->
              not (String.equal binding.channel_id channel_id))
            original_bindings
        in
        let event =
          binding_audit_event ~action:"unbind" ~channel_id
            ~keeper_name:removed.keeper_name ~actor_name
            ~previous_keeper:removed.keeper_name
        in
        Ok (updated_bindings, event, ()))

let read_recent_audit store ~limit =
  let path = store.binding_audit_read_path () in
  if limit <= 0 then
    []
  else
    match File_version_cache.Strict.find_regular audit_cache path with
    | Some cached when cached.covered_limit >= limit ->
      List.take limit cached.rows
    | Some _ | None ->
      if not (Sys.file_exists path) then (
        File_version_cache.Strict.forget audit_cache path;
        [])
      else
        let stamp = File_version_cache.Strict.stamp_regular audit_cache path in
        let fetch_limit = max 50 limit in
        let lines = Fs_compat.load_lines_rev_locked path in
        let rec select remaining rows lines =
          if remaining = 0 then List.rev rows
          else match lines with
          | [] -> List.rev rows
          | line :: rest ->
            let trimmed = String.trim line in
            let parsed =
              if String.equal trimmed "" then None
              else
                try Some (Yojson.Safe.from_string trimmed) with
                | Yojson.Json_error _ -> None in
            (match parsed with
             | None -> select remaining rows rest
             | Some row -> select (remaining - 1) (row :: rows) rest)
        in
        let rows = select fetch_limit [] lines in
        Option.iter
          (fun stamp ->
            File_version_cache.Strict.remember_regular audit_cache path stamp
              { covered_limit = fetch_limit; rows })
          stamp;
        List.take limit rows
