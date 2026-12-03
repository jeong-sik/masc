type store =
  | Docker_daemon
  | Microvm of Keeper_microvm_backend.t

(* Docker's store is where a [sandbox_profile = "docker"] Keeper runs, and
   the catalog spells it the way the profile is spelt. *)
let docker_store_name = Keeper_sandbox_config.sandbox_profile_to_string Keeper_sandbox_config.Docker

let store_to_string = function
  | Docker_daemon -> docker_store_name
  | Microvm backend -> Keeper_microvm_backend.to_string backend

let store_of_string raw =
  if String.equal raw docker_store_name then Some Docker_daemon
  else Option.map (fun backend -> Microvm backend) (Keeper_microvm_backend.of_string raw)

type pinned = { reference : string }

type layout =
  { path : string list
  ; read_roots : string list
  }

type builds = (store * pinned) list

type entry =
  { name : string
  ; layout : layout
  ; promoted : builds
  }

type t =
  { active : entry list
  ; orphaned_builds : (string * builds) list
  }

let entries t = t.active
let orphaned_builds t = t.orphaned_builds

type parse_error =
  | Toml_syntax of string
  | Expected_table of { path : string list }
  | Unknown_key of { path : string list; key : string }
  | Invalid_name of string
  | Unknown_store of { image : string; store : string }
  | Missing_field of { path : string list; field : string }
  | Expected_string of { path : string list; field : string }
  | Invalid_reference of { path : string list; value : string }
  | Shipped_build of { name : string }
  | Host_name_without_build of { name : string }
  | Expected_string_list of { path : string list; field : string }
  | Invalid_layout_entry of
      { path : string list; field : string; value : string; problem : layout_problem }
  | Empty_path of { path : string list }

and layout_problem =
  | Not_absolute
  | Contains_colon
  | Contains_control_character
  | Ends_with_space

let layout_problem_to_string = function
  | Not_absolute -> "is not an absolute path"
  | Contains_colon -> "contains ':', which separates entries in the guest shim's config"
  | Contains_control_character -> "contains a control character"
  | Ends_with_space -> "ends with a space, which the guest shim drops from a line's last entry"

let dotted = function [] -> "the catalog" | path -> String.concat "." path

let parse_error_to_string = function
  | Toml_syntax detail -> "not TOML: " ^ detail
  | Expected_table { path } -> Printf.sprintf "%s is not a table" (dotted path)
  | Unknown_key { path; key } ->
    Printf.sprintf "%s has a key this catalog does not use: %s" (dotted path) key
  | Invalid_name name ->
    Printf.sprintf
      "%S is not an image name: lowercase letters and digits, in words joined \
       by single '-'"
      name
  | Unknown_store { image; store } ->
    Printf.sprintf
      "images.%s.%s is not an image store MASC runs (known: %s); a build goes \
       under [images.%s.<store>]"
      image store
      (String.concat ", " (docker_store_name :: Keeper_microvm_backend.valid_strings))
      image
  | Missing_field { path; field } -> Printf.sprintf "%s has no %s" (dotted path) field
  | Expected_string { path; field } ->
    Printf.sprintf "%s.%s is not a string" (dotted path) field
  | Invalid_reference { path; value } ->
    Printf.sprintf
      "%s.reference %S is not repository:tag (a tag after the last ':', \
       letters, digits, '.', '_', '-', '/', ':' only, not starting with '-')"
      (dotted path) value
  | Shipped_build { name } ->
    Printf.sprintf "shipped image %S contains a host build" name
  | Host_name_without_build { name } ->
    Printf.sprintf "host image %S has no build; names belong in the shipped catalog" name
  | Expected_string_list { path; field } ->
    Printf.sprintf "%s.%s is not a list of strings" (dotted path) field
  | Invalid_layout_entry { path; field; value; problem } ->
    Printf.sprintf "%s.%s entry %S %s" (dotted path) field value
      (layout_problem_to_string problem)
  | Empty_path { path } ->
    Printf.sprintf "%s.path is empty; the guest shim needs a PATH to run commands with"
      (dotted path)

open Result.Syntax

