open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_term
open Masc_tui_ui

let is_token_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '/' | '.' | '#' -> true
  | _ -> false

let scan_token_end s from =
  let len = String.length s in
  let rec loop i =
    if i >= len then i
    else if is_token_char s.[i] then loop (i + 1)
    else i
  in
  let raw_end = loop from in
  let rec trim_end i =
    if i <= from then from
    else
      match s.[i - 1] with
      | '.' | '/' | '-' -> trim_end (i - 1)
      | _ -> i
  in
  trim_end raw_end

let short_id id =
  let len = String.length id in
  if len <= 10 then id else String.sub id 0 10

let rec has_masc_link_candidate text len i =
  if i + 7 > len then false
  else
    let c = String.unsafe_get text i in
    if (Char.equal c 'b' && Chat_secrets.starts_at_exact text i "board:p-")
       || (Char.equal c 'g' && Chat_secrets.starts_at_exact text i "github:")
    then true
    else has_masc_link_candidate text len (i + 1)

let rewrite_masc_links_for_markdown text =
  let len = String.length text in
  if len < 7 || not (has_masc_link_candidate text len 0) then text
  else
    let buf = Buffer.create (len + 32) in
    let rec loop i =
      if i >= len then ()
      else
        let c = String.unsafe_get text i in
        if Char.equal c '[' && Chat_secrets.starts_at_exact text (i + 1) "board:p-" then begin
          let id_start = i + 7 in
          let id_end = scan_token_end text id_start in
          if
            id_end < len
            && Char.equal (String.unsafe_get text id_end) ']'
            && not
                 (id_end + 1 < len
                  && Char.equal (String.unsafe_get text (id_end + 1)) '(')
          then begin
            let post_id = String.sub text id_start (id_end - id_start) in
            Buffer.add_string buf "[Board ";
            Buffer.add_string buf (short_id post_id);
            Buffer.add_string buf "](masc://board/";
            Buffer.add_string buf post_id;
            Buffer.add_char buf ')';
            loop (id_end + 1)
          end
          else begin
            Buffer.add_char buf c;
            loop (i + 1)
          end
        end
        else if Char.equal c 'b'
                && (i = 0 || not (Char.equal (String.unsafe_get text (i - 1)) '('))
                && Chat_secrets.starts_at_exact text i "board:p-"
        then begin
          let id_start = i + 6 in
          let id_end = scan_token_end text id_start in
          let post_id = String.sub text id_start (id_end - id_start) in
          Buffer.add_string buf "[Board ";
          Buffer.add_string buf (short_id post_id);
          Buffer.add_string buf "](masc://board/";
          Buffer.add_string buf post_id;
          Buffer.add_char buf ')';
          loop id_end
        end
        else if Char.equal c 'g'
                && (i = 0 || not (Char.equal (String.unsafe_get text (i - 1)) '('))
                && Chat_secrets.starts_at_exact text i "github:"
        then begin
          let path_start = i + 7 in
          let path_end = scan_token_end text path_start in
          if path_end > path_start then begin
            let gh_path = String.sub text path_start (path_end - path_start) in
            Buffer.add_string buf "[GitHub ";
            Buffer.add_string buf gh_path;
            Buffer.add_string buf "](https://github.com/";
            Buffer.add_string buf gh_path;
            Buffer.add_char buf ')';
            loop path_end
          end
          else begin
            Buffer.add_char buf c;
            loop (i + 1)
          end
        end
        else begin
          Buffer.add_char buf c;
          loop (i + 1)
        end
    in
    loop 0;
    Buffer.contents buf

let split_overlong_word ~fit_wide ~max_w word =
  let clusters = Grapheme.split_clusters word in
  let buf = Buffer.create (String.length word) in
  let cur_w = ref 0 in
  let chunks = ref [] in
  List.iter
    (fun (g_text, cell_w) ->
      let g_text, gw =
        if fit_wide && cell_w > max_w then
          let fitted = Grapheme.truncate_to_width ~max_width:max_w g_text in
          fitted, Grapheme.display_width fitted
        else g_text, Int.max 1 cell_w
      in
      if !cur_w > 0 && !cur_w + gw > max_w then begin
        chunks := Buffer.contents buf :: !chunks;
        Buffer.clear buf;
        cur_w := 0
      end;
      Buffer.add_string buf g_text;
      cur_w := !cur_w + gw)
    clusters;
  if Buffer.length buf > 0 then chunks := Buffer.contents buf :: !chunks;
  match List.rev !chunks with
  | [] -> [ "" ]
  | xs -> xs

