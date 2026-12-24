module FC = Patchbay_first_class

type t = {
  id : FC.slug;
  name : string;
  description : string;
  instructions : string;
  goals : string list;
  required_identities : string list;
  checks : Keeper_group_check.t list;
}

type read_error =
  | Io_error of string
  | Invalid_toml of string
  | Invalid_schema of string

let read_error_to_string = function
  | Io_error msg -> "io_error: " ^ msg
  | Invalid_toml msg -> "invalid_toml: " ^ msg
  | Invalid_schema msg -> "invalid_schema: " ^ msg

type membership =
  | No_group
  | Member of t
  | Missing_group of FC.slug
  | Invalid_group_reference of string
  | Unreadable_group of FC.slug * read_error

let resolve_membership ~groups ~raw_group =
  match raw_group with
  | None -> No_group
  | Some raw -> (
      match FC.validate_slug raw with
      | Error _ -> Invalid_group_reference raw
      | Ok id -> (
          match Hashtbl.find_opt groups id with
          | None -> Missing_group id
          | Some (Ok group) -> Member group
          | Some (Error err) -> Unreadable_group (id, err)))

let toml_value_kind = function
  | Otoml.TomlString _ -> "string"
  | Otoml.TomlInteger _ -> "integer"
  | Otoml.TomlFloat _ -> "float"
  | Otoml.TomlBoolean _ -> "boolean"
  | Otoml.TomlOffsetDateTime _ -> "offset datetime"
  | Otoml.TomlLocalDateTime _ -> "local datetime"
  | Otoml.TomlLocalDate _ -> "local date"
  | Otoml.TomlLocalTime _ -> "local time"
  | Otoml.TomlArray _ -> "array"
  | Otoml.TomlTable _ -> "table"
  | Otoml.TomlInlineTable _ -> "inline table"
  | Otoml.TomlTableArray _ -> "array of tables"

let expect_string ~field = function
  | Otoml.TomlString value -> Ok value
  | ( Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be a string, got %s" field
              (toml_value_kind other)))

let expect_integer ~field = function
  | Otoml.TomlInteger value -> Ok value
  | ( Otoml.TomlString _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be an integer, got %s" field
              (toml_value_kind other)))

(* One list of ids, such as [[group].goals]: each entry trimmed, non-blank and
   named once. [field] is the key as a message names it, [noun] one entry. *)
let validate_id_list ~field ~noun raw_ids =
  let rec loop seen acc = function
    | [] -> Ok (List.rev acc)
    | raw :: rest ->
        let trimmed = String.trim raw in
        if String.equal trimmed "" then
          Error (Printf.sprintf "%s entries must be non-blank strings" field)
        else if List.exists (String.equal trimmed) seen then
          Error
            (Printf.sprintf "%s contains duplicate %s '%s'" field noun trimmed)
        else
          loop (trimmed :: seen) (trimmed :: acc) rest
  in
  loop [] [] raw_ids

let goals_field = "[group].goals"
let required_identities_field = "[requires].identity"

let validate_goals = validate_id_list ~field:goals_field ~noun:"goal id"

let validate_required_identities =
  validate_id_list ~field:required_identities_field ~noun:"identity id"

let expect_id_list ~field ~validate = function
  | Otoml.TomlArray items ->
      let rec collect idx acc = function
        | [] -> (
            match validate (List.rev acc) with
            | Ok ids -> Ok ids
            | Error msg -> Error (Invalid_schema msg))
        | item :: rest -> (
            match item with
            | Otoml.TomlString s -> collect (idx + 1) (s :: acc) rest
            | ( Otoml.TomlInteger _
              | Otoml.TomlFloat _
              | Otoml.TomlBoolean _
              | Otoml.TomlOffsetDateTime _
              | Otoml.TomlLocalDateTime _
              | Otoml.TomlLocalDate _
              | Otoml.TomlLocalTime _
              | Otoml.TomlArray _
              | Otoml.TomlTable _
              | Otoml.TomlInlineTable _
              | Otoml.TomlTableArray _ ) as other ->
                Error
                  (Invalid_schema
                     (Printf.sprintf "%s[%d] must be a string, got %s" field
                        idx (toml_value_kind other))))
      in
      collect 0 [] items
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be an array of strings, got %s" field
              (toml_value_kind other)))

