module Copy = Radio_store_copy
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

let input_length text =
  if not (String.is_valid_utf_8 text) || List.compare_length_with (Text.scalars text) 600 > 0 then
    Error "Use at most 600 characters"
  else Ok ()

let reply_limit = 480

let guest_words text =
  if not (String.is_valid_utf_8 text) || List.compare_length_with (Text.scalars text) reply_limit > 0 then
    Error "Use at most 480 characters for the answer"
  else Text.spoken ~most:reply_limit text

let aside ~words (cue : Radio_store_copy.aside) =
  if cue.at_ms < 0 then Error "Give a nonnegative start for the aside"
  else
    let left = reply_limit - List.length (Text.scalars words) in
    let+ says = Text.spoken ~most:left cue.says in
    { cue with says }

let spoken copy text =
  let* () = input_length text in
  let most = match copy with Radio_store_copy.Presents _ -> 600 | Answers _ | Reads _ -> reply_limit in
  Text.spoken ~most text

let private_note text = Text.plain ~most:2000 text

let reflection fields =
  let* () = Fields.only [ "voice_segment_id"; "observation"; "change" ] fields in
  let* raw = Radio_store_copy.reflection_of fields in
  let* heard = Text.sha256 raw.heard in
  let* observation = private_note raw.observation in
  let+ change = private_note raw.change in
  { Radio_store_copy.heard; observation; change }

type citation = Radio_store_date.t * Copy.citation

let reference fields =
  let check publisher date href fact make =
    let* publisher = Text.plain ~most:80 publisher in
    let* date = Text.plain ~most:10 date in
    let* day = Radio_store_date.of_string date in
    let* href = Text.plain ~most:400 href in
    let* url = Text.https_address href in
    if String.exists (function '<' | '>' | '\\' -> true | _ -> false) url then
      Error "Use the HTTPS address of the original report"
    else
      let+ fact = Text.plain ~most:240 fact in
      Some (day, make publisher date url fact) in
  let* value = Copy.citation_of fields in
  match value with
  | None -> Ok None
  | Some (Copy.Panel { publisher; published_on; url; fact }) ->
    check publisher published_on url fact (fun publisher published_on url fact ->
        Copy.Panel { publisher; published_on; url; fact })
  | Some (Copy.Checked { publisher; checked_on; url; fact }) ->
    check publisher checked_on url fact (fun publisher checked_on url fact ->
        Copy.Checked { publisher; checked_on; url; fact })

let citation ~today (day, source) =
  if Radio_store_date.compare day today > 0 then
    Error "The source date cannot be after today at the station"
  else Ok source

let eligible ~scripted ~inviting ~needs_report = function
  | Some (Copy.Checked _) when not scripted || inviting ->
    Error "A private source requires a scripted presenter line without a guest invitation"
  | Some (Copy.Panel _) when not needs_report ->
    Error "Use a panel report only for the opening question of a programme that checks sources"
  | (None | Some (Copy.Checked _)) when needs_report ->
    Error "This programme requires a panel report on the first question"
  | Some (Copy.Checked _ | Copy.Panel _) | None -> Ok ()

let listening_cue value = Text.spoken ~most:180 value
