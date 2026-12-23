type tokens = { app_token : string; bot_token : string }

let token_key : Slack_app.token_kind -> string = function
  | Slack_app.App_token -> "app_token"
  | Slack_app.Bot_token -> "bot_token"

let read_token toml kind : (string, Slack_app.refusal) result =
  let key = token_key kind in
  (* Trimmed, so two app files whose tokens differ only by surrounding
     spaces count as the same token. *)
  match Otoml.find_opt toml Fun.id [ key ] with
  | None -> Error (Slack_app.Missing_token kind)
  | Some (Otoml.TomlString value) -> (
    match String.trim value with
    | "" -> Error (Slack_app.Missing_token kind)
    | trimmed -> Ok trimmed)
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
      | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Slack_app.Invalid_file (key ^ " must be a string"))

(* Otoml's messages quote the text they could not read, and a line of this
   file may be a token: [xoxb-…] alone on a line comes back as
   ["xoxb-…" is not a valid key]. Only the position leaves this function. *)
let parse_app_file content =
  match Otoml.Parser.from_string content with
  | toml -> Ok toml
  | exception Otoml.Parse_error (Some (line, column), _) ->
    Error (Slack_app.Invalid_file (Printf.sprintf "not TOML at line %d, character %d" line column))
  | exception Otoml.Parse_error (None, _) -> Error (Slack_app.Invalid_file "not TOML")
  | exception Otoml.Duplicate_key _ -> Error (Slack_app.Invalid_file "a key or table is repeated")
  (* Otoml converts numbers with [int_of_string] and friends, so an oversized
     number raises [Failure]. *)
  | exception Failure _ -> Error (Slack_app.Invalid_file "not TOML")

let read_saved_id toml =
  match Otoml.find_opt toml Fun.id [ "app_id" ] with
  | None -> Ok None
  | Some (Otoml.TomlString value) when not (String.equal (String.trim value) "") ->
    Ok (Some (String.trim value))
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _
      | Otoml.TomlInlineTable _ ) ->
    Error (Slack_app.Invalid_file "app_id must be a non-empty string")

let parse_assignment content =
  let open Result.Syntax in
  let* toml = parse_app_file content in
  let* app_token = read_token toml Slack_app.App_token in
  let* bot_token = read_token toml Slack_app.Bot_token in
  let* app_id = read_saved_id toml in
  Ok ({ app_token; bot_token }, app_id)

let read_assignment path =
  (* One rule for discovery, conflict checks and orphan cleanup. A stray
     FIFO must not stall the CRUD lock, and a link cannot reserve an app. *)
  let ownership_root = Filename.dirname path in
  match Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true ~ownership_root path with
  | Ok (Some file) -> parse_assignment file.content
  | Ok None | Error _ -> Error (Slack_app.Invalid_file "cannot read a regular Slack app file")

let read_app_file path = Result.map fst (read_assignment path)

let shares_a_token a b = String.equal a.app_token b.app_token || String.equal a.bot_token b.bot_token

type decision =
  | Refused of Slack_app.refusal
  | Starts of tokens

(* §3.3 step 1: before any network call. Two Keeper apps on one token both
   stay down. *)
let decide ?(reservations = []) files =
  let duplicate_id keeper_name =
    Option.bind (List.assoc_opt keeper_name reservations) (fun id ->
      List.find_opt
        (fun (other, held) -> not (String.equal other keeper_name) && String.equal held id)
        reservations)
  in
  let candidates =
    List.filter_map
      (fun (keeper_name, read) ->
         match read with
         | Ok tokens -> Some (keeper_name, tokens)
         | Error (_ : Slack_app.refusal) -> None)
      files
  in
  List.map
    (fun (keeper_name, read) ->
       match read with
       | Error refusal -> (keeper_name, Refused refusal)
       | Ok tokens -> (
         match
           List.find_opt
             (fun (other, other_tokens) ->
                (not (String.equal other keeper_name)) && shares_a_token tokens other_tokens)
             candidates
         with
         | Some (other, _) ->
           (keeper_name, Refused (Slack_app.Same_token_as { keeper_name = other }))
         | None ->
           match duplicate_id keeper_name with
           | Some (other, _) ->
             let detail = "the saved app ID is also assigned to Keeper " ^ other in
             keeper_name, Refused (Slack_app.Invalid_file detail)
           | None -> keeper_name, Starts tokens))
    files

type loaded = {
  decisions : (string * decision) list;
  reservations : (string * string) list;
  stray_files : string list;
}

let declared_keeper_names config =
  match Keeper_meta_store.keeper_names_result config with
  | Error detail -> Error ("Keeper names unread: " ^ detail)
  | Ok persisted ->
    Ok (List.sort_uniq String.compare (persisted @ Keeper_meta_store.configured_keeper_names config))

