(** Observability_redact — redact sensitive data for observability fields.

    Truncation plus structural secret redaction. Every tool call remains
    observable; tool names never decide whether evidence exists.

    The pattern layer (secret-shaped prefixes, PEM blocks, sensitive JSON
    keys) lives in [Secret_patterns] — a leaf library shared with the
    [masc_log] sink — and is delegated to below so the pattern list has a
    single source of truth. *)

let default_max_len = 200

let redact_patterns = Secret_patterns.redact_text

let redact_text (s : string) : string =
  redact_patterns s

(* [max_len] is a byte budget, but the strings that reach here are UTF-8 and
   [String.sub s 0 max_len] lands inside a multibyte character whenever one
   straddles the boundary, leaving a lead byte with no continuation. The damage
   is not local to the field: a consumer that decodes the whole payload fails on
   all of it. The dashboard's exact-lane panel rendered nothing for this reason
   — one Korean board comment crossing the 1024-byte preview boundary made
   [response.json()] throw, and 68 runs went unshown.

   [String_util.utf8_prefix] is the existing answer to this; only the cut index
   moves, so the byte budget and the suffix behave exactly as before. *)
let truncate ?(max_len = default_max_len) (s : string) : string =
  let s = String.trim s in
  if String.length s <= max_len then s
  else String_util.utf8_prefix ~max_bytes:max_len s ^ "...(truncated)"

(* Blob markers (see [Tool_output.encode_for_agent_core]) carry structural fields
   (sha256/bytes/mime) the dashboard needs to render the marker as a "Stored
   blob" preview. Decode, redact only the user-visible preview body, then
   re-encode so those fields survive intact. The prefix matchers do not match a
   64-hex sha256, but scoping redaction to the preview body keeps the marker
   structure correct regardless of which patterns run. *)
let map_marker_preview transform s =
  if Tool_output.is_marker s then
    match Tool_output.decode_from_agent_core s with
    | Tool_output.Decoded artifact_ref ->
        let preview =
          transform artifact_ref.Tool_output.preview
        in
        Tool_output.encode_for_agent_core
          (Tool_output.Stored (Tool_output.with_preview artifact_ref preview))
    | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
        transform s
  else transform s

(* Redact before truncating so a secret token or URL userinfo straddling
   [max_len] cannot lose its closing delimiter/length and slip past the
   pattern matcher as a partial raw prefix. *)
let redact_preview ?(max_len = default_max_len) (s : string) : string =
  map_marker_preview (fun text -> text |> redact_patterns |> truncate ~max_len) s

let rec map_json_strings preview (json : Yojson.Safe.t) : Yojson.Safe.t =
  match json with
  | `String s -> `String (preview s)
  | `Assoc fields ->
      `Assoc (List.map (fun (k, v) -> (k, map_json_strings preview v)) fields)
  | `List items -> `List (List.map (map_json_strings preview) items)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as j -> j

let preview_json_strings ?(max_len = default_max_len) json =
  map_json_strings (redact_preview ~max_len) json

(* The preview is what the terminal shows a person who approves the call. *)
let approval_preview_of_json ~max_len json =
  let mask = Approval_text_mask.redact ~redact_text:redact_patterns in
  (* A key block is found by its first line, which the mask over the value of
     [KEY=] would cover. *)
  map_json_strings (map_marker_preview mask) json
  |> Command_secret_mask.redact_json
  |> map_json_strings (map_marker_preview (truncate ~max_len))
  |> Yojson.Safe.to_string
  |> map_marker_preview (fun text -> text |> mask |> truncate ~max_len)

let redact_json_strings = Secret_patterns.redact_json_strings

(* The structural pass is [Secret_patterns.redact_json_with], the same one
   [redact_json_strings] runs. String values additionally keep the structural
   fields of blob markers (see [map_marker_preview]). *)
let redact_json_value =
  Secret_patterns.redact_json_with ~on_string:(map_marker_preview redact_patterns)

(* A key block is found by its first line, which the mask over the value of
   [KEY=] would cover, so the shapes of secrets go first. *)
let redact_input_json input = redact_json_value input |> Command_secret_mask.redact_json

let redact_tool_input ~tool_name:_ (input : Yojson.Safe.t) : string option =
  Some (Yojson.Safe.to_string (redact_input_json input) |> redact_preview)

let redact_tool_output ~tool_name:_ (output : string) : string option =
  Some (redact_preview output)

let redacted_tool_input_json ~tool_name:_ input =
  Some (input |> redact_input_json |> preview_json_strings)

let redacted_tool_output_json ~tool_name:_ output =
  let redacted =
    try Yojson.Safe.from_string output |> redact_json_value |> preview_json_strings
    with
    | Yojson.Json_error _ -> `String (redact_preview output)
  in
  Some redacted

(* The marker a shrunk object carries as its last member, and a shrunk array
   as its last element. The budget must leave room for its serialized length,
   so that length is measured rather than guessed. *)
let truncated_key = "_truncated"

let truncated_marker = (truncated_key, `Bool true)

