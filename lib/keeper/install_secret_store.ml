(* RFC a-secret-goes-only-where-its-reader-is, layer 3: the server's own
   secrets for this installation. The place sits beside .masc/secrets, not
   inside it: files under .masc/secrets are projected into Docker Keepers,
   and the config root is mounted into Docker and microVM Keepers. *)

type record =
  | Hive_registry
  | Hive_usage
  | Hive_cdn
[@@deriving enumerate]

let all_records = all_of_record

let record_name = function
  | Hive_registry -> "hive_registry"
  | Hive_usage -> "hive_usage"
  | Hive_cdn -> "hive_cdn"
;;

let record_of_name name =
  List.find_opt (fun record -> String.equal (record_name record) name) all_records
;;

let dirname = "install-secrets"
let refs_table = "records"
let masc_dir ~base_path = Common.masc_dir_from_base_path ~base_path
let place ~base_path = Filename.concat (masc_dir ~base_path) dirname
let record_path ~base_path record = Filename.concat (place ~base_path) (record_name record)
let refs_path ~base_path = Filename.concat (place ~base_path) Keeper_secret_ref.refs_file_name

(* Permission bits for the group and for others. *)
let shared_permission_bits = 0o077

type source =
  | Local of Fs_compat.owned_regular_file_snapshot
  | One_password of Keeper_secret_ref.One_password_ref.t

type read =
  | Value of
      { value : string
      ; source : source
      }
  | Not_configured of
      { record : record
      ; place : string
      }
  | Read_failed of
      { record : record
      ; place : string
      ; reason : string
      }

(* The parent chain from .masc down is checked too, so a linked
   install-secrets folder is refused like a linked file. *)
let owned_read ~base_path path =
  Fs_compat.load_owned_regular_file_with_snapshot
    ~owner_uid:(Unix.geteuid ())
    ~single_link:true
    ~ownership_root:(masc_dir ~base_path)
    path
  |> Result.map_error (fun err ->
    Printf.sprintf "%s: %s" path (Fs_compat.owned_regular_file_read_error_to_string err))
;;

let load_refs ~base_path =
  let path = refs_path ~base_path in
  match owned_read ~base_path path with
  | Error _ as err -> err
  | Ok None -> Ok []
  | Ok (Some { Fs_compat.content; snapshot = _ }) ->
    (match Keeper_secret_ref.parse_refs_table ~table:refs_table ~file:path content with
     | Error _ as err -> err
     | Ok refs ->
       let rec typed acc = function
         | [] -> Ok (List.rev acc)
         | (name, reference) :: rest ->
           (match record_of_name name with
            | Some record -> typed ((record, reference) :: acc) rest
            | None ->
              Error
                (Printf.sprintf
                   "[%s] %s in %s is not a record of the install store"
                   refs_table
                   name
                   path))
       in
       typed [] refs)
;;

(* Visible ASCII runs from '!' to '~'. A value goes into an HTTP header, where
   a space, a line break, a control byte or a byte past ASCII would end the
   header or break it. *)
let first_visible = '!'
let last_visible = '~'
let visible_ascii c = Char.compare c first_visible >= 0 && Char.compare c last_visible <= 0

(* [shown] names where the value came from. A reason never holds the value. *)
let checked ~record ~place ~failed ~shown ~source value =
  if String.equal value ""
  then Not_configured { record; place }
  else if String.for_all visible_ascii value
  then Value { value; source }
  else
    failed
      (Printf.sprintf
         "%s holds a space, a line break, a control character or a byte past ASCII; a \
          value is visible ASCII only"
         shown)
;;

let local ~record ~place ~failed ~path ({ content; snapshot } : Fs_compat.owned_regular_file_contents) =
  if snapshot.Fs_compat.permissions land shared_permission_bits <> 0
  then failed (Printf.sprintf "%s may be read by other users; chmod 600 it" path)
  else
    checked ~record ~place ~failed ~shown:path ~source:(Local snapshot)
      (Secret_text.strip_one_final_newline content)
;;

let reread_hint = "the masc server reads references when it starts"

let referenced ~record ~place ~failed reference =
  let shown = Keeper_secret_ref.One_password_ref.to_string reference in
  match Keeper_secret_ref.lookup ~root:place ~name:(record_name record) reference with
  | Keeper_secret_ref.Value value ->
    checked ~record ~place ~failed ~shown ~source:(One_password reference) value
  | Keeper_secret_ref.Not_read ->
    failed (Printf.sprintf "%s has not been read; %s" shown reread_hint)
  | Keeper_secret_ref.Read_failed reason ->
    failed (Printf.sprintf "%s could not be read: %s; %s" shown reason reread_hint)
;;

let read ~base_path record =
  let place = place ~base_path in
  let failed reason = Read_failed { record; place; reason } in
  match load_refs ~base_path with
  | Error reason -> failed reason
  | Ok refs ->
    let path = record_path ~base_path record in
    (match owned_read ~base_path path, List.assoc_opt record refs with
     | Error reason, (Some _ | None) -> failed reason
     | Ok (Some _), Some _ ->
       failed
         (Printf.sprintf
            "%s is both a file and a reference in %s; keep one"
            (record_name record)
            (refs_path ~base_path))
     | Ok None, None -> Not_configured { record; place }
     | Ok (Some contents), None -> local ~record ~place ~failed ~path contents
     | Ok None, Some reference -> referenced ~record ~place ~failed reference)
;;

(* [read] refuses a record whose file is there or is refused, whatever op
   would answer, so op is not run for it. *)
let file_absent ~base_path record =
  match owned_read ~base_path (record_path ~base_path record) with
  | Ok None -> true
  | Ok (Some _) | Error _ -> false
;;

let read_refs_at_start ~base_path ~on_read =
  Result.map
    (fun refs ->
       let readable = List.filter (fun (record, _) -> file_absent ~base_path record) refs in
       Keeper_secret_ref.read_scopes
         ~base_path
         ~secrets_dir:(Filename.concat (masc_dir ~base_path) Keeper_secret_projection.secrets_dirname)
         ~on_read
         [ place ~base_path, List.map (fun (record, reference) -> record_name record, reference) readable ])
    (load_refs ~base_path)
;;

let redaction_files ~base_path = List.map (record_path ~base_path) all_records
