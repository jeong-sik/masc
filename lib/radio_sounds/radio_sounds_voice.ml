type t = string

let shortest_name = 8
let longest_name = 80
let most_bytes = 16 * 1024 * 1024

let character = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false

let of_string name = match Filename.chop_suffix_opt ~suffix:".mp3" name with
  | Some id
    when shortest_name <= String.length id && String.length id <= longest_name && String.for_all character id ->
    Some name
  | Some _ | None -> None

let fits name ~most (seen : Fs_compat.owned_regular_file_snapshot) =
  if 0 < seen.file_size && seen.file_size <= most then Ok ()
  else Error (Printf.sprintf "%s has %d bytes" name seen.file_size)

let found name snapshot ~most = function
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> Ok None
  | Ok (Some file) -> Result.map (fun () -> Some file) (fits name ~most (snapshot file))

let look ?single_link ~folder name =
  found name Fun.id ~most:most_bytes
    (Fs_compat.observe_owned_regular_file ?single_link ~owner_uid:(Unix.geteuid ()) ~ownership_root:folder
       (Filename.concat folder name))

let read ~folder name ~most =
  found name (fun (file : Fs_compat.owned_regular_file_contents) -> file.snapshot) ~most
    (Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true
       ~ownership_root:folder (Filename.concat folder name))

let save ~folder name sound =
  match Fs_compat.mkdir_p folder with
  | () -> Fs_compat.save_file_atomic_rename_only (Filename.concat folder name) sound
  | exception (Sys_error reason | Unix.Unix_error (_, reason, _)) -> Error reason

let master ~folder ~sha256 =
  let open Result.Syntax in
  let* digest = Radio_station.Text.sha256 sha256 in
  let path = Filename.concat folder (digest ^ ".mp3") in
  let* bytes = Radio_station.File.read path ~most:most_bytes in
  match bytes with
  | Some sound when String.equal Digestif.SHA256.(to_hex (digest_string sound)) digest -> Ok sound
  | None -> Error (path ^ " is missing")
  | Some _ -> Error (path ^ " differs from its approved recording")

let install ~folder name sound =
  let open Result.Syntax in
  let copy () = read ~folder name ~most:most_bytes in
  match copy () with
  | Ok (Some file) when String.equal file.content sound -> Ok file.snapshot
  | Ok (Some _ | None) | Error _ ->
    let* () = save ~folder name sound in
    let* after = copy () in
    match after with
    | Some file when String.equal file.content sound -> Ok file.snapshot
    | Some _ | None -> Error "the playback copy changed while it was installed"