let expect_table ~what = function
  | Otoml.TomlTable entries -> Ok entries
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be a table, got %s" what
              (toml_value_kind other)))

(* RFC production-template D2: [[requires]] names what a member should be
   connected to. It holds [identity] only; an empty table, or no table, asks
   for nothing. Which ids exist is a write-time check (the declarations live
   outside this library), so a file read here is not refused for naming an id
   a later release no longer ships. *)
let parse_requires_table entries =
  let rec walk identity = function
    | [] -> Ok (Option.value identity ~default:[])
    | (key, value) :: rest -> (
        match key with
        | "identity" -> (
            match identity with
            | Some _ -> Error (Invalid_schema "duplicate key [requires].identity")
            | None -> (
                match
                  expect_id_list ~field:required_identities_field
                    ~validate:validate_required_identities value
                with
                | Ok ids -> walk (Some ids) rest
                | Error _ as err -> err))
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "unknown key '%s' in [requires]" unknown)))
  in
  walk None entries

(* The words of one [[check.<name>]] table. Each value is read for its TOML
   type here; what the values may be is {!Keeper_group_check.make}'s rule,
   which a write through the GraphQL API applies too. *)
let parse_check_fields ~name entries =
  let table = Printf.sprintf "[check.%s]" name in
  let strings ~key value =
    expect_id_list ~field:(table ^ "." ^ key) ~validate:Result.ok value
  in
  let duplicate key = Error (Invalid_schema (Printf.sprintf "duplicate key %s.%s" table key)) in
  let rec walk runner harness timeout argv steps = function
    | [] -> (
        match (argv, steps) with
        | None, _ -> Error (Invalid_schema (Printf.sprintf "missing required key %s.argv" table))
        | _, None -> Error (Invalid_schema (Printf.sprintf "missing required key %s.steps" table))
        | Some argv, Some steps -> (
            match
              Keeper_group_check.make ~name ~runner ~harness_sha256:harness
                ~timeout_sec:timeout ~argv ~steps
            with
            | Ok check -> Ok check
            | Error reason -> Error (Invalid_schema reason)))
    | (key, value) :: rest -> (
        match key with
        | "runner" -> (
            match runner with
            | Some _ -> duplicate key
            | None -> (
                match expect_string ~field:(table ^ ".runner") value with
                | Ok v -> walk (Some v) harness timeout argv steps rest
                | Error _ as err -> err))
        | "harness_sha256" -> (
            match harness with
            | Some _ -> duplicate key
            | None -> (
                match expect_string ~field:(table ^ ".harness_sha256") value with
                | Ok v -> walk runner (Some v) timeout argv steps rest
                | Error _ as err -> err))
        | "timeout_sec" -> (
            match timeout with
            | Some _ -> duplicate key
            | None -> (
                match expect_integer ~field:(table ^ ".timeout_sec") value with
                | Ok v -> walk runner harness (Some v) argv steps rest
                | Error _ as err -> err))
        | "argv" -> (
            match argv with
            | Some _ -> duplicate key
            | None -> (
                match strings ~key value with
                | Ok v -> walk runner harness timeout (Some v) steps rest
                | Error _ as err -> err))
        | "steps" -> (
            match steps with
            | Some _ -> duplicate key
            | None -> (
                match strings ~key value with
                | Ok v -> walk runner harness timeout argv (Some v) rest
                | Error _ as err -> err))
        | unknown ->
            Error (Invalid_schema (Printf.sprintf "unknown key '%s' in %s" unknown table)))
  in
  walk None None None None None entries

(* RFC production-template D3: [[check.<name>]] tables, kept in file order.
   TOML itself refuses a table written twice; {!Keeper_group_check.validate_list}
   is the same rule for a list a write passes. *)
let parse_check_tables entries =
  let rec walk acc = function
    | [] -> (
        match Keeper_group_check.validate_list (List.rev acc) with
        | Ok checks -> Ok checks
        | Error reason -> Error (Invalid_schema reason))
    | (name, value) :: rest -> (
        match expect_table ~what:(Printf.sprintf "[check.%s]" name) value with
        | Error _ as err -> err
        | Ok fields -> (
            match parse_check_fields ~name fields with
            | Error _ as err -> err
            | Ok check -> walk (check :: acc) rest))
  in
  walk [] entries