let truncated_element = `Assoc [ truncated_marker ]

let marker_element_len = String.length (Yojson.Safe.to_string truncated_element)

let marker_member_len =
  String.length (Yojson.Safe.to_string (`String truncated_key))
  + 1
  + String.length (Yojson.Safe.to_string (`Bool true))

(* A serialized string is wrapped in two quote characters, so a string cut to
   [budget] bytes must leave room for them. *)
let string_quote_len = 2

(* A member or element that shrinks to nothing still costs its own syntax, so
   a budget below this floor cannot make progress; the recursion stops there. *)
let min_budget = 8

let serialized_len (json : Yojson.Safe.t) : int =
  String.length (Yojson.Safe.to_string json)

(* Longest UTF-8-aligned prefix of [s] whose compact JSON serialization fits
   within [budget] bytes. Measuring the escaped serialization directly handles
   multibyte UTF-8 and escape expansion (e.g. [\n] -> [\\n]) in one pass. *)
let shrink_string_to_budget (budget : int) (s : string) : string * int =
  if budget < string_quote_len then ("", string_quote_len)
  else
    let hi_init = min (String.length s) (budget - string_quote_len) in
    let fits n =
      let cut = String_util.utf8_char_boundary s n in
      serialized_len (`String (String.sub s 0 cut)) <= budget
    in
    if fits hi_init then
      let cut = String_util.utf8_char_boundary s hi_init in
      let prefix = String.sub s 0 cut in
      (prefix, serialized_len (`String prefix))
    else
      let rec search lo hi =
        if lo >= hi then lo
        else
          let mid = lo + ((hi - lo + 1) / 2) in
          if fits mid then search mid hi else search lo (mid - 1)
      in
      let best = String_util.utf8_char_boundary s (search 0 hi_init) in
      let prefix = String.sub s 0 best in
      (prefix, serialized_len (`String prefix))

(* A tool output that is a JSON document must not be cut at a byte boundary:
   the stored string stops parsing, so the TUI falls back to raw bytes instead
   of the structure (issue #37804). Shrink the document itself — drop trailing
   members/elements and mark the cut — so the stored value stays valid JSON.
   [budget] is a byte budget for the serialized form.

   Returns [(shrunk, byte_len, unmarked_cut)], where [unmarked_cut] is [true]
   only when a leaf string was shortened without a container marker of its own.
   Children receive the remaining byte budget rather than [budget / 2] per
   nesting level, so wrapped payloads (e.g. [{"data": {"issues": [...]}}]) keep
   complete leading items instead of wasting budget and mangling early items. *)
let rec shrink_node (budget : int) (json : Yojson.Safe.t)
  : Yojson.Safe.t * int * bool =
  let full_len = serialized_len json in
  if full_len <= budget then (json, full_len, false)
  else
    match json with
    | `String s ->
      let prefix, len = shrink_string_to_budget budget s in
      (`String prefix, len, true)
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as scalar ->
      (scalar, full_len, false)
    | `List items ->
      let rec keep acc used = function
        | [] -> (List.rev acc, used)
        | item :: rest ->
          let is_empty = match acc with [] -> true | _ :: _ -> false in
          let comma_before_item = if is_empty then 0 else 1 in
          (* Reserve one comma plus [truncated_element] after [item]. *)
          let rem =
            budget - used - comma_before_item - 1 - marker_element_len
          in
          if rem <= 0 then (List.rev acc, used)
          else
            let item_len = serialized_len item in
            if item_len <= rem then
              keep (item :: acc) (used + comma_before_item + item_len) rest
            else if not is_empty then
              (* Stop cleanly at an element boundary once at least one complete
                 element has been kept. *)
              (List.rev acc, used)
            else if rem < min_budget then ([], used)
            else
              let item', item'_len, _ = shrink_node rem item in
              if item'_len <= rem then ([ item' ], used + item'_len)
              else ([], used)
      in
      let kept, used = keep [] 2 items in
      let comma_before_marker = match kept with [] -> 0 | _ :: _ -> 1 in
      let out = `List (kept @ [ truncated_element ]) in
      (out, used + comma_before_marker + marker_element_len, false)
    | `Assoc raw_fields ->
      (* A member already named [_truncated] would appear twice once the
         marker is appended, so it gives way to the marker. *)
      let had_truncated =
        List.exists (fun (key, _) -> String.equal key truncated_key) raw_fields
      in
      let fields =
        if had_truncated then
          List.filter
            (fun (key, _) -> not (String.equal key truncated_key))
            raw_fields
        else raw_fields
      in
      let marker_reserve_if_cut = 1 + marker_member_len in
      (* Bytes the given members need when they stay whole: each one's comma,
         key, colon and value. *)
      let whole_len_of_members members =
        List.fold_left
          (fun sum (key, value) ->
            let key_len = serialized_len (`String key) in
            let member_len = serialized_len value in
            sum + 1 + key_len + 1 + member_len)
          0 members
      in
      (* [need] says this object must end with the marker: the input already
         had one, a member was dropped here, or a shrunk member is a cut
         string that carries no marker of its own. A shrunk member whose value
         is an object or an array marks the cut there and leaves no second
         marker here, and the members after it still get their turn. *)
      let rec keep acc used need = function
        | [] -> (List.rev acc, used, need || had_truncated)
        | (key, value) :: rest ->
          let comma_before_key = match acc with [] -> 0 | _ :: _ -> 1 in
          let has_rest = match rest with [] -> false | _ :: _ -> true in
          let entry_overhead =
            comma_before_key + serialized_len (`String key) + 1
          in
          let val_len = serialized_len value in
          let marker_reserved = has_rest || had_truncated || need in
          let rem_if_whole =
            budget - used - entry_overhead
            - (if marker_reserved then marker_reserve_if_cut else 0)
          in
          if val_len <= rem_if_whole then
            keep ((key, value) :: acc)
              (used + entry_overhead + val_len) need rest
          else
            let child_can_self_mark =
              match value with
              | `Assoc _ | `List _ -> true
              | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ ->
                false
            in
            (* The marker is also reserved before the shrink when this object
               may still end with one: a cut string needs it, and so does a
               later member that does not fit. *)
            let marker_reserved = marker_reserved || not child_can_self_mark in
            let rem_for_shrunk =
              budget - used - entry_overhead
              - (if marker_reserved then marker_reserve_if_cut else 0)
            in
            if rem_for_shrunk < min_budget then (List.rev acc, used, true)
            else
              (* The members after a shrunk one keep the bytes they need to
                 stay whole, up to half of what is left, so a long [output]
                 no longer pushes the small [exit_code] and [ok] after it
                 out of the document. *)
              let room_for_rest =
                if has_rest then
                  min (rem_for_shrunk / 2) (whole_len_of_members rest)
                else 0
              in
              let shrink_budget =
                max min_budget (rem_for_shrunk - room_for_rest)
              in
              (* [shrink_node] reports an unmarked cut for a shortened leaf
                 string only. A shrunk object or list marks the cut inside
                 itself and returns [false], so a cut string member makes
                 this object end with the marker while a cut container
                 member leaves no second marker here. *)
              let val', val'_len, unmarked_cut =
                shrink_node shrink_budget value
              in
              if val'_len <= rem_for_shrunk then
                keep ((key, val') :: acc)
                  (used + entry_overhead + val'_len)
                  (need || unmarked_cut) rest
              else (List.rev acc, used, true)
      in
      let kept, used, need_marker = keep [] 2 false fields in
      if need_marker then
        let comma = match kept with [] -> 0 | _ :: _ -> 1 in
        let out = `Assoc (kept @ [ truncated_marker ]) in
        (out, used + comma + marker_member_len, false)
      else (`Assoc kept, used, false)
;;

let shrink_json_to_budget (budget : int) (json : Yojson.Safe.t) : Yojson.Safe.t =
  let shrunk, _, _ = shrink_node budget json in
  shrunk
;;

(* A JSON document is redacted leaf by leaf ([redact_json_strings]): each
   string value and each key is scanned on its own, and sensitive keys are
   masked. The stored value is always the redacted tree serialized again,
   never the input text: Yojson accepts [//] and [/* */] comments and drops
   them, so a comment holding a credential never reaches the tree, and the
   input text would carry it into the log. The serialized document is never
   scanned as one text either. The Authorization field's value runs to the
   end of its line, and a serialized document is one line, so on the whole
   text the mask runs from that member's value through the quotes, commas and
   braces after it — the stored value stops parsing and the members after it
   are lost. *)
let truncate_json_document ?(max_len = default_max_len) (s : string) : string =
  match Yojson.Safe.from_string s with
  | exception Yojson.Json_error _ -> redact_preview ~max_len s
  | json ->
    let redacted = redact_json_strings json in
    (* [shrink_json_to_budget] returns a document that already fits as it is,
       so a small one is only serialized again. It bounds the document it
       returns, but the serialized form can still grow past that bound: a
       string leaf spends two characters per escaped byte. Measure the result
       and shrink again on a smaller budget until it fits — halving reaches a
       string, which always fits. *)
    let rec fit budget =
      let out = shrink_json_to_budget budget redacted |> Yojson.Safe.to_string in
      if String.length out <= max_len || budget <= 1 then out
      else fit (budget / 2)
    in
    fit max_len
;;