let load ~(config : Workspace.config) =
  let open Result.Syntax in
  let base_path = config.base_path in
  let dir = Slack_apps.apps_dir ~base_path in
  let* names =
    match Sys.readdir dir with
    | names -> Ok (Array.to_list names)
    | exception Sys_error detail ->
      (match Unix.lstat dir with
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
       | exception Unix.Unix_error _ -> Error ("Slack app folder unread: " ^ detail)
       | (_ : Unix.stats) -> Error ("Slack app folder unread: " ^ detail))
  in
  match names with
  | [] -> Ok { decisions = []; reservations = []; stray_files = [] }
  | _ :: _ ->
    let* keepers = declared_keeper_names config in
    let file_of keeper_name = Filename.basename (Slack_apps.app_file ~base_path ~keeper_name) in
    let files =
      List.filter_map
        (fun keeper_name ->
           if List.exists (String.equal (file_of keeper_name)) names then
             Some (keeper_name, read_assignment (Slack_apps.app_file ~base_path ~keeper_name))
           else None)
        keepers
    in
    let known = List.map (fun keeper_name -> file_of keeper_name) keepers in
    let stray_files = List.filter (fun name -> not (List.exists (String.equal name) known)) names in
    let reservations =
      List.filter_map
        (function
          | name, Ok (_, Some id) -> Some (name, id)
          | _, Ok (_, None) | _, Error _ -> None)
        files
    in
    let decisions =
      decide ~reservations (List.map (fun (name, file) -> name, Result.map fst file) files)
    in
    Ok { decisions; reservations; stray_files }

let read_apps_dir_entries ~base_path =
  let dir = Slack_apps.apps_dir ~base_path in
  Eio_guard.run_in_systhread ~label:"slack-apps-readdir" (fun () ->
    match Sys.readdir dir with
    | names -> Ok (Array.to_list names |> List.sort String.compare)
    | exception Sys_error detail ->
      (match Unix.lstat dir with
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
       | exception Unix.Unix_error _ -> Error ("Slack app folder unread: " ^ detail)
       | (_ : Unix.stats) -> Error ("Slack app folder unread: " ^ detail)))

type file_check =
  | Token_conflict of string
  | Other_reservations of (string * string) list

let check_files ~base_path ~except_keeper tokens =
  match
    Slack_apps.duplicate_bot_token_owner ~except_keeper ~bot_token:tokens.bot_token ()
  with
  | Some owner -> Ok (Token_conflict owner)
  | None ->
    let open Result.Syntax in
    let* names = read_apps_dir_entries ~base_path in
    let dir = Slack_apps.apps_dir ~base_path in
    let self_filename = Filename.basename (Slack_apps.app_file ~base_path ~keeper_name:except_keeper) in
    let rec inspect reservations = function
      | [] -> Other_reservations (List.rev reservations)
      | name :: rest ->
        match Filename.chop_suffix_opt ~suffix:".toml" name with
        | None -> inspect reservations rest
        | Some _ when String.equal name self_filename -> inspect reservations rest
        | Some other ->
          match read_assignment (Filename.concat dir name) with
          | Ok (pair, _) when shares_a_token tokens pair -> Token_conflict other
          | Ok (_, Some id) -> inspect ((other, id) :: reservations) rest
          | Ok (_, None) | Error _ -> inspect reservations rest
    in
    Ok (inspect [] names)

let format_app_file ~app_id ~app_token ~bot_token =
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ ("app_id", Otoml.TomlString app_id)
       ; ("app_token", Otoml.TomlString app_token)
       ; ("bot_token", Otoml.TomlString bot_token)
       ])

let ensure_apps_dir ~base_path =
  let dir = Slack_apps.apps_dir ~base_path in
  let parent = Filename.dirname dir in
  try
    Fs_compat.mkdir_p parent;
    Eio_guard.run_in_systhread ~label:"slack-apps-mkdir" (fun () ->
      (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let st = Unix.lstat dir in
      if st.Unix.st_kind <> Unix.S_DIR then
        Error ("Slack app directory path is not a directory: " ^ dir)
      else (
        Unix.chmod dir 0o700;
        Ok dir))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, fn, _) ->
    Error
      (Printf.sprintf "cannot prepare Slack apps directory (%s): %s" fn (Unix.error_message err))
  | Sys_error detail -> Error ("cannot prepare Slack apps directory: " ^ detail)

type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

let write_error_to_string = function
  | Write_before_rename detail | Write_after_rename detail -> detail

