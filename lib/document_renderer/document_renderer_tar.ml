type error =
  | Output_too_large of { bytes : int; limit : int }
  | Truncated_archive
  | Invalid_header of string
  | Bad_checksum of { name : string }
  | Unsupported_entry_type of { name : string; typeflag : char }
  | Invalid_path of string
  | Duplicate_entry of string
  | Disallowed_entry of string

let error_to_string = function
  | Output_too_large { bytes; limit } ->
    Printf.sprintf "tar output exceeds limit (%d > %d bytes)" bytes limit
  | Truncated_archive -> "tar archive is truncated"
  | Invalid_header detail -> "invalid tar header: " ^ detail
  | Bad_checksum { name } -> Printf.sprintf "invalid tar checksum for %S" name
  | Unsupported_entry_type { name; typeflag } ->
    Printf.sprintf
      "unsupported tar entry type %C for %S (regular files only)"
      typeflag
      name
  | Invalid_path path -> Printf.sprintf "invalid tar entry path %S" path
  | Duplicate_entry name -> Printf.sprintf "duplicate tar entry %S" name
  | Disallowed_entry name -> Printf.sprintf "disallowed tar entry %S" name
;;

let block_size = 512

let is_zero_block bytes offset =
  let stop = offset + block_size in
  let rec loop i =
    if i >= stop
    then true
    else if bytes.[i] <> '\000'
    then false
    else loop (i + 1)
  in
  loop offset
;;

let read_c_string bytes ~offset ~max_len =
  let stop = offset + max_len in
  let rec find_nul i =
    if i >= stop then stop else if bytes.[i] = '\000' then i else find_nul (i + 1)
  in
  let nul = find_nul offset in
  String.sub bytes offset (nul - offset)
;;

let parse_octal field =
  let len = String.length field in
  let rec skip_left i =
    if i < len && (field.[i] = ' ' || field.[i] = '\000')
    then skip_left (i + 1)
    else i
  in
  let start = skip_left 0 in
  let rec find_end i =
    if i < len && field.[i] <> ' ' && field.[i] <> '\000'
    then find_end (i + 1)
    else i
  in
  let stop = find_end start in
  let rec check_trailing i =
    if i >= len
    then true
    else if field.[i] = ' ' || field.[i] = '\000'
    then check_trailing (i + 1)
    else false
  in
  if start = stop
  then Ok 0
  else if not (check_trailing stop)
  then Error ("non-octal trailing bytes in " ^ String.escaped field)
  else (
    let rec loop i acc =
      if i >= stop
      then Ok acc
      else (
        let c = field.[i] in
        if c < '0' || c > '7'
        then Error ("invalid octal digit in " ^ String.escaped field)
        else (
          let digit = Char.code c - Char.code '0' in
          if acc > (max_int - digit) / 8
          then Error "octal integer overflow"
          else loop (i + 1) ((acc * 8) + digit)))
    in
    loop start 0)
;;

let header_checksums bytes offset =
  let unsigned = ref 0 in
  let signed = ref 0 in
  for i = 0 to block_size - 1 do
    let code =
      if i >= 148 && i < 156
      then Char.code ' '
      else Char.code bytes.[offset + i]
    in
    unsigned := !unsigned + code;
    let s = if code >= 128 then code - 256 else code in
    signed := !signed + s
  done;
  !unsigned, !signed
;;

let is_flat_safe_filename name =
  let len = String.length name in
  len > 0
  && (not (String.equal name "."))
  && (not (String.equal name ".."))
  && String.for_all
       (fun c ->
          let code = Char.code c in
          code >= 0x20
          && code <= 0x7e
          && c <> '/'
          && c <> '\\')
       name
;;

let round_up_block n =
  if n = 0 then 0 else ((n + block_size - 1) / block_size) * block_size
;;