(* A catalog name is a recipe directory name under sandbox-images/, so the
   rule is the recipe loader's own: a buildable name is always promotable. *)
let valid_name = Keeper_sandbox_image_version.valid_name

let name_error ~field value =
  if valid_name value then None
  else
    Some
      (Printf.sprintf
         "%s %S is not an image catalog name (lowercase letters and digits, words \
          joined by single '-', such as base or ocaml). A Keeper names an image \
          from sandbox-images.toml; the catalog says which build that name is."
         field value)

(* [repository:tag], checked only as far as the value's two uses need: it is
   written between TOML quotes and passed as one argv word to an image
   store's CLI. So: no leading '-' (it would read as a flag), only characters
   that need no quoting, and a nonempty tag after the last ':' that holds no
   '/' (so a registry port is not taken for a tag). '@' is not allowed, which
   refuses a digest reference. Whether the image exists is the store's answer
   at promote, not this parser's. *)
let valid_reference value =
  let safe = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '_' | '-' | '/' | ':' -> true
    | _ -> false
  in
  match String.rindex_opt value ':' with
  | None -> false
  | Some colon ->
    let tag = String.sub value (colon + 1) (String.length value - colon - 1) in
    colon > 0
    && value.[0] <> '-'
    && String.length tag > 0
    && (not (String.contains tag '/'))
    && String.for_all safe value

let is_reference = valid_reference

let table ~path = function
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> Ok fields
  | Otoml.TomlString _
  | Otoml.TomlInteger _
  | Otoml.TomlFloat _
  | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _
  | Otoml.TomlArray _
  | Otoml.TomlTableArray _ -> Error (Expected_table { path })

(* Every key a table may carry is named by its reader; anything else is an
   error rather than ignored, so a misspelt field cannot read as absent. *)
let only_keys ~path ~allowed fields =
  match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
  | Some (key, _) -> Error (Unknown_key { path; key })
  | None -> Ok ()

let string_field ~path ~field fields =
  match List.assoc_opt field fields with
  | None -> Error (Missing_field { path; field })
  | Some (Otoml.TomlString value) -> Ok value
  | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _) | Some (Otoml.TomlBoolean _)
  | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
  | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
  | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error (Expected_string { path; field })

let reference_key = "reference"

let checked_pin ~path ~reference =
  if valid_reference reference then Ok { reference }
  else Error (Invalid_reference { path; value = reference })

(* A store table holds its tag and nothing else; [only_keys] refuses any
   other key. *)
let pinned ~path fields =
  let* () = only_keys ~path ~allowed:[ reference_key ] fields in
  let* reference = string_field ~path ~field:reference_key fields in
  checked_pin ~path ~reference

let images_key = "images"
let path_key = "path"
let read_roots_key = "read_roots"

(* The guest shim's config joins a list's entries with ':' on one line
   ([Keeper_sandbox_microvm_shim.shim_config_content]). An entry holding ':'
   would read back as two entries, and one holding a newline would add a line
   of its own, such as another key. The shim trims each line's value, so a
   space at the end of the last entry would be dropped without a word. *)
let layout_entry ~path ~field value =
  let problem =
    if String.length value = 0 || value.[0] <> '/' then Some Not_absolute
    else if String.contains value ':' then Some Contains_colon
    else if String.exists (fun c -> Char.code c < 0x20 || Char.code c = 0x7f) value
    then Some Contains_control_character
    else if value.[String.length value - 1] = ' ' then Some Ends_with_space
    else None
  in
  match problem with
  | None -> Ok value
  | Some problem -> Error (Invalid_layout_entry { path; field; value; problem })

let string_list_field ~path ~field fields =
  match List.assoc_opt field fields with
  | None -> Error (Missing_field { path; field })
  | Some (Otoml.TomlArray items) ->
    List.fold_left
      (fun acc item ->
         let* read = acc in
         match item with
         | Otoml.TomlString value ->
           let* value = layout_entry ~path ~field value in
           Ok (value :: read)
         | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
         | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
           Error (Expected_string_list { path; field }))
      (Ok []) items
    |> Result.map List.rev
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
  | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _)
  | Some (Otoml.TomlTableArray _) -> Error (Expected_string_list { path; field })

let checked_name name = if valid_name name then Ok () else Error (Invalid_name name)

(* A shipped name says where its image keeps its toolchain and nothing else.
   A store table there is a build, which belongs to the host file. *)
let shipped_entry (name, value) =
  let path = [ images_key; name ] in
  let* () = checked_name name in
  let* fields = table ~path value in
  let* () =
    match List.find_opt (fun (key, _) -> Option.is_some (store_of_string key)) fields with
    | Some _ -> Error (Shipped_build { name })
    | None -> only_keys ~path ~allowed:[ path_key; read_roots_key ] fields
  in
  let* search_path = string_list_field ~path ~field:path_key fields in
  let* read_roots = string_list_field ~path ~field:read_roots_key fields in
  if search_path = [] then Error (Empty_path { path })
  else Ok (name, { path = search_path; read_roots })