(* A line break can replace one space between words. Keep longer runs as
   literal data so wrapping cannot collapse table alignment or code. *)
let literal_words line =
  let length = String.length line in
  let rec scan start i acc =
    if i >= length then List.rev (String.sub line start (length - start) :: acc)
    else if line.[i] = ' ' && i > 0 && i + 1 < length
            && line.[i - 1] <> ' ' && line.[i + 1] <> ' '
    then scan (i + 1) (i + 1) (String.sub line start (i - start) :: acc)
    else scan start (i + 1) acc
  in
  scan 0 0 []

let wrap_plain_lines_with ~preserve_indent ~width text =
  let max_w = Int.max 1 width in
  let raw_lines = String.split_on_char '\n' text in
  List.concat_map
    (fun raw ->
      let clean = String.map (function '\r' | '\t' -> ' ' | c -> c) raw in
      if Grapheme.display_width clean <= max_w then [ clean ]
      else
        let prefix_len =
          if preserve_indent then
            let rec count i =
              if i < String.length clean && Char.equal clean.[i] ' '
              then count (i + 1) else i
            in
            count 0
          else 0
        in
        let prefix_len = if prefix_len = String.length clean then 0 else prefix_len in
        let body =
          if prefix_len = 0 then clean
          else String.sub clean prefix_len (String.length clean - prefix_len)
        in
        let indent_width =
          if prefix_len = 0 || prefix_len < max_w - 1 then prefix_len
          else
            let widest = ref 1 in
            Grapheme.iter_sanitized_clusters body
              (fun ~start_offset:_ ~end_offset:_ ~cell_width ->
                widest := Int.max !widest cell_width);
            Int.min prefix_len (Int.max 0 (max_w - !widest))
        in
        let indent = String.make indent_width ' ' in
        let max_w = max_w - indent_width in
        let words =
          if preserve_indent then literal_words body else String.split_on_char ' ' body
        in
        let rec push_chunks acc = function
          | [] -> ("", acc)
          | [ last ] -> (last, acc)
          | chunk :: rest -> push_chunks (chunk :: acc) rest
        in
        let rec pack cur acc = function
          | [] -> List.rev (if String.length cur > 0 then cur :: acc else acc)
          | w :: ws ->
              let cand = if String.length cur = 0 then w else cur ^ " " ^ w in
              if Grapheme.display_width cand <= max_w then pack cand acc ws
              else
                let acc = if String.length cur > 0 then cur :: acc else acc in
                if Grapheme.display_width w <= max_w then pack w acc ws
                else
                  let next_cur, next_acc =
                    push_chunks acc (split_overlong_word ~fit_wide:preserve_indent ~max_w w)
                  in
                  pack next_cur next_acc ws
        in
        let wrapped = pack "" [] words in
        if indent_width = 0 then wrapped else List.map (fun line -> indent ^ line) wrapped)
    raw_lines

let wrap_plain_lines = wrap_plain_lines_with ~preserve_indent:false

