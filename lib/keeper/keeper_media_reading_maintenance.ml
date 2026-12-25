(* The reference sweep of stored media readings; the rules are in the .mli.
   Liveness comes from Tool_blob_maintenance's typed scan instead of a text
   search. *)

open Result.Syntax
module Sweep = Multimodal.Reference_sweep

type error = Sweep.error
type report = Sweep.report

let error_to_string = Sweep.error_to_string ~store:"media reading store"
let record_suffix = ".json"
let sha256_hex_length = 64

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

(* Mirrors Keeper_media_reading.record_path: "<kind>-<sha>-<reading-key>.json".
   The suffix binds the MIME, source length and reader identity. The digest is
   the attachment's, as its history [Stored] source names it. *)
let record_digest name =
  let strip_prefix prefix value =
    if String.starts_with ~prefix value
    then
      Some
        (String.sub value (String.length prefix) (String.length value - String.length prefix))
    else None
  in
  let after_kind =
    match strip_prefix "audio-" name with
    | Some rest -> Some rest
    | None -> strip_prefix "document-" name
  in
  match after_kind with
  | None -> None
  | Some rest ->
    if String.length rest > sha256_hex_length + 1 + String.length record_suffix
       && String.for_all is_lower_hex (String.sub rest 0 sha256_hex_length)
       && rest.[sha256_hex_length] = '-'
       && String.ends_with ~suffix:record_suffix rest
    then Some (String.sub rest 0 sha256_hex_length)
    else None
;;

let is_record_name name = Option.is_some (record_digest name)

let keeper_dirs ~masc_dir =
  let root = Filename.concat masc_dir Keeper_media_reading.store_dirname in
  let* present = Sweep.root_is_directory root in
  if not present
  then Ok []
  else (
    match Sys.readdir root with
    | exception Sys_error detail -> Error (Sweep.Invalid_store_root { dir = root; detail })
    | names ->
      Ok
        (Array.to_list names
         |> List.sort String.compare
         |> List.map (Filename.concat root)
         (* A symlinked keeper directory is kept in the list so [run] reports
            it as a rejected root instead of the listing skipping it. *)
         |> List.filter (fun path ->
           match Unix.lstat path with
           | stat ->
             (match stat.Unix.st_kind with
              | Unix.S_DIR | Unix.S_LNK -> true
              | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> false)
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
           (* Unreadable: [run] reports it with the reason. *)
           | exception Unix.Unix_error _ -> true)))
;;

let run ~live ~dir =
  Sweep.run
    ~snapshot:"reading-candidates.json"
    ~is_entry:is_record_name
    ~is_live:(fun name ->
      Ok
        (match record_digest name with
         | Some sha256 -> Tool_blob_maintenance.holds_history_media live ~sha256
         | None -> false))
    ~dir
;;
