open Result.Syntax

module type Kind = sig
  val noun : string
  val request_id_prefix : string
end

let hex_length = 64
let is_lower_hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')

let is_receipt_json_file name =
  (not (String.starts_with ~prefix:"." name))
  && Filename.check_suffix name ".json"
  && not (Filename.check_suffix name ".tmp.json")

module Make (Kind : Kind) = struct
  let invalid request_id detail =
    Error
      (Printf.sprintf "invalid patchbay %s request_id %S: %s" Kind.noun
         request_id detail)

  let hex_digest_of_request_id request_id =
    let prefix_len = String.length Kind.request_id_prefix in
    let expected_len = prefix_len + hex_length in
    if not (String.starts_with ~prefix:Kind.request_id_prefix request_id) then
      invalid request_id
        (Printf.sprintf "must start with %S" Kind.request_id_prefix)
    else if String.length request_id <> expected_len then
      invalid request_id
        (Printf.sprintf "expected %d chars, got %d" expected_len
           (String.length request_id))
    else
      let rec check i =
        if i >= expected_len then
          Ok (String.sub request_id prefix_len hex_length)
        else if is_lower_hex request_id.[i] then check (i + 1)
        else
          invalid request_id
            (Printf.sprintf "non-lowercase-hex char %C at index %d"
               request_id.[i] i)
      in
      check prefix_len

  let receipts_dir ~masc_dir =
    Filename.concat
      (Filename.concat masc_dir Masc_entry.(name Patchbay))
      (Kind.noun ^ "-receipts")

  let receipt_path ~masc_dir ~request_id =
    let* () = String_util.require_non_blank ~field:"masc_dir" masc_dir in
    let* hex = hex_digest_of_request_id request_id in
    Ok (Filename.concat (receipts_dir ~masc_dir) (hex ^ ".json"))

  let receipt_files ~masc_dir =
    let* () = String_util.require_non_blank ~field:"masc_dir" masc_dir in
    let dir = receipts_dir ~masc_dir in
    match Fs_compat.path_kind ~follow:false dir with
    | Fs_compat.Missing -> Ok []
    | Fs_compat.Other ->
      Error
        (Printf.sprintf "%s receipts path %S exists and is not a directory"
           Kind.noun dir)
    | Fs_compat.Directory ->
      let* entries =
        try Ok (Sys.readdir dir |> Array.to_list) with
        | Sys_error msg ->
          Error
            (Printf.sprintf "failed to read %s receipts dir %S: %s" Kind.noun
               dir msg)
      in
      Ok
        (entries
         |> List.filter is_receipt_json_file
         |> List.sort String.compare
         |> List.map (fun file ->
           file, Kind.request_id_prefix ^ Filename.chop_suffix file ".json"))
end