(* A host name holds only its builds. The image's layout is the shipped
   Dockerfile's, so the host file cannot restate it. *)
let host_entry (name, value) =
  let path = [ images_key; name ] in
  let* () = checked_name name in
  let* stores = table ~path value in
  let* promoted =
    List.fold_left
      (fun acc (store_name, store_value) ->
         let* read = acc in
         if List.mem store_name [ path_key; read_roots_key ]
         then Error (Unknown_key { path; key = store_name })
         else
           match store_of_string store_name with
           | None -> Error (Unknown_store { image = name; store = store_name })
           | Some store ->
             let path = path @ [ store_name ] in
             let* fields = table ~path store_value in
             let* pin = pinned ~path fields in
             Ok ((store, pin) :: read))
      (Ok []) stores
  in
  if promoted = [] then Error (Host_name_without_build { name })
  else Ok (name, List.rev promoted)

let parse_images read text =
  let* toml = Result.map_error (fun detail -> Toml_syntax detail) (Otoml.Parser.from_string_result text) in
  let* top = table ~path:[] toml in
  let* () = only_keys ~path:[] ~allowed:[ images_key ] top in
  match List.assoc_opt images_key top with
  | None -> Ok []
  | Some images ->
    let* named = table ~path:[ images_key ] images in
    let* entries =
      List.fold_left
        (fun acc field ->
           let* read_so_far = acc in
           let* entry = read field in
           Ok (entry :: read_so_far))
        (Ok []) named
    in
    Ok (List.rev entries)

type missing =
  | Unknown_image of { name : string; known : string list }
  | Not_built_on_host of { name : string; store : store }

let resolve t ~name ~store =
  match List.find_opt (fun entry -> String.equal entry.name name) t.active with
  | None -> Error (Unknown_image { name; known = List.map (fun entry -> entry.name) t.active })
  | Some entry ->
    (match List.assoc_opt store entry.promoted with
     | Some pin -> Ok pin
     | None -> Error (Not_built_on_host { name; store }))

let shipped_file_name = "sandbox-images.toml"
let file_name = "sandbox-image-builds.toml"

type load_error =
  | Unreadable of { path : string; detail : string }
  | Invalid of { path : string; error : parse_error }

let load_error_to_string = function
  | Unreadable { path; detail } -> Printf.sprintf "cannot read %s: %s" path detail
  | Invalid { path; error } -> Printf.sprintf "%s: %s" path (parse_error_to_string error)

type snapshot =
  | Absent
  | Read of string

(* Opening is the existence check, so a file removed between a check and the
   open cannot read as unreadable. *)
let read_snapshot path =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Absent
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | fd ->
    let ic = Unix.in_channel_of_descr fd in
    (match In_channel.input_all ic with
     | text ->
       close_in_noerr ic;
       Ok (Read text)
     | exception Sys_error detail ->
       close_in_noerr ic;
       Error detail)

let read_snapshot_for_load path =
  (* Only the immutable file observation crosses this boundary. Keep parsing
     and each caller's runtime/factory state on its original fiber. The save
     transaction below still reads and compares under its existing lock. *)
  Eio_guard.run_in_systhread ~label:"sandbox image catalog snapshot" (fun () ->
    Result.map_error (fun detail -> Unreadable { path; detail }) (read_snapshot path))

let catalog_path ~config_root = Filename.concat config_root file_name

let shipped_path = "config/sandbox-images.toml (shipped)"

let parse_shipped shipped =
  Result.map_error
    (fun error -> Invalid { path = shipped_path; error })
    (parse_images shipped_entry shipped)

let shipped_layouts ~shipped = parse_shipped shipped

let from_shipped_and_snapshot ~path ~shipped snapshot =
  let* names = parse_shipped shipped in
  let* host =
    match snapshot with
    | Absent -> Ok []
    | Read text ->
      Result.map_error (fun error -> Invalid { path; error }) (parse_images host_entry text)
  in
  let active, orphaned_builds =
    List.partition (fun (name, _) -> List.mem_assoc name names) host
  in
  Ok
    { active =
        List.map
          (fun (name, layout) ->
             { name
             ; layout
             ; promoted = Option.value ~default:[] (List.assoc_opt name active)
             })
          names
    ; orphaned_builds
    }

let parse ~shipped ~host = from_shipped_and_snapshot ~path:file_name ~shipped (Read host)

let load ~config_root ~shipped =
  let path = catalog_path ~config_root in
  let* snapshot = read_snapshot_for_load path in
  from_shipped_and_snapshot ~path ~shipped snapshot

let load_for_change ~config_root ~shipped =
  let path = catalog_path ~config_root in
  let* snapshot = read_snapshot_for_load path in
  let* catalog = from_shipped_and_snapshot ~path ~shipped snapshot in
  Ok (catalog, snapshot)

type change_error =
  | No_such_image of { name : string; known : string list }
  | Invalid_pin of parse_error

let change_error_to_string = function
  | No_such_image { name; known } ->
    Printf.sprintf "the catalog has no image %S (it has: %s)" name
      (match known with [] -> "none" | names -> String.concat ", " names)
  | Invalid_pin error -> parse_error_to_string error

let known_names t = List.map (fun entry -> entry.name) t.active

let change_entry t ~name f =
  match List.find_opt (fun entry -> String.equal entry.name name) t.active with
  | None -> Error (No_such_image { name; known = known_names t })
  | Some _ ->
    let rec replace = function
      | [] -> Ok []
      | entry :: rest when String.equal entry.name name ->
        let* promoted = f entry.promoted in
        Ok ({ entry with promoted } :: rest)
      | entry :: rest ->
        let* rest = replace rest in
        Ok (entry :: rest)
    in
    Result.map (fun active -> { t with active }) (replace t.active)

(* A store keeps its place in the list when its tag is replaced, so the
   file keeps its order across a promote. *)
let set_store store pin promoted =
  if List.mem_assoc store promoted
  then List.map (fun (s, p) -> if s = store then (s, pin) else (s, p)) promoted
  else promoted @ [ store, pin ]

let promote t ~name ~store ~reference =
  let path = [ images_key; name; store_to_string store ] in
  match checked_pin ~path ~reference with
  | Error error -> Error (Invalid_pin error)
  | Ok pin -> change_entry t ~name (fun promoted -> Ok (set_store store pin promoted))

let header =
  "# Builds this host promoted for each image store. The binary's shipped\n\
   # sandbox-images.toml supplies the image names. `masc sandbox-image promote`\n\
   # rewrites this file.\n"

let to_toml t =
  let buf = Buffer.create 512 in
  Buffer.add_string buf header;
  List.iter
    (fun (name, promoted) ->
       List.iter
         (fun (store, pin) ->
            Printf.bprintf buf "\n[%s.%s.%s]\n%s = \"%s\"\n" images_key name
              (store_to_string store) reference_key pin.reference)
         promoted)
    (List.map (fun entry -> entry.name, entry.promoted) t.active @ t.orphaned_builds);
  Buffer.contents buf

type save_error =
  | Changed_since_read of { path : string }
  | Unwritable of { path : string; detail : string }
  | Written_but_durability_unconfirmed of { path : string; detail : string }
  | Saved_but_unlock_failed of { path : string; detail : string }

let save_error_to_string = function
  | Changed_since_read { path } ->
    Printf.sprintf
      "%s changed after it was read; nothing was written, run the command again"
      path
  | Unwritable { path; detail } -> Printf.sprintf "cannot write %s: %s" path detail
  | Written_but_durability_unconfirmed { path; detail } ->
    Printf.sprintf
      "%s was renamed, but directory sync failed: %s; inspect the catalog before retrying"
      path detail
  | Saved_but_unlock_failed { path; detail } ->
    Printf.sprintf
      "%s was written, but its transaction lock could not be released: %s; inspect the catalog before retrying"
      path detail

(* The lock serializes the compare and atomic replacement across processes.
   A writer may calculate a change from an older snapshot outside the lock;
   once it acquires the lock, the byte comparison rejects that stale change. *)
let save_with ~write ~config_root ~expected t =
  let path = catalog_path ~config_root in
  let lock_path = path ^ ".lock" in
  let save_under_lock () =
    match read_snapshot path with
    | Error detail -> Error (Unwritable { path; detail })
    | Ok current when current <> expected -> Error (Changed_since_read { path })
    | Ok _ ->
      (match write path (to_toml t) with
       | Ok () -> Ok ()
       | Error failure ->
         let detail = Fs_compat.atomic_replace_failure_to_string failure in
         (match failure.stage with
          | Fs_compat.Before_rename -> Error (Unwritable { path; detail })
          | Fs_compat.After_rename ->
            Error (Written_but_durability_unconfirmed { path; detail })))
  in
  match File_lock_eio.with_durable_lock_observed ~lock_path save_under_lock with
  | File_lock_eio.Lock_not_acquired error ->
    Error (Unwritable { path; detail = File_lock_eio.durable_lock_error_to_string error })
  | File_lock_eio.Body_completed { value; release_error = None } -> value
  | File_lock_eio.Body_completed { value = Ok (); release_error = Some error } ->
    Error (Saved_but_unlock_failed
             { path; detail = File_lock_eio.durable_lock_error_to_string error })
  | File_lock_eio.Body_completed { value = Error primary; release_error = Some error } ->
    Log.Misc.error
      "sandbox image catalog lock release failed after catalog operation: %s"
      (File_lock_eio.durable_lock_error_to_string error);
    Error primary

let save = save_with ~write:Fs_compat.save_file_atomic_strict_staged

module For_testing = struct
  let save_with = save_with
end