let parse_group_table ~id entries =
  let rec walk name description instructions goals = function
    | [] -> (
        match name with
        | None -> Error (Invalid_schema "missing required key [group].name")
        | Some raw_name ->
            let trimmed_name = String.trim raw_name in
            if String.equal trimmed_name "" then
              Error (Invalid_schema "[group].name must not be blank")
            else
              Ok
                {
                  id;
                  name = trimmed_name;
                  description = Option.value description ~default:"";
                  instructions = Option.value instructions ~default:"";
                  goals = Option.value goals ~default:[];
                  required_identities = [];
                  checks = [];
                })
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            Error
              (Invalid_schema
                 "[group] must not declare 'id'; group id comes from the filename")
        | "name" -> (
            match name with
            | Some _ -> Error (Invalid_schema "duplicate key [group].name")
            | None -> (
                match expect_string ~field:"[group].name" value with
                | Ok v -> walk (Some v) description instructions goals rest
                | Error _ as err -> err))
        | "description" -> (
            match description with
            | Some _ ->
                Error (Invalid_schema "duplicate key [group].description")
            | None -> (
                match expect_string ~field:"[group].description" value with
                | Ok v -> walk name (Some v) instructions goals rest
                | Error _ as err -> err))
        | "instructions" -> (
            match instructions with
            | Some _ ->
                Error (Invalid_schema "duplicate key [group].instructions")
            | None -> (
                match expect_string ~field:"[group].instructions" value with
                | Ok v -> walk name description (Some v) goals rest
                | Error _ as err -> err))
        | "goals" -> (
            match goals with
            | Some _ -> Error (Invalid_schema "duplicate key [group].goals")
            | None -> (
                match
                  expect_id_list ~field:goals_field ~validate:validate_goals
                    value
                with
                | Ok v -> walk name description instructions (Some v) rest
                | Error _ as err -> err))
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "unknown key '%s' in [group]" unknown)))
  in
  walk None None None None entries

let parse_toml ~id content =
  match Otoml_strings.parse content with
  | Error msg -> Error (Invalid_toml msg)
  | Ok (Otoml.TomlTable pairs) -> (
      let rec split group requires check = function
        | [] -> Ok (group, requires, check)
        | ("group", value) :: rest -> (
            match group with
            | Some _ -> Error (Invalid_schema "duplicate [group] table")
            | None -> split (Some value) requires check rest)
        | ("requires", value) :: rest -> (
            match requires with
            | Some _ -> Error (Invalid_schema "duplicate [requires] table")
            | None -> split group (Some value) check rest)
        | ("check", value) :: rest -> (
            match check with
            | Some _ -> Error (Invalid_schema "duplicate [check] table")
            | None -> split group requires (Some value) rest)
        | (unexpected, _) :: _ ->
            Error
              (Invalid_schema
                 (Printf.sprintf
                    "unexpected top-level key '%s'; only [group], [requires] and [check.<name>] are allowed"
                    unexpected))
      in
      let checks_of = function
        | None -> Ok []
        | Some value -> (
            match expect_table ~what:"[check]" value with
            | Error _ as err -> err
            | Ok entries -> parse_check_tables entries)
      in
      match split None None None pairs with
      | Error _ as err -> err
      | Ok (None, _, _) -> Error (Invalid_schema "missing required [group] table")
      | Ok (Some group_value, requires_value, check_value) -> (
          match expect_table ~what:"[group]" group_value with
          | Error _ as err -> err
          | Ok entries -> (
              match parse_group_table ~id entries with
              | Error _ as err -> err
              | Ok group -> (
                  match checks_of check_value with
                  | Error _ as err -> err
                  | Ok checks ->
                  let group = { group with checks } in
                  match requires_value with
                  | None -> Ok group
                  | Some value -> (
                      match expect_table ~what:"[requires]" value with
                      | Error _ as err -> err
                      | Ok requires_entries -> (
                          match parse_requires_table requires_entries with
                          | Error _ as err -> err
                          | Ok required_identities ->
                              Ok { group with required_identities }))))))
  | Ok
      (( Otoml.TomlString _
       | Otoml.TomlInteger _
       | Otoml.TomlFloat _
       | Otoml.TomlBoolean _
       | Otoml.TomlOffsetDateTime _
       | Otoml.TomlLocalDateTime _
       | Otoml.TomlLocalDate _
       | Otoml.TomlLocalTime _
       | Otoml.TomlArray _
       | Otoml.TomlInlineTable _
       | Otoml.TomlTableArray _ ) as other) ->
      Error
        (Invalid_schema
           (Printf.sprintf "TOML root must be a table, got %s"
              (toml_value_kind other)))