let write_app_file ~base_path ~keeper_name ~app_id ~app_token ~bot_token =
  match ensure_apps_dir ~base_path with
  | Error detail -> Error (Write_before_rename detail)
  | Ok _dir ->
    let path = Slack_apps.app_file ~base_path ~keeper_name in
    let content = format_app_file ~app_id ~app_token ~bot_token in
    match
      Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
        Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
        output_string oc content;
        flush oc)
    with
    | Ok () -> Ok ()
    | Error failure ->
      (match failure.exception_ with
       | Eio.Cancel.Cancelled _ ->
         Printexc.raise_with_backtrace failure.exception_ failure.backtrace
       | _ ->
         let detail = Fs_compat.atomic_replace_failure_to_string failure in
         (match failure.stage with
          | Fs_compat.Before_rename -> Error (Write_before_rename detail)
          | Fs_compat.After_rename -> Error (Write_after_rename detail)))

let fsync_dir_best_effort dir =
  try
    let fd = Unix.openfile dir [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () ->
         try Unix.fsync fd with
         | Unix.Unix_error _ -> ())
  with
  | Unix.Unix_error _ -> ()

let valid_keeper keeper_name =
  Result.is_ok (Keeper_id.Keeper_name.of_string keeper_name)
  && String.equal keeper_name (Common.safe_filename keeper_name)

let recognizable_app ~dir name =
  Result.is_ok (read_assignment (Filename.concat dir name))

module Directory = Fs_compat.Retention_directory

let with_apps_dir ~base_path ~missing f =
  (* Resolve only the workspace. No component below it may redirect the
     inventory or a deletion. *)
  let base_path = Eio_guard.run_in_systhread ~label:"slack-apps-base"
      (fun () -> Unix.realpath base_path) in
  let dir = Slack_apps.apps_dir ~base_path in
  Directory.with_root dir (f ~dir) |> Option.value ~default:missing

let orphan_apps ~(config : Workspace.config) =
  let open Result.Syntax in
  let base_path = config.base_path in
  try
    with_apps_dir ~base_path ~missing:(Ok []) (fun ~dir held ->
      let* declared = declared_keeper_names config in
      let orphan name =
        match Filename.chop_suffix_opt ~suffix:".toml" name with
        | Some keeper_name when valid_keeper keeper_name
                                && not (List.mem keeper_name declared)
                                && recognizable_app ~dir name -> Some (keeper_name, name)
        | None | Some _ -> None
      in
      Ok (Directory.names held |> List.sort String.compare |> List.filter_map orphan))
  with
  | Unix.Unix_error _ | Sys_error _ -> Error "cannot list Slack app files"

type removal = Keeper_app | Orphan_only
type deletion_error = Keeper_conflict | Names_unread | Delete_failed of string

let unlink_app_file ~base_path ~keeper_name ~removal =
  let removed = ref false in
  try
    let name = Filename.basename (Slack_apps.app_file ~base_path ~keeper_name) in
    with_apps_dir ~base_path ~missing:(Ok false) (fun ~dir held ->
      (* Require an exact spelling even on case-folding disks. *)
      if not (List.mem name (Directory.names held)) then Ok false
      else if removal = Orphan_only && not (recognizable_app ~dir name) then Ok false
      else if Directory.remove_regular_file held name then begin
        removed := true;
        Eio_guard.run_in_systhread ~label:"slack-apps-sync" (fun () -> fsync_dir_best_effort dir);
        Ok true
      end else Error (Delete_failed "cannot remove Slack app file"))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  (* A close failure after unlink must not leave the socket running. *)
  | (Unix.Unix_error _ | Sys_error _) when !removed -> Ok true
  | Unix.Unix_error (err, fn, _) ->
    Error (Delete_failed (Printf.sprintf "cannot delete Slack app file (%s): %s" fn (Unix.error_message err)))
  | Sys_error _ -> Error (Delete_failed "cannot delete Slack app file")

let delete_app_file ~(config : Workspace.config) ~keeper_name ~removal =
  let base_path = config.base_path in
  let remove () = unlink_app_file ~base_path ~keeper_name ~removal in
  if not (valid_keeper keeper_name) then Ok false
  else
    match removal with
    | Keeper_app -> remove ()
    | Orphan_only ->
      (* Exclude restoration between the membership check and the unlink.
         Release this lock before the caller joins the old controller. *)
      Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
        match Keeper_lifecycle_reservation.authorize ~base_path ~keeper_name () with
        | Error _ -> Error Keeper_conflict
        | Ok () ->
          match declared_keeper_names config with
          | Error _ -> Error Names_unread
          | Ok declared when List.mem keeper_name declared -> Error Keeper_conflict
          | Ok _ -> remove ())
