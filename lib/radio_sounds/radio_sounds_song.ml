let ( let* ) = Result.bind

let kinds =
  [ ".mp3", "audio/mpeg"; ".m4a", "audio/mp4"; ".flac", "audio/flac"; ".wav", "audio/wav"; ".ogg", "audio/ogg";
    ".opus", "audio/opus"; ".aac", "audio/aac" ]

let kind path = List.assoc_opt (String.lowercase_ascii (Filename.extension path)) kinds

type t = {
  root : string;
  path : string;
  kind : string;
  seen : Fs_compat.owned_regular_file_snapshot;
}

let most_bytes = 128 * 1024 * 1024
let another = "it is another file now"

let there = function
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> Error "it is not there"
  | Ok (Some found) -> Ok found

let range ~root path ~first ~bytes : (Fs_compat.owned_regular_file_range, string) result =
  there (Fs_compat.load_owned_regular_file_range ~ownership_root:root ~offset:first ~max_bytes:bytes path)

(* The whole file goes through the digest, so its size is looked at first. *)
let has_contents ~root path (seen : Fs_compat.owned_regular_file_snapshot) = function
  | None -> Ok ()
  | Some wanted ->
    let* (whole : Fs_compat.owned_regular_file_range_digest) =
      there (Fs_compat.load_owned_regular_file_range_with_sha256 ~ownership_root:root ~offset:0 ~max_bytes:0 path) in
    if not (Fs_compat.equal_owned_regular_file_snapshot whole.snapshot seen) then Error another
    else if String.equal whole.sha256 wanted then Ok ()
    else Error "it has other contents"

let look ~folder path ~sha256 =
  let* kind = Option.to_result (kind path) ~none:"no browser plays such a file" in
  let* root =
    match Unix.realpath folder with
    | root -> Ok root
    | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error) in
  let* found = range ~root path ~first:0 ~bytes:0 in
  let size = found.snapshot.file_size in
  if size = 0 || size > most_bytes then Error (Printf.sprintf "it has %d bytes" size)
  else
    Result.map (fun () -> { root; path; kind; seen = found.snapshot })
      (has_contents ~root path found.snapshot sha256)

let read { root; path; seen; _ } ~first ~past =
  if first < 0 || past <= first || past > seen.file_size then Error "the file has no such part"
  else
    let* found = range ~root path ~first ~bytes:(past - first) in
    if Fs_compat.equal_owned_regular_file_snapshot found.snapshot seen then Ok found.content else Error another