let quote_toml_string s =
  let buf = Buffer.create (String.length s + 2) in
  Buffer.add_char buf '"';
  String.iter
    (fun ch ->
      match ch with
      | '\\' -> Buffer.add_string buf "\\\\"
      | '"' -> Buffer.add_string buf "\\\""
      | '\b' -> Buffer.add_string buf "\\b"
      | '\t' -> Buffer.add_string buf "\\t"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\012' -> Buffer.add_string buf "\\f"
      | '\r' -> Buffer.add_string buf "\\r"
      | c ->
          let code = Char.code c in
          if code < 0x20 || code = 0x7f then
            Buffer.add_string buf (Printf.sprintf "\\u%04x" code)
          else
            Buffer.add_char buf c)
    s;
  Buffer.add_char buf '"';
  Buffer.contents buf

let render_id_list ids = ids |> List.map quote_toml_string |> String.concat ", "

(* A definition with no runner or harness has no line for it, so it reads
   back as one with none. The name is quoted: a name may be shaped like
   a date ([2024-12-15]), and the TOML reader takes a bare key of that shape
   for a date and refuses the header. *)
let render_check (check : Keeper_group_check.t) =
  let optional key = function
    | None -> ""
    | Some value -> Printf.sprintf "%s = %s\n" key (quote_toml_string value)
  in
  let timeout =
    match check.timeout_sec with
    | None -> ""
    | Some seconds -> Printf.sprintf "timeout_sec = %d\n" seconds
  in
  Printf.sprintf "\n[check.%s]\n%s%s%sargv = [%s]\nsteps = [%s]\n"
    (quote_toml_string (FC.slug_to_string check.name))
    (optional "runner" check.runner)
    (optional "harness_sha256" check.harness_sha256)
    timeout
    (render_id_list check.argv)
    (render_id_list check.steps)

(* [[requires]] and [[check.<name>]] are written only when they hold
   something, so a group with neither keeps the file it had before the
   tables existed. *)
let to_toml_string (group : t) =
  let requires_rendered =
    match group.required_identities with
    | [] -> ""
    | ids -> Printf.sprintf "\n[requires]\nidentity = [%s]\n" (render_id_list ids)
  in
  Printf.sprintf
    "[group]\nname = %s\ndescription = %s\ninstructions = %s\ngoals = [%s]\n%s%s"
    (quote_toml_string group.name)
    (quote_toml_string group.description)
    (quote_toml_string group.instructions)
    (render_id_list group.goals)
    requires_rendered
    (String.concat "" (List.map render_check group.checks))

let groups_dir ~config_root = Filename.concat config_root "groups"

let group_file_path ~config_root ~id =
  Filename.concat (groups_dir ~config_root) (FC.slug_to_string id ^ ".toml")

(* The bytes of one group file, read the way every reader of a group reads
   them: [Ok None] only when nothing is at the path, [Error] for anything
   that is not a regular file or cannot be read. A caller that also needs the
   text (its revision, the file it replaces) reads here and parses with
   {!parse_toml}, so its values and its text come from one read. *)
let read_one ~config_root ~id =
  let path = group_file_path ~config_root ~id in
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then
        Ok None
      else
        Error
          (Io_error
             (Printf.sprintf "stat %s: %s" path (Unix.error_message code)))
  | st ->
      if st.Unix.st_kind <> Unix.S_REG then
        Error (Io_error (Printf.sprintf "%s is not a regular file" path))
      else (
        match Fs_compat.load_file path with
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then
              Ok None
            else
              Error
                (Io_error
                   (Printf.sprintf "read %s: %s" path (Unix.error_message code)))
        | exception Sys_error msg -> (
            match Unix.lstat path with
            | exception Unix.Unix_error (code, _, _) when code = Unix.ENOENT ->
                Ok None
            | exception Unix.Unix_error (code, _, _) ->
                Error
                  (Io_error
                     (Printf.sprintf "stat %s: %s" path
                        (Unix.error_message code)))
            | _ -> Error (Io_error msg))
        | content -> Ok (Some content))

