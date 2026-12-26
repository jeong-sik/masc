(* A file is named by the lowercase hex of its digest, which is a single path
   segment, so [load] cannot read outside [dir]. *)
let path_of ~dir sha256 = Filename.concat dir (Agent_core_sha256.to_hex sha256)
let frames_dir ~dir = Filename.concat dir "frames"

type load_error =
  | Missing_artifact of string
  | Hash_mismatch of string
  | Read_failed of string

let load_error_to_string = function
  | Missing_artifact path -> "Vision_artifact_store.load: not found: " ^ path
  | Hash_mismatch path -> "Vision_artifact_store.load: content hash mismatch for " ^ path
  | Read_failed detail -> "Vision_artifact_store.load: read failed: " ^ detail

let load_from_path (path : string) sha256 : (string, load_error) result =
  try
    (* Use typed OS failures to distinguish an absent reference from a denied
       or broken store. The actual read retains Fs_compat's path checks. *)
    (* See Missing_artifact below: stat probes existence; metadata is unused. *)
    ignore (Unix.stat path);
    let bytes = Fs_compat.load_file path in
    if Agent_core_sha256.equal (Agent_core_sha256.digest_string bytes) sha256 then Ok bytes
    else Error (Hash_mismatch path)
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Error (Missing_artifact path)
  | Unix.Unix_error (error, operation, _) ->
      Error (Read_failed (operation ^ ": " ^ Unix.error_message error))
  | Sys_error detail ->
      (* The file can disappear between the first stat and the read, whose
         filesystem adapter may report Sys_error rather than Unix_error.
         Recheck with typed OS errors; never classify from message text. *)
      (try
         (* See the ENOENT branch below: only continued existence is needed. *)
         ignore (Unix.stat path);
         Error (Read_failed detail)
       with
       | Unix.Unix_error (Unix.ENOENT, _, _) -> Error (Missing_artifact path)
       | Unix.Unix_error (error, operation, _) ->
           Error (Read_failed (operation ^ ": " ^ Unix.error_message error))
       | Sys_error recheck_detail -> Error (Read_failed recheck_detail))
  | End_of_file -> Error (Read_failed "unexpected end of file while reading artifact")

let load ~dir sha256 : (string, load_error) result =
  let primary_path = path_of ~dir sha256 in
  let frame_path = path_of ~dir:(frames_dir ~dir) sha256 in
  match load_from_path primary_path sha256 with
  | Ok bytes -> Ok bytes
  | Error (Missing_artifact _) ->
      (match load_from_path frame_path sha256 with
       | Ok bytes -> Ok bytes
       | Error (Missing_artifact _) -> Error (Missing_artifact primary_path)
       | Error (Hash_mismatch _ | Read_failed _) as e -> e)
  | Error (Hash_mismatch _ | Read_failed _ as primary_error) ->
      (match load_from_path frame_path sha256 with
       | Ok bytes ->
           Log.Misc.warn
             "vision: root artifact %s is unreadable; using verified frame copy"
             primary_path;
           Ok bytes
       | Error _ -> Error primary_error)