let extract_closed ~allowed ~max_bytes archive =
  let total_len = String.length archive in
  if max_bytes < 0
  then Error (Invalid_header "max_bytes must be non-negative")
  else if total_len > max_bytes
  then Error (Output_too_large { bytes = total_len; limit = max_bytes })
  else if total_len = 0
  then Ok []
  else if total_len mod block_size <> 0
  then Error Truncated_archive
  else (
    let seen = Hashtbl.create 8 in
    let rec loop offset extracted_bytes acc =
      if offset = total_len
      then Ok (List.rev acc)
      else if offset + block_size > total_len
      then Error Truncated_archive
      else if is_zero_block archive offset
      then (
        let rec all_zero rest =
          if rest = total_len
          then true
          else if rest + block_size > total_len
          then false
          else if is_zero_block archive rest
          then all_zero (rest + block_size)
          else false
        in
        if all_zero (offset + block_size)
        then Ok (List.rev acc)
        else Error (Invalid_header "non-zero data after tar end-of-archive zero block"))
      else (
        let raw_name = read_c_string archive ~offset ~max_len:100 in
        let raw_prefix = read_c_string archive ~offset:(offset + 345) ~max_len:155 in
        let full_name =
          if String.equal raw_prefix "" then raw_name else raw_prefix ^ "/" ^ raw_name
        in
        let checksum_field = String.sub archive (offset + 148) 8 in
        match parse_octal checksum_field with
        | Error detail -> Error (Invalid_header detail)
        | Ok stored_sum ->
          let unsigned_sum, signed_sum = header_checksums archive offset in
          if stored_sum <> unsigned_sum && stored_sum <> signed_sum
          then Error (Bad_checksum { name = full_name })
          else (
            let typeflag = archive.[offset + 156] in
            if typeflag <> '0' && typeflag <> '\000'
            then Error (Unsupported_entry_type { name = full_name; typeflag })
            else if (not (String.equal raw_prefix "")) || not (is_flat_safe_filename raw_name)
            then Error (Invalid_path full_name)
            else if not (allowed raw_name)
            then Error (Disallowed_entry raw_name)
            else if Hashtbl.mem seen raw_name
            then Error (Duplicate_entry raw_name)
            else (
              let size_field = String.sub archive (offset + 124) 12 in
              match parse_octal size_field with
              | Error detail -> Error (Invalid_header detail)
              | Ok size ->
                let data_offset = offset + block_size in
                if size < 0 || size > total_len - data_offset
                then Error Truncated_archive
                else if size > max_bytes - extracted_bytes
                then Error (Output_too_large { bytes = extracted_bytes + size; limit = max_bytes })
                else (
                  let padded = round_up_block size in
                  if padded > total_len - data_offset
                  then Error Truncated_archive
                  else (
                    let payload = String.sub archive data_offset size in
                    Hashtbl.add seen raw_name ();
                    loop
                      (data_offset + padded)
                      (extracted_bytes + size)
                      ((raw_name, payload) :: acc))))))
    in
    loop 0 0 [])
;;

let write_octal buf ~offset ~width value =
  let formatted = Printf.sprintf "%0*o" (width - 1) value in
  if String.length formatted > width - 1
  then Error "tar header field overflow"
  else (
    Bytes.blit_string formatted 0 buf offset (String.length formatted);
    Bytes.set buf (offset + width - 1) '\000';
    Ok ())
;;

let is_export_safe_path name =
  let len = String.length name in
  if len = 0 || len > 100
  then false
  else if is_flat_safe_filename name
  then true
  else if String.starts_with ~prefix:"media/" name
  then (
    let rest = String.sub name 6 (len - 6) in
    is_flat_safe_filename rest)
  else false
;;

let write_tar_entries ~valid_name entries =
  let open Result.Syntax in
  let out = Buffer.create 2048 in
  let seen = Hashtbl.create 16 in
  let* () =
    List.fold_left
      (fun acc (name, payload) ->
         let* () = acc in
         if (not (valid_name name)) || String.length name > 100
         then Error (Printf.sprintf "invalid tar entry name %S" name)
         else if Hashtbl.mem seen name
         then Error (Printf.sprintf "duplicate tar entry %S" name)
         else (
           Hashtbl.add seen name ();
           let header = Bytes.make block_size '\000' in
           Bytes.blit_string name 0 header 0 (String.length name);
           let* () = write_octal header ~offset:100 ~width:8 0o644 in
           let* () = write_octal header ~offset:108 ~width:8 0 in
           let* () = write_octal header ~offset:116 ~width:8 0 in
           let* () = write_octal header ~offset:124 ~width:12 (String.length payload) in
           let* () = write_octal header ~offset:136 ~width:12 0 in
           Bytes.fill header 148 8 ' ';
           Bytes.set header 156 '0';
           Bytes.blit_string "ustar\000" 0 header 257 6;
           Bytes.blit_string "00" 0 header 263 2;
           let sum = ref 0 in
           for i = 0 to block_size - 1 do
             sum := !sum + Char.code (Bytes.get header i)
           done;
           let* () = write_octal header ~offset:148 ~width:7 !sum in
           Bytes.set header 155 ' ';
           Buffer.add_bytes out header;
           Buffer.add_string out payload;
           let rem = String.length payload mod block_size in
           if rem <> 0 then Buffer.add_string out (String.make (block_size - rem) '\000');
           Ok ()))
      (Ok ())
      entries
  in
  Buffer.add_string out (String.make (block_size * 2) '\000');
  Ok (Buffer.contents out)
;;

let create_tar entries = write_tar_entries ~valid_name:is_flat_safe_filename entries

let create_export_tar entries = write_tar_entries ~valid_name:is_export_safe_path entries