type group_file_version = {
  dev : int;
  ino : int;
  size : int;
  mtime : float;
  ctime : float;
  perm : int;
  uid : int;
  gid : int;
}

let lstat_group_regular path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; _ } as st ->
      Some
        {
          dev = st.Unix.st_dev;
          ino = st.Unix.st_ino;
          size = st.Unix.st_size;
          mtime = st.Unix.st_mtime;
          ctime = st.Unix.st_ctime;
          perm = st.Unix.st_perm;
          uid = st.Unix.st_uid;
          gid = st.Unix.st_gid;
        }
  | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ }
    ->
      None
  | exception Unix.Unix_error _ -> None

let same_group_file_version a b =
  a.dev = b.dev
  && a.ino = b.ino
  && a.size = b.size
  && Float.equal a.mtime b.mtime
  && Float.equal a.ctime b.ctime
  && a.perm = b.perm
  && a.uid = b.uid
  && a.gid = b.gid

type cached_group = {
  version : group_file_version;
  group : t;
}

let group_cache_max_entries = 256
let group_cache_mu = Stdlib.Mutex.create ()
let group_cache : (string, cached_group) Hashtbl.t = Hashtbl.create 16
let group_cache_gen = Atomic.make 0

let forget_cached_group path =
  Stdlib.Mutex.protect group_cache_mu (fun () ->
      Atomic.incr group_cache_gen;
      Hashtbl.remove group_cache path)

let drop_cached_group path =
  Stdlib.Mutex.protect group_cache_mu (fun () -> Hashtbl.remove group_cache path)

let load_one ~config_root ~id =
  let path = group_file_path ~config_root ~id in
  let cached =
    match lstat_group_regular path with
    | None -> None
    | Some current ->
        Stdlib.Mutex.protect group_cache_mu (fun () ->
            match Hashtbl.find_opt group_cache path with
            | Some entry
              when same_group_file_version entry.version current
                   && FC.compare_slug entry.group.id id = 0 ->
                Some entry.group
            | Some _ | None -> None)
  in
  match cached with
  | Some group -> Ok (Some group)
  | None -> (
      let gen_before = Atomic.get group_cache_gen in
      let before = lstat_group_regular path in
      match read_one ~config_root ~id with
      | Ok None ->
          drop_cached_group path;
          Ok None
      | Ok (Some content) -> (
          match parse_toml ~id content with
          | Ok group ->
              (match before with
              | Some v_before
                when Int.equal (Atomic.get group_cache_gen) gen_before -> (
                  match lstat_group_regular path with
                  | Some v_after when same_group_file_version v_before v_after
                    ->
                      Stdlib.Mutex.protect group_cache_mu (fun () ->
                          if Int.equal (Atomic.get group_cache_gen) gen_before
                          then (
                            if
                              (not (Hashtbl.mem group_cache path))
                              && Hashtbl.length group_cache
                                 >= group_cache_max_entries
                            then Hashtbl.clear group_cache;
                            Hashtbl.replace group_cache path
                              { version = v_after; group }))
                  | Some _ | None -> drop_cached_group path)
              | Some _ | None -> drop_cached_group path);
              Ok (Some group)
          | Error _ as err ->
              drop_cached_group path;
              err)
      | Error _ as err ->
          drop_cached_group path;
          err)

(* [resolve_membership] stays the one judge of the five states. This reads
   the one file the reference can name into the table that judge takes: a
   file that does not exist leaves the table empty. *)
let load_membership ~config_root ~raw_group =
  let groups = Hashtbl.create 1 in
  (match Option.map FC.validate_slug raw_group with
  | None | Some (Error _) -> ()
  | Some (Ok id) -> (
      match load_one ~config_root ~id with
      | Ok None -> ()
      | Ok (Some group) -> Hashtbl.replace groups id (Ok group)
      | Error err -> Hashtbl.replace groups id (Error err)));
  resolve_membership ~groups ~raw_group

