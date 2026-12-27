open Json_decode_fields
open Result.Syntax

type t = {
  revision : string;
  ask_id : string;
  max_reply_bytes : int;
  offset : int;
  total : int option;
}

let start ~instance ~ask_id marker =
  let* _ = object_fields ~context:"study_pages" ~required:["revision"] marker in
  let* revision = required_nonempty_string_field marker "revision" in
  let* package = required_object_field instance "package" in
  let* resources = required_object_field package "resources" in
  let* max_reply_bytes = required_nonnegative_int_field resources "max_reply_bytes" in
  if max_reply_bytes = 0 then Error "the study worker cannot return a page"
  else if String.trim revision = "" || not (String.is_valid_utf_8 revision) then
    Error "invalid study revision"
  else Ok { revision; ask_id; max_reply_bytes; offset = 0; total = None }

let kind = "study_page"

let arguments t =
  `Assoc [ "kind", `String kind; "revision", `String t.revision;
           "ask_id", `String t.ask_id; "offset", `Int t.offset ]

type chunk = { data : string; next : t option }

let decode t json =
  let* answer = required_string_field json "kind" in
  if String.equal answer "study_changed" then Error "the study record changed during the read"
  else if String.equal answer "study_unavailable" then Error "the study record is unavailable"
  else if not (String.equal answer kind) then Error "expected a study page"
  else
    let* _ = object_fields ~context:"study page"
        ~required:["kind"; "revision"; "ask_id"; "offset"; "bytes"; "data_base64"]
        ~optional:["io.github.jeong-sik/masc.observation-effect"] json in
    let* revision = required_string_field json "revision" in
    let* ask_id = required_string_field json "ask_id" in
    let* offset = required_nonnegative_int_field json "offset" in
    let* total = required_nonnegative_int_field json "bytes" in
    let* encoded = required_nonempty_string_field json "data_base64" in
    if not (String.equal revision t.revision && String.equal ask_id t.ask_id) then
      Error "the study page belongs to a different record"
    else if offset <> t.offset || offset >= total || total > Sys.max_string_length
            || Option.exists ((<>) total) t.total then
      Error "inconsistent study page range"
    else if String.length encoded > t.max_reply_bytes then
      Error "the study page exceeds the worker's reply limit"
    else
      match Base64.decode encoded with
      | Ok data when String.length data > 0 && String.length data <= total - offset
                     && String.equal (Base64.encode_string data) encoded ->
          let offset = offset + String.length data in
          let next = if offset = total then None else Some { t with total = Some total; offset } in
          Ok { data; next }
      | Ok _ | Error _ -> Error "invalid study page data"
