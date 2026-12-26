include Keeper_types_profile_toml_parser

(* [Declaration_not_found] carries the keeper name that was asked for and
   [Unknown_deny_tool] the deny entries no descriptor offers the model. Both
   used to be silent: a missing declaration loaded as empty defaults and an
   unnamed deny entry logged a WARN row at turn setup while denying nothing
   (audit F386, F087). *)
type keeper_toml_error_kind =
  | Read_error
  | Parse_error
  | Profile_error
  | Invalid_name
  | Invalid_file_name
  | Declaration_not_found of string
  | Unknown_deny_tool of string list

type keeper_toml_load_error =
  { keeper_path : string
  ; failing_path : string
  ; kind : keeper_toml_error_kind
  ; detail : string
  }

let keeper_toml_error_kind_to_string = function
  | Read_error -> "read_error"
  | Parse_error -> "parse_error"
  | Profile_error -> "profile_error"
  | Invalid_name -> "invalid_name"
  | Invalid_file_name -> "invalid_file_name"
  | Declaration_not_found _ -> "declaration_not_found"
  | Unknown_deny_tool _ -> "unknown_deny_tool"
;;

let keeper_toml_load_error_to_string error =
  if String.equal error.keeper_path error.failing_path
  then Printf.sprintf "%s: %s" error.failing_path error.detail
  else
    Printf.sprintf
      "%s: profile dependency %s failed: %s"
      error.keeper_path
      error.failing_path
      error.detail
;;