(* [resolve_membership] judges a [keeper.group] the file already holds. A
   write that stores one judges the text it is about to store here: Patchbay
   delivers a group's cables through the group file, so an id that names no
   readable file is a membership that never fires. *)
type stored_group_error =
  | Not_a_group_id of string
  | No_group_file of FC.slug
  | Unreadable_group_file of FC.slug * read_error

let stored_group_error_to_string = function
  | Not_a_group_id reason -> reason
  | No_group_file id ->
      Printf.sprintf "group '%s' has no group file; create the group first"
        (FC.slug_to_string id)
  | Unreadable_group_file (id, err) ->
      Printf.sprintf "group '%s' cannot be read: %s" (FC.slug_to_string id)
        (read_error_to_string err)

let resolve_stored_group ~config_root raw =
  match FC.validate_slug raw with
  | Error reason -> Error (Not_a_group_id reason)
  | Ok id -> (
      match load_one ~config_root ~id with
      | Ok (Some _) -> Ok id
      | Ok None -> Error (No_group_file id)
      | Error err -> Error (Unreadable_group_file (id, err)))

type 'a held = { value : 'a; release_error : string option }

let with_group_config_lock ~base_path f : (_ held, string) result =
  let lock_path = Config_dir_resolver.config_patch_lock_path ~base_path in
  let lock_dir = Filename.dirname lock_path in
  match Fs_compat.mkdir_p lock_dir with
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "mkdir %s: %s" lock_dir (Unix.error_message code))
  | exception Sys_error msg -> Error msg
  | () -> (
      match File_lock_eio.with_durable_lock_observed ~lock_path f with
      | File_lock_eio.Lock_not_acquired err ->
          Error (File_lock_eio.durable_lock_error_to_string err)
      | File_lock_eio.Body_completed { value; release_error } ->
          Ok
            {
              value;
              release_error =
                Option.map File_lock_eio.durable_lock_error_to_string
                  release_error;
            })

type directory_scan = {
  groups : (FC.slug * (t, read_error) result) list;
  invalid_files : (string * string) list;
  dir_error : string option;
}

let strip_toml_suffix name =
  if Filename.check_suffix name ".toml" then
    Some (Filename.chop_suffix name ".toml")
  else
    None

let scan_dir ~config_root =
  let dir = groups_dir ~config_root in
  match Sys.readdir dir with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then
        { groups = []; invalid_files = []; dir_error = None }
      else
        {
          groups = [];
          invalid_files = [];
          dir_error =
            Some
              (Printf.sprintf "readdir %s: %s" dir (Unix.error_message code));
        }
  | exception Sys_error msg -> (
      match Unix.lstat dir with
      | exception Unix.Unix_error (code, _, _) when code = Unix.ENOENT ->
          { groups = []; invalid_files = []; dir_error = None }
      | exception Unix.Unix_error (code, _, _) ->
          {
            groups = [];
            invalid_files = [];
            dir_error =
              Some
                (Printf.sprintf "stat %s: %s" dir (Unix.error_message code));
          }
      | _ -> { groups = []; invalid_files = []; dir_error = Some msg })
  | entries ->
      let groups_acc = ref [] in
      let invalid_acc = ref [] in
      Array.iter
        (fun filename ->
          match strip_toml_suffix filename with
          | None -> ()
          | Some stem -> (
              match FC.validate_slug stem with
              | Error reason -> invalid_acc := (filename, reason) :: !invalid_acc
              | Ok id -> (
                  match load_one ~config_root ~id with
                  | Ok None -> ()
                  | Ok (Some group) -> groups_acc := (id, Ok group) :: !groups_acc
                  | Error err -> groups_acc := (id, Error err) :: !groups_acc)))
        entries;
      {
        groups =
          List.sort (fun (a, _) (b, _) -> FC.compare_slug a b) !groups_acc;
        invalid_files =
          List.sort (fun (a, _) (b, _) -> String.compare a b) !invalid_acc;
        dir_error = None;
      }

