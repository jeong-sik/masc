module Keeper_name = struct
  type t = string

  (* A keeper name is a filesystem component: .masc/keepers/<name>/ and
     .masc/playground/<name>/ are directories. POSIX NAME_MAX is 255 bytes and
     every filesystem this runs on enforces it, so a longer name is not a
     keeper with an awkward name — it is a keeper whose directories cannot be
     created. [Trace_id] below already bounds itself at 64 for the same reason;
     this is the same rule applied to the other name that becomes a path.

     128 leaves room for the [keeper-<name>-agent] spelling (13 more bytes)
     and for the suffixes
     stores append, while sitting far above what names are: the longest of the
     14 on this machine is 24 bytes. *)
  let max_length = 128

  (* The name is also a directory, and a file system that does not tell case
     apart (APFS as installed) gives [Foo] and [foo] one directory. A capital
     letter is refused, not lowered: lowering would make the name mean a
     Keeper other than the one written. [Authz_types.Account_home_namespace]
     refuses capitals for the same reason. *)
  let first_capital s =
    Seq.find_map
      (fun (index, byte) ->
         match byte with
         | 'A' .. 'Z' -> Some index
         | _ -> None)
      (String.to_seqi s)
  ;;

  (* Folders masc keeps where every Keeper has a folder of its own name. A
     Keeper of such a name would have the whole folder for its own, and its
     removal would take what the folder holds of others. Each name is read
     from the module that makes the folder, and none has a capital letter. *)
  let folders_beside_keepers =
    [ ( Filename.concat Common.masc_dirname Common.keepers_runtime_dirname
      , Common.keepers_root_store_dirnames )
    ; Playground_paths.all_playgrounds_prefix, [ Playground_paths.docker_dirname ]
    ; ( Filename.concat Common.masc_dirname Common.secrets_dirname
      , [ Common.shared_secrets_dirname
        ; Common.webhook_grants_dirname
        ; Common.webhook_installation_keys_dirname
        ] )
    ; "<remote_root>", Sandbox_tenancy.host_global_dirnames
    ]
  ;;

  let of_string s =
    if not (Safe_identifier.is_portable_name s)
    then Error (Safe_identifier.portable_name_error ~field:"keeper_name")
    else (
      match
        ( first_capital s
        , List.find_opt (fun (_, names) -> List.mem s names) folders_beside_keepers )
      with
      | Some index, _ ->
        Error
          (Printf.sprintf
             "keeper_name must be lowercase: capital letter at byte %d. The name \
              becomes a directory, and a file system that does not tell case \
              apart gives two names that differ only in case one directory"
             index)
      | None, Some (parent, _) ->
        Error
          (Printf.sprintf
             "keeper_name %S is taken: the folder %s/%s is not one Keeper's"
             s
             parent
             s)
      | None, None ->
        if Keeper_runtime_root_entry.names_a_root_file s
        then
          Error
            (Printf.sprintf
               "keeper_name %S reads as a file .masc/keepers holds for another \
                Keeper"
               s)
        else if String.length s > max_length
        then
          Error
            (Printf.sprintf
               "keeper_name length %d exceeds %d: the name becomes a filesystem \
                component"
               (String.length s)
               max_length)
        else Ok s)
  ;;

  let to_string s = s
  let equal = String.equal
  let compare = String.compare
end

let is_valid_trace_id s =
    let len = String.length s in
    len > 0 && len <= 64 &&
    let rec check i =
      if i = len then true
      else
        let c = s.[i] in
        match c with
        | 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_' -> check (i + 1)
        | _ -> false
    in check 0
;;

(* Bounded preview for id validation error messages — these ids
   originate from external requests / config / JSON; full dump risks
   log spam on bad input. *)
let preview_id_max_bytes = 32

let preview_id s =
  if String.length s <= preview_id_max_bytes then s
  else
    Printf.sprintf
      "%s… (%d bytes total)"
      (String_util.utf8_prefix ~max_bytes:preview_id_max_bytes s)
      (String.length s)
;;

module Trace_id = struct
  type t = string
  let is_valid s =
    s <> "." && s <> ".." && is_valid_trace_id s
  let of_string s =
    if is_valid s then Ok s
    else (
      (* Branch on specific failure so operators see which constraint
         rejected the input rather than the bare label.  Order matches
         [is_valid]'s short-circuit evaluation. *)
      let reason =
        if String.equal s "." then "reserved name '.'"
        else if String.equal s ".." then "reserved name '..'"
        else if String.length s = 0 then "empty string"
        else if String.length s > 64
        then Printf.sprintf "length %d exceeds 64" (String.length s)
        else "contains characters outside [A-Za-z0-9_-]"
      in
      Error (Printf.sprintf "Invalid trace_id %S: %s" (preview_id s) reason))
  let to_string s = s
  let equal = String.equal
end

module Task_id = struct
  type t = string

  let of_string s =
    match Validation.Task_id.validate s with
    | Ok task_id -> Ok (Validation.Task_id.to_string task_id)
    | Error reason -> Error reason
  ;;

  let to_string s = s
  let equal = String.equal
end

module Uid = struct
  (** Stable unique identifier for a keeper, assigned once and never changed.
      Format: "keeper-<uuidv4>" (44 chars total).
      Uses [Uuidm.v4_gen] with a non-yielding [Stdlib.Mutex]-protected RNG so
      UID generation works safely both inside Eio fibers and outside Eio
      contexts (systhreads, startup, and tests). *)

  type t = string

  let prefix = "keeper-"

  let rng = Random.State.make_self_init ()
  let rng_mutex = Stdlib.Mutex.create ()
  let with_rng f = Stdlib.Mutex.protect rng_mutex (fun () -> f rng)

  let generate () =
    let uuid = with_rng (fun r -> Uuidm.v4_gen r ()) in
    prefix ^ Uuidm.to_string uuid

  let is_valid s =
    let plen = String.length prefix in
    String.length s = plen + 36
    && String.starts_with ~prefix s
    && (let uuid_str = String.sub s plen 36 in
        match Uuidm.of_string uuid_str with
        | Some _ -> true
        | None -> false)

  let of_string s =
    if is_valid s then Ok s
    else Error (Printf.sprintf "Invalid keeper uid format: '%s'" s)

  let to_string s = s
  let equal = String.equal
  let compare = String.compare
end

module For_testing = struct
  let unsafe_trace_id_of_string s = s
end

(** Polymorphic variants for use in keeper_meta without depending on a
    specific JSON library.  Callers wrap/unwrap at the boundary. *)
let uid_to_yojson s = `String s

let uid_of_yojson : [ `String of string | `Null ] -> (Uid.t, string) result =
  function
  | `String s ->
      (match Uid.of_string s with
       | Ok t -> Ok t
       | Error e -> Error e)
  | `Null -> Error "Expected non-null string for Keeper_id.Uid (received null)"
