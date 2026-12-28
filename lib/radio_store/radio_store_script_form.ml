module Fields = Radio_store_fields
module Text = Radio_station.Text

open Result.Syntax

type target = { id : string; revision : int }

let target fields =
  let* id = Fields.need Fields.as_token "script_id" fields in
  let* revision = Fields.need Fields.as_whole "revision" fields in
  if revision > 0 then Ok { id; revision } else Error "Use a positive revision"

(* Unlike nullable record columns, optional tool arguments may be
   omitted but cannot be given the wrong JSON type, including null. *)
let optional read fields name =
  if List.mem_assoc name fields then Result.map Option.some (Fields.need read name fields)
  else Ok None

let spoken copy text =
  if not (String.is_valid_utf_8 text) || List.compare_length_with (Text.scalars text) 600 > 0 then
    Error "Use at most 600 characters"
  else
    let most = match copy with Radio_store_copy.Presents _ -> 600 | Answers _ | Reads _ -> 480 in
    Text.spoken ~most text