let prepare_group_file ~config_root (group : t) =
  let trimmed_name = String.trim group.name in
  if String.equal trimmed_name "" then
    Error "[group].name must not be blank"
  else
    match validate_goals group.goals with
    | Error _ as err -> err
    | Ok normalized_goals -> (
      match validate_required_identities group.required_identities with
      | Error _ as err -> err
      | Ok normalized_identities -> (
      match Keeper_group_check.validate_list group.checks with
      | Error _ as err -> err
      | Ok _ -> (
        let normalized =
          {
            group with
            name = trimmed_name;
            goals = normalized_goals;
            required_identities = normalized_identities;
          }
        in
        let contents = to_toml_string normalized in
        (* The reader judges the text before anything is written. A value the
           record holds but TOML cannot carry, such as bytes that are not
           UTF-8, would otherwise save and leave the group unreadable, and
           every Keeper in it without its instructions. The reader's message
           quotes those bytes, so it is escaped: it goes back to the caller
           in a JSON response. *)
        match parse_toml ~id:group.id contents with
        | Error err ->
            Error
              (Printf.sprintf
                 "the group file would not read back, so it was not written: %s"
                 (String.escaped (read_error_to_string err)))
        | Ok _ -> (
            let dir = groups_dir ~config_root in
            match Fs_compat.mkdir_p dir with
            | exception Unix.Unix_error (code, _, _) ->
                Error
                  (Printf.sprintf "mkdir %s: %s" dir (Unix.error_message code))
            | exception Sys_error msg -> Error msg
            | () -> Ok (group_file_path ~config_root ~id:group.id, contents)))))

let save_atomic ~config_root group =
  match prepare_group_file ~config_root group with
  | Error _ as err -> err
  | Ok (path, contents) ->
      forget_cached_group path;
      Fun.protect
        ~finally:(fun () -> forget_cached_group path)
        (fun () -> Fs_compat.save_file_atomic path contents)

type create_error =
  | Write_refused of string
  | Created_sync_failed of string

let create_atomic ~config_root group =
  match prepare_group_file ~config_root group with
  | Error reason -> Error (Write_refused reason)
  | Ok (path, contents) ->
      forget_cached_group path;
      Fun.protect
        ~finally:(fun () -> forget_cached_group path)
        (fun () ->
          match Fs_compat.create_file_atomic_staged path contents with
          | Ok () -> Ok ()
          | Error
              {
                stage = Before_rename;
                exception_ = Unix.Unix_error (code, _, _);
                _;
              }
            when code = Unix.EEXIST ->
              Error
                (Write_refused
                   (Printf.sprintf
                      "Group %s already exists. Refresh the group list."
                      (FC.slug_to_string group.id)))
          | Error ({ stage = Before_rename; _ } as failure) ->
              Error
                (Write_refused (Fs_compat.atomic_replace_failure_to_string failure))
          | Error ({ stage = After_rename; _ } as failure) ->
              Error
                (Created_sync_failed
                   (Fs_compat.atomic_replace_failure_to_string failure)))

type delete_error =
  | Group_not_found of FC.slug
  | Group_has_members of { id : FC.slug; members : string list }
  | Delete_io_error of string

let delete_error_to_string = function
  | Group_not_found id ->
      Printf.sprintf "group '%s' not found" (FC.slug_to_string id)
  | Group_has_members { id; members } ->
      Printf.sprintf "group '%s' is still referenced by: %s"
        (FC.slug_to_string id) (String.concat ", " members)
  | Delete_io_error msg -> "delete_io_error: " ^ msg

let delete_group ~config_root ~referenced_by ~id =
  match referenced_by with
  | _ :: _ ->
      Error
        (Group_has_members
           { id; members = List.sort_uniq String.compare referenced_by })
  | [] -> (
      let path = group_file_path ~config_root ~id in
      forget_cached_group path;
      Fun.protect
        ~finally:(fun () -> forget_cached_group path)
        (fun () ->
          match Unix.unlink path with
          | () -> Ok ()
          | exception Unix.Unix_error (code, _, _) ->
              if code = Unix.ENOENT then Error (Group_not_found id)
              else
                Error
                  (Delete_io_error
                     (Printf.sprintf "unlink %s: %s" path
                        (Unix.error_message code)))))