(* The deny axis is by model-visible name, so the only names a deny entry can
   mean are the ones the descriptor spine projects to the model. Skipped when
   the profile denies nothing: the model-visible walk revalidates every
   descriptor's schema shape and is not free. *)
let unknown_deny_tools = function
  | [] -> []
  | tool_deny ->
    let model_visible_tool_names =
      Keeper_tool_descriptor.model_visible_descriptors ()
      |> List.concat_map Keeper_tool_descriptor.keeper_model_names
    in
    List.filter
      (fun name -> match Keeper_tool_deny.parse name with
        | Lane_addon _ -> false
        | Builtin name -> not (List.mem name model_visible_tool_names))
      tool_deny
;;

let load_profile_doc_content ~path content =
  let error kind detail =
    Error { keeper_path = path; failing_path = path; kind; detail }
  in
  match Keeper_toml_loader.parse_toml content with
  | Error detail -> error Parse_error detail
  | Ok doc ->
    (match profile_defaults_of_toml doc with
     | Error detail -> error Profile_error detail
     | Ok defaults ->
       (match unknown_deny_tools defaults.tool_deny with
        | [] -> Ok (doc, defaults)
        | unknown ->
          error
            (Unknown_deny_tool unknown)
            (Printf.sprintf
               "keeper.tools.deny names tools no descriptor offers the model: %s"
               (String.concat ", " unknown))))
;;

let keeper_toml_stem path = Filename.remove_extension (Filename.basename path)

let parse_keeper_toml_content ~(path : string) content
    : (string * keeper_profile_defaults, keeper_toml_load_error) result =
  match load_profile_doc_content ~path content with
  | Error _ as error -> error
  | Ok (doc, defaults) ->
    let name =
      match Keeper_toml_loader.toml_string_opt doc "keeper.name" with
      | Some n when n <> "" -> n
      | _ -> keeper_toml_stem path
    in
    if not (validate_name name) then
      Error
        { keeper_path = path
        ; failing_path = path
        ; kind = Invalid_name
        ; detail = Keeper_config_text.invalid_name_error name
        }
    else
      let id = Ids.Keeper_id.generate ~name ~path in
      Ok (name,
          { defaults with manifest_path = Some path
                        ; id = Some id })

let read_keeper_toml_content (path : string) =
  match Safe_ops.read_file_safe path with
  | Error detail ->
    Error
      { keeper_path = path
      ; failing_path = path
      ; kind = Read_error
      ; detail
      }
  | Ok content -> Ok content

type toml_file_stamp =
  { st_dev : int
  ; st_ino : int
  ; st_size : int
  ; st_mtime : float
  ; st_ctime : float
  ; st_perm : int
  ; st_uid : int
  ; st_gid : int
  }

let toml_file_stamp_equal (a : toml_file_stamp) (b : toml_file_stamp) =
  a.st_dev = b.st_dev
  && a.st_ino = b.st_ino
  && a.st_size = b.st_size
  && Float.equal a.st_mtime b.st_mtime
  && Float.equal a.st_ctime b.st_ctime
  && a.st_perm = b.st_perm
  && a.st_uid = b.st_uid
  && a.st_gid = b.st_gid

let toml_stat_stamp_opt (path : string) : toml_file_stamp option =
  match Unix.stat path with
  | { Unix.st_kind = Unix.S_REG; st_dev; st_ino; st_size; st_mtime; st_ctime; st_perm; st_uid; st_gid; _ } ->
    Some { st_dev; st_ino; st_size; st_mtime; st_ctime; st_perm; st_uid; st_gid }
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> None
  | exception Unix.Unix_error _ -> None

let toml_stamp_safe_to_cache (stamp : toml_file_stamp) (now : float) =
  now -. stamp.st_mtime >= 0.05 && now -. stamp.st_ctime >= 0.05

type parsed_toml_cache_entry =
  { content : string
  ; stamp : toml_file_stamp option
  ; parsed : string * keeper_profile_defaults
  }

let parsed_toml_cache_max_entries = 1024
let parsed_toml_cache : (string, parsed_toml_cache_entry) Hashtbl.t =
  Hashtbl.create 64
let parsed_toml_mu = Stdlib.Mutex.create ()

let inspect_keeper_toml_content_with_stamp ?stamp ~(path : string) content =
  let cached =
    Stdlib.Mutex.protect parsed_toml_mu (fun () ->
      match Hashtbl.find_opt parsed_toml_cache path with
      | Some entry when String.equal entry.content content ->
        (match stamp with
         | Some _ as next_stamp when entry.stamp <> next_stamp ->
           Hashtbl.replace parsed_toml_cache path { entry with stamp = next_stamp }
         | _ -> ());
        Some entry.parsed
      | Some _ | None -> None)
  in
  (match cached with
   | Some parsed -> Ok parsed
   | None ->
     (match parse_keeper_toml_content ~path content with
      | Error _ as error -> error
      | Ok parsed ->
        Stdlib.Mutex.protect parsed_toml_mu (fun () ->
          if Hashtbl.length parsed_toml_cache >= parsed_toml_cache_max_entries
             && not (Hashtbl.mem parsed_toml_cache path)
          then Hashtbl.reset parsed_toml_cache;
          Hashtbl.replace parsed_toml_cache path { content; stamp; parsed });
        Ok parsed))

let inspect_keeper_toml_content ~(path : string) content =
  inspect_keeper_toml_content_with_stamp ~path content

let inspect_keeper_toml (path : string) =
  let now = Unix.gettimeofday () in
  let stamp = toml_stat_stamp_opt path in
  let stat_hit =
    match stamp with
    | Some s when toml_stamp_safe_to_cache s now ->
      Stdlib.Mutex.protect parsed_toml_mu (fun () ->
        match Hashtbl.find_opt parsed_toml_cache path with
        | Some entry ->
          (match entry.stamp with
           | Some cached_stamp when toml_file_stamp_equal cached_stamp s ->
             Some entry.parsed
           | Some _ | None -> None)
        | None -> None)
    | Some _ | None -> None
  in
  match stat_hit with
  | Some parsed -> Ok parsed
  | None ->
    (match read_keeper_toml_content path with
     | Error _ as error -> error
     | Ok content ->
       let stamp_after = toml_stat_stamp_opt path in
       let verified_stamp =
         match stamp, stamp_after with
         | Some s1, Some s2
           when toml_stamp_safe_to_cache s1 now
                && toml_file_stamp_equal s1 s2
                && toml_stamp_safe_to_cache s2 (Unix.gettimeofday ()) ->
           Some s2
         | Some _, Some _ | Some _, None | None, Some _ | None, None -> None
       in
       inspect_keeper_toml_content_with_stamp ?stamp:verified_stamp ~path content)

let load_keeper_toml = inspect_keeper_toml

type keeper_toml_discovery =
  | Loaded of
      { keeper_name : Keeper_id.Keeper_name.t
      ; defaults : keeper_profile_defaults
      }
  | Invalid of
      { keeper_name : Keeper_id.Keeper_name.t
      ; error : keeper_toml_load_error
      }
  | Not_a_keeper of { error : keeper_toml_load_error }

let keeper_toml_discovery_name = function
  | Loaded { keeper_name; _ }
  | Invalid { keeper_name; _ } -> Some keeper_name
  | Not_a_keeper _ -> None

let logged_toml_discovery_error : (string * string, unit) Hashtbl.t = Hashtbl.create 8

(* Serializes the mem→add one-shot bookkeeping on both logged_* tables
   below: keeper fleet scans run on pool-domain fibers and OCaml 5 domains
   preempt without suspension points, so concurrent mem/add (and the
   Hashtbl resize it may trigger) is not cooperative-safe even though a
   duplicate warning itself would be harmless. Stdlib.Mutex, not
   Eio.Mutex: fleet scans also run before Eio_main.run and from non-Eio
   domains, where an Eio lock either silently skips or raises
   Non_eio_mutex_context (5ec4d5ff6b / #49900). *)
let logged_tables_mutex = Stdlib.Mutex.create ()

let log_toml_discovery_error_once ~file ~error =
  let key = (file, error) in
  let first =
    Stdlib.Mutex.protect logged_tables_mutex (fun () ->
      if Hashtbl.mem logged_toml_discovery_error key then false
      else (
        Hashtbl.add logged_toml_discovery_error key ();
        true))
  in
  if first then (
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ProfileLoadFailures)
      ~labels:
        [ ( "site"
          , Keeper_profile_load_failure_site.(to_label Toml_discovery_error) ) ]
      ();
    Log.Keeper.warn "toml_loader: invalid discovery retained for %s: %s" file error);
  first

let logged_missing_keepers_dir : (string, unit) Hashtbl.t = Hashtbl.create 4

type keeper_directory_error =
  | Directory_missing
  | Not_a_directory
  | Directory_unread of string

let keeper_directory_error_to_string ~dir = function
  | Directory_missing -> dir ^ ": no such directory"
  | Not_a_directory -> dir ^ ": not a directory"
  | Directory_unread detail -> detail

let keeper_toml_files (dir : string) : (string list, keeper_directory_error) result =
  match Unix.stat dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error Directory_missing
  | exception Unix.Unix_error (error, _, _) ->
    Error (Directory_unread (dir ^ ": " ^ Unix.error_message error))
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> Error Not_a_directory
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (match Sys.readdir dir with
     | exception Sys_error detail -> Error (Directory_unread detail)
     | names ->
       Ok
         (Array.to_list names
          |> List.filter (fun f -> Filename.check_suffix f ".toml")
          |> List.sort String.compare
          |> List.map (Filename.concat dir)))

let keeper_toml_paths (dir : string) : string list =
  match keeper_toml_files dir with
  | Ok paths -> paths
  | Error (Directory_unread detail) -> raise (Sys_error detail)
  | Error (Directory_missing | Not_a_directory) ->
    (* A missing keepers directory is a misconfiguration, not an empty
       roster: say so once per process instead of returning silence that
       downstream reports as zero keepers and missing declarations. *)
    let first =
      Stdlib.Mutex.protect logged_tables_mutex (fun () ->
        if Hashtbl.mem logged_missing_keepers_dir dir then false
        else (
          Hashtbl.add logged_missing_keepers_dir dir ();
          true))
    in
    if first then
      Log.Keeper.warn
        "toml_loader: keepers directory %s is missing or not a directory: \
         fleet scan finds zero keepers"
        dir;
    []

type keeper_toml_source =
  | Named_source of
      { path : string
      ; keeper_name : Keeper_id.Keeper_name.t
      ; contents : (string, keeper_toml_load_error) result
      }
  | Not_a_keeper_source of { path : string; reason : string }

let keeper_name_of_toml_path path =
  Keeper_id.Keeper_name.of_string (keeper_toml_stem path)

(* A file whose stem is not a Keeper name declares no Keeper, so [read] is not
   called. *)
let keeper_toml_source ~path read =
  match keeper_name_of_toml_path path with
  | Error reason -> Not_a_keeper_source { path; reason }
  | Ok keeper_name -> Named_source { path; keeper_name; contents = read () }

let read_keeper_toml_source path =
  keeper_toml_source ~path (fun () -> read_keeper_toml_content path)

let discover_keeper_toml_source (source : keeper_toml_source) : keeper_toml_discovery =
  let path =
    match source with
    | Named_source { path; _ } | Not_a_keeper_source { path; _ } -> path
  in
  let file = Filename.basename path in
  let logged error =
    let _emitted =
      log_toml_discovery_error_once ~file ~error:(keeper_toml_load_error_to_string error)
    in
    error
  in
  match source with
  | Not_a_keeper_source { path; reason } ->
    Not_a_keeper
      { error =
          logged
            { keeper_path = path
            ; failing_path = path
            ; kind = Invalid_file_name
            ; detail =
                "file name is not a Keeper name, so no Keeper runs from it (give the \
                 Keeper another name, or move the file out of this directory): "
                ^ reason
            }
      }
  | Named_source { path = _; keeper_name = file_name; contents } ->
    let invalid error = Invalid { keeper_name = file_name; error = logged error } in
    (match Result.bind contents (inspect_keeper_toml_content ~path) with
     | Ok (declared, defaults) ->
       (* The load checked [declared] with the same rule, so a refusal here
          is that load's own [Invalid_name]. *)
       (match Keeper_id.Keeper_name.of_string declared with
        | Ok keeper_name -> Loaded { keeper_name; defaults }
        | Error _ ->
          invalid
            { keeper_path = path
            ; failing_path = path
            ; kind = Invalid_name
            ; detail = Keeper_config_text.invalid_name_error declared
            })
     | Error error -> invalid error)

let discover_keeper_toml_path path =
  discover_keeper_toml_source (read_keeper_toml_source path)

let discover_keepers_toml_with_paths (dir : string)
    : (string * keeper_toml_discovery) list =
  keeper_toml_paths dir
  |> List.map (fun path -> path, discover_keeper_toml_path path)

let discover_keepers_toml dir =
  discover_keepers_toml_with_paths dir |> List.map snd