let wrap_prefixed_lines ~width ~prefix text =
  let width = Int.max 1 width in
  let clean line = Grapheme.sanitize_controls (Text_util.sanitize_literal_line line) in
  let prefix = clean prefix in
  let prefix_width = Grapheme.display_width prefix in
  let first_prefix, first_body_prefix, continuation, first_width =
    if prefix_width + 4 > width then "", prefix, "", width
    else
      let continuation_width = Int.min prefix_width (width / 3) in
      ( prefix, "", String.make continuation_width ' ', width - prefix_width )
  in
  let continuation_width = width - String.length continuation in
  let wrap ~width ~prefix ~body_prefix raw =
    match
      wrap_plain_lines_with ~preserve_indent:true ~width (body_prefix ^ clean raw)
    with
    | [] -> [ prefix ]
    | head :: tail ->
        (prefix ^ head) :: List.map (fun line -> continuation ^ line) tail
  in
  match String.split_on_char '\n' text with
  | [] -> []
  | first :: rest ->
      wrap ~width:first_width ~prefix:first_prefix ~body_prefix:first_body_prefix
        first
      @ List.concat_map
          (wrap ~width:continuation_width ~prefix:continuation ~body_prefix:"")
          rest

let tool_call_tree_cache_mu = Stdlib.Mutex.create ()
let tool_call_tree_cache :
    (Wire_keeper_tool_calls.tool_call_entry
     * Wire_keeper_tool_calls.tool_result_response option
     * Json_tree.line list)
    option
    ref =
  ref None

let tool_output_display_lines_uncached ~(theme : Theme.t) ~tools_mode ~width raw =
  let trimmed = String.trim raw in
  let max_preview, max_depth =
    match tools_mode with
    | Slash.Tools_compact -> (0, 2)
    | Slash.Tools_results -> (12, 3)
    | Slash.Tools_full -> (200, 6)
  in
  if String.equal trimmed "" || max_preview <= 0 then ([], 0)
  else
    let body_w = Int.max 12 (width - 6) in
    let style =
      Style.make ~fg:(Color.of_rgb theme.text_secondary)
        ~bg:(Color.of_rgb theme.surface_0) ()
    in
    let literal text =
      let text = String.concat "    " (String.split_on_char '\t' text) in
      Markdown.render_literal ~width:body_w ~base_style:style text
    in
    let artifact_lines (artifact : Tool_output.artifact_ref) =
      let preview = Chat_secrets.scrub_secrets_in_text artifact.preview in
      let reference = Tool_output.with_preview artifact "" in
      let original =
        Tool_output.encode_for_agent_core (Stored reference)
        |> Chat_secrets.scrub_secrets_in_text |> literal
      in
      let mime =
        Tool_blob_media_store.blob_mime artifact.mime |> String.lowercase_ascii
      in
      let preview_lines =
        if String.equal preview "" then []
        else if String.equal mime "text/markdown" then
          Markdown.render_lines ~theme ~width:body_w ~base_style:style preview
        else literal preview
      in
      original @ preview_lines
    in
    let all_lines =
      match Yojson.Safe.from_string trimmed with
      | json -> (
          match Tool_output.normalized_artifact_ref_of_json json with
          | Decoded_normalized_artifact_ref artifact -> artifact_lines artifact
          | Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ ->
            let scrubbed = Chat_secrets.scrub_json_secrets json in
            let string_of_val = function
              | Json_tree.Object_node { count } -> Printf.sprintf "{%d keys}" count
              | Json_tree.Array_node { count } -> Printf.sprintf "[%d items]" count
              | Json_tree.String_val s -> s
              | Json_tree.String_row { text; first = _ } -> text
              | Json_tree.Redacted_secret -> "[redacted]"
              | Json_tree.Int_val n -> Int.to_string n
              | Json_tree.Float_val f -> Printf.sprintf "%g" f
              | Json_tree.Bool_val b -> if b then "true" else "false"
              | Json_tree.Null_val -> "null"
            in
            let wrap_hanging ~first_w ~cont_w ~first_ind ~cont_ind text =
              let first_w = Int.max 1 first_w in
              let cont_w = Int.max 1 cont_w in
              let first_ind_w = Grapheme.display_width first_ind in
              let first_body_w = Int.max 1 (first_w - first_ind_w) in
              let raw_lines = String.split_on_char '\n' text in
              let wrap_one ~is_first_raw raw =
                let clean = String.map (function '\r' | '\t' -> ' ' | c -> c) raw in
                let init_limit = if is_first_raw then first_body_w else cont_w in
                if Grapheme.display_width clean <= init_limit then
                  [ (if is_first_raw then first_ind ^ clean else cont_ind ^ clean) ]
                else
                  let words = String.split_on_char ' ' clean in
                  let out = ref [] in
                  let is_first_line = ref is_first_raw in
                  let cur = ref "" in
                  let cur_limit () = if !is_first_line then first_body_w else cont_w in
                  let emit_line s =
                    let rendered =
                      if !is_first_line then first_ind ^ s else cont_ind ^ s
                    in
                    out := rendered :: !out;
                    is_first_line := false
                  in
                  let push_word w =
                    let limit = cur_limit () in
                    let cand = if String.length !cur = 0 then w else !cur ^ " " ^ w in
                    if Grapheme.display_width cand <= limit then cur := cand
                    else begin
                      if String.length !cur > 0 then begin
                        emit_line !cur;
                        cur := ""
                      end;
                      let limit2 = cur_limit () in
                      if Grapheme.display_width w <= limit2 then cur := w
                      else begin
                        (* Single pass over grapheme clusters respecting first_body_w on the
                           first line and cont_w on every continuation line. *)
                        let clusters = Grapheme.split_clusters w in
                        let buf = Buffer.create (String.length w) in
                        let bw = ref 0 in
                        List.iter
                          (fun (g_text, cell_w) ->
                            let gw = Int.max 1 cell_w in
                            let lim = cur_limit () in
                            if !bw > 0 && !bw + gw > lim then begin
                              emit_line (Buffer.contents buf);
                              Buffer.clear buf;
                              bw := 0
                            end;
                            Buffer.add_string buf g_text;
                            bw := !bw + gw)
                          clusters;
                        if Buffer.length buf > 0 then cur := Buffer.contents buf
                      end
                    end
                  in
                  List.iter push_word words;
                  if String.length !cur > 0 || !out = [] then emit_line !cur;
                  List.rev !out
              in
              List.mapi (fun idx raw -> wrap_one ~is_first_raw:(idx = 0) raw) raw_lines
              |> List.concat
            in
            let flat_lines value =
              List.concat_map
                (fun (ln : Json_tree.line) ->
                  let ind_len = Int.min (ln.depth * 2) (Int.max 0 (body_w - 12)) in
                  let ind = String.make ind_len ' ' in
                  let vs = string_of_val ln.value in
                  let text =
                    match ln.key with
                    | Some k -> Printf.sprintf "%s: %s" k vs
                    | None -> vs
                  in
                  let cont_indent_len =
                    Int.min (ind_len + 2) (Int.max 0 (body_w - 12))
                  in
                  let cont_ind = String.make cont_indent_len ' ' in
                  let cont_w = Int.max 1 (body_w - cont_indent_len) in
                  let mk_line t : Markdown.rendered_line =
                    { spans = [ { text = t; style; hyperlink = None } ]; image_part = None }
                  in
                  wrap_hanging ~first_w:body_w ~cont_w ~first_ind:ind ~cont_ind text
                  |> List.map mk_line)
                (Json_tree.flatten ~max_depth ~redact_secrets:true value)
            in
            (* A payload that carries a file's text (a Read result, a Write
               or Edit input) shows that text as code in the file's language,
               after its other fields. *)
            match Source_payload.of_json scrubbed with
            | Some (source, rest) ->
                flat_lines rest
                @ Source_payload.display_lines ~theme ~width:body_w
                    ~bg:(Color.of_rgb theme.surface_0) source
            | None -> flat_lines scrubbed)
      | exception Yojson.Json_error _ ->
          (match Tool_output.decode_from_agent_core raw with
          | Decoded artifact -> artifact_lines artifact
          | Not_marker | Invalid_marker _ -> literal (Chat_secrets.scrub_secrets_in_text raw))
    in
    let shown = List.take max_preview all_lines in
    let hidden = List.length all_lines - List.length shown in
    (shown, hidden)

let same_tool_result_opt a b =
  match (a, b) with
  | None, None -> true
  | Some x, Some y -> x == y
  | None, Some _ | Some _, None -> false

let flattened_tool_call_lines (st : Keeper_context_store.keeper_state)
    (call : Wire_keeper_tool_calls.tool_call_entry) : Json_tree.line list =
  let res_opt = Keeper_context_store.tool_result_for_selected_call st in
  let cached =
    Stdlib.Mutex.protect tool_call_tree_cache_mu (fun () ->
        match !tool_call_tree_cache with
        | Some (prev_call, prev_res, lines)
          when prev_call == call && same_tool_result_opt prev_res res_opt ->
            Some lines
        | Some _ | None -> None)
  in
  match cached with
  | Some lines -> lines
  | None ->
      let output_json =
        match res_opt with
        | Some (Wire_keeper_tool_calls.Tool_result_page p) -> (
            match Yojson.Safe.from_string p.content with
            | j -> Wire_keeper_tool_calls.unfold_json_strings j
            | exception Yojson.Json_error _ -> `String p.content)
        | Some Wire_keeper_tool_calls.Tool_result_pending ->
            `String "(tool result pending)"
        | Some (Wire_keeper_tool_calls.Tool_result_unavailable r) ->
            let say = Wire_keeper_tool_calls.tool_result_unavailable_say r in
            `String ("(unavailable: " ^ say.Say.en ^ ")")
        | None -> (
            match Yojson.Safe.from_string call.output with
            | j -> Wire_keeper_tool_calls.unfold_json_strings j
            | exception Yojson.Json_error _ -> `String call.output)
      in
      let unfolded_in = Wire_keeper_tool_calls.unfold_json_strings call.input in
      let tree_json =
        Chat_secrets.scrub_json_secrets
          (`Assoc [ ("input", unfolded_in); ("output", output_json) ])
      in
      let lines =
        Json_tree.flatten ~max_depth:5 ~redact_secrets:true tree_json
      in
      Stdlib.Mutex.protect tool_call_tree_cache_mu (fun () ->
          tool_call_tree_cache := Some (call, res_opt, lines));
      lines

module Tool_output_key = struct
  type t = {
    raw : string;
    theme : Theme.t;
    tools_mode : Slash.tools_mode;
    width : int;
  }

  let equal a b =
    Int.equal a.width b.width
    && a.tools_mode = b.tools_mode
    && (a.theme == b.theme || a.theme = b.theme)
    && (a.raw == b.raw || String.equal a.raw b.raw)

  let hash k =
    let h = Hashtbl.hash k.raw in
    let h = (h * 31) lxor (Hashtbl.hash k.theme.preset) in
    let h = (h * 31) lxor k.theme.surface_0 lxor k.theme.text_primary in
    let h = (h * 31) lxor (Hashtbl.hash k.tools_mode) in
    (h * 31) lxor k.width
end

module Tool_output_tbl = Hashtbl.Make (Tool_output_key)

let max_render_cache_entries = 512

let tool_output_cache_mu = Stdlib.Mutex.create ()
let tool_output_cache :
    (Markdown.rendered_line list * int) Tool_output_tbl.t =
  Tool_output_tbl.create 128

let tool_output_display_lines ~(theme : Theme.t) ~tools_mode ~width raw =
  let key = { Tool_output_key.raw; theme; tools_mode; width } in
  match
    Stdlib.Mutex.protect tool_output_cache_mu (fun () ->
        Tool_output_tbl.find_opt tool_output_cache key)
  with
  | Some hit -> hit
  | None ->
      let result = tool_output_display_lines_uncached ~theme ~tools_mode ~width raw in
      Stdlib.Mutex.protect tool_output_cache_mu (fun () ->
          if String.length raw <= 524_288 then begin
            if Tool_output_tbl.length tool_output_cache >= max_render_cache_entries then
              Tool_output_tbl.clear tool_output_cache;
            Tool_output_tbl.replace tool_output_cache key result
          end);
      result

(* [Markdown.render_lines] owns the bounded mutex-protected render cache so
   chat messages are not retained in two separate global tables. *)

let thinking_body_lines ~(theme : Theme.t) ~width text =
  Markdown.render_lines ~theme ~width:(Int.max 12 (width - 6))
    ~base_style:(Typography.whisper theme) text
