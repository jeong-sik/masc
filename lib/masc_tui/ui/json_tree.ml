module Glyph = Masc_tui_core.Glyph
module Rect = Masc_tui_core.Rect
module Theme = Masc_tui_core.Theme
module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Grapheme = Masc_tui_term.Grapheme
module Cell_grid = Masc_tui_term.Cell_grid

type value_display =
  | Object_node of { count : int }
  | Array_node of { count : int }
  | String_val of string
  | Redacted_secret
  | Int_val of int
  | Float_val of float
  | Bool_val of bool
  | Null_val

type line = {
  path : string;
  depth : int;
  key : string option;
  collapsible : bool;
  expanded : bool;
  value : value_display;
}

let equal_value_display a b =
  match (a, b) with
  | Object_node x, Object_node y -> Int.equal x.count y.count
  | Array_node x, Array_node y -> Int.equal x.count y.count
  | String_val x, String_val y -> String.equal x y
  | Redacted_secret, Redacted_secret -> true
  | Int_val x, Int_val y -> Int.equal x y
  | Float_val x, Float_val y -> Float.equal x y
  | Bool_val x, Bool_val y -> Bool.equal x y
  | Null_val, Null_val -> true
  | ( Object_node _
    | Array_node _
    | String_val _
    | Redacted_secret
    | Int_val _
    | Float_val _
    | Bool_val _
    | Null_val ),
    _ ->
      false

let equal_line a b =
  String.equal a.path b.path
  && Int.equal a.depth b.depth
  && Option.equal String.equal a.key b.key
  && Bool.equal a.collapsible b.collapsible
  && Bool.equal a.expanded b.expanded
  && equal_value_display a.value b.value

let contains_substring ~needle ~haystack =
  let n_len = String.length needle in
  let h_len = String.length haystack in
  if n_len = 0 then true
  else if n_len > h_len then false
  else
    let rec scan i =
      if i + n_len > h_len then false
      else
        let rec match_at k =
          if k >= n_len then true
          else if Char.equal haystack.[i + k] needle.[k] then match_at (k + 1)
          else false
        in
        if match_at 0 then true else scan (i + 1)
    in
    scan 0

let split_key_segments s =
  let len = String.length s in
  let rec scan start i acc =
    if i >= len then
      let acc =
        if i > start then String.sub s start (i - start) :: acc else acc
      in
      List.rev acc
    else
      match s.[i] with
      | '_' | '-' | '.' | ' ' | '/' | ':' ->
          let acc =
            if i > start then String.sub s start (i - start) :: acc else acc
          in
          scan (i + 1) (i + 1) acc
      | _ -> scan start (i + 1) acc
  in
  scan 0 0 []

let safe_metadata_suffixes =
  [
    "_env"; "-env"; "_file"; "-file"; "_path"; "-path"; "_count"; "-count";
    "_counts"; "_limit"; "-limit"; "_budget"; "_rate"; "_per_sec"; "_usage";
    "-usage"; "_tokens"; "-tokens"; "_len"; "_length"; "_size"; "_hash";
    "_sha256"; "_id"; "_ids"; "_name"; "_names"; "_type"; "_kind"; "_mode";
    "_source"; "_header"; "_prefix"; "_set"; "_present"; "_configured";
  ]

let exact_non_secret_keys =
  [
    "tokens"; "token_usage"; "token_count"; "tokens_per_sec";
    "input_tokens"; "output_tokens"; "cache_read_tokens"; "cache_write_tokens";
    "max_tokens"; "total_tokens"; "prompt_tokens"; "completion_tokens";
    "context_tokens";
  ]

let secret_key_needles =
  [
    "secret"; "password"; "passwd"; "passphrase"; "credential";
    "api_key"; "api-key"; "apikey"; "access_key"; "access-key";
    "private_key"; "private-key"; "signing_key"; "signing-key";
    "encryption_key"; "encryption-key"; "authorization"; "bearer";
  ]

let is_secret_key key =
  let lower = String.lowercase_ascii (String.trim key) in
  if String.length lower = 0 then false
  else if List.exists (String.equal lower) exact_non_secret_keys then false
  else if
    List.exists (fun suffix -> String.ends_with ~suffix lower) safe_metadata_suffixes
  then false
  else if Secret_patterns.is_sensitive_key lower then true
  else if
    List.exists
      (fun needle -> contains_substring ~needle ~haystack:lower)
      secret_key_needles
  then true
  else
    let segs = split_key_segments lower in
    let has_pat_seg = List.exists (String.equal "pat") segs in
    let is_credential_token =
      String.equal lower "token"
      || String.ends_with ~suffix:"_token" lower
      || String.ends_with ~suffix:"-token" lower
    in
    has_pat_seg || is_credential_token

let is_alnum_ascii c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

let is_secret_value raw =
  let s = String.trim raw in
  let len = String.length s in
  if len < 8 then false
  else if Secret_patterns.has_secret_token_shape s then true
  else
    let lower = String.lowercase_ascii s in
    String.starts_with ~prefix:"bearer " lower
    &&
    let rest = String.trim (String.sub s 7 (len - 7)) in
    String.length rest >= 6 && is_alnum_ascii rest.[0]

let toggle_path path ~collapsed =
  if List.exists (String.equal path) collapsed then
    List.filter (fun p -> not (String.equal p path)) collapsed
  else path :: collapsed

let format_value = function
  | Object_node { count } -> Printf.sprintf "{%d keys}" count
  | Array_node { count } -> Printf.sprintf "[%d items]" count
  | String_val s -> s
  | Redacted_secret -> "[REDACTED]"
  | Int_val n -> Int.to_string n
  | Float_val f -> Printf.sprintf "%g" f
  | Bool_val b -> if b then "true" else "false"
  | Null_val -> "null"

let copy_payload_of_line (line : line) = (line.path, format_value line.value)

let line_of_node ~redact_secrets ~path ~depth ~key ~in_secret_container ~expanded
    (node : Yojson.Safe.t) =
  let collapsible, value =
    match node with
    | `Assoc fields -> fields <> [], Object_node { count = List.length fields }
    | `List items -> items <> [], Array_node { count = List.length items }
    | `String s ->
        let secret =
          redact_secrets
          && (in_secret_container || Option.exists is_secret_key key || is_secret_value s)
        in
        false, (if secret then Redacted_secret else String_val s)
    | `Int n -> false, Int_val n
    | `Intlit s -> false, String_val s
    | `Float f -> false, Float_val f
    | `Bool b -> false, Bool_val b
    | `Null -> false, Null_val
  in
  { path; depth; key; collapsible; expanded; value }

let iter_nodes ?(max_depth = 8) ?(collapsed = []) ?(expanded = [])
    ~redact_secrets ~emit json =
  let is_open path depth =
    not (List.exists (String.equal path) collapsed)
    && (depth < max_depth || List.exists (String.equal path) expanded)
  in
  let rec visit ~path ~depth ~key ~in_secret_container (node : Yojson.Safe.t) =
    let expanded =
      match node with
      | `Assoc (_ :: _) | `List (_ :: _) -> is_open path depth
      | `Assoc [] | `List [] | `String _ | `Int _ | `Intlit _ | `Float _
      | `Bool _ | `Null -> false
    in
    emit ~path ~depth ~key ~in_secret_container ~expanded node;
    if expanded then begin
      let in_secret_container =
        in_secret_container || (redact_secrets && Option.exists is_secret_key key)
      in
      let depth = depth + 1 in
      match node with
      | `Assoc fields ->
          List.iter (fun (k, child) ->
            visit ~path:(path ^ "." ^ k) ~depth ~key:(Some k) ~in_secret_container child)
            fields
      | `List items ->
          List.iteri (fun i child ->
            let index = Printf.sprintf "[%d]" i in
            visit ~path:(path ^ index) ~depth ~key:(Some index) ~in_secret_container child)
            items
      | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> ()
    end
  in
  visit ~path:"$" ~depth:0 ~key:None ~in_secret_container:false json

let flatten ?max_depth ?collapsed ?expanded ?(redact_secrets = true) json =
  let rows = ref [] in
  iter_nodes ?max_depth ?collapsed ?expanded ~redact_secrets json
    ~emit:(fun ~path ~depth ~key ~in_secret_container ~expanded node ->
      let line =
        line_of_node ~redact_secrets ~path ~depth ~key ~in_secret_container ~expanded node
      in
      rows := line :: !rows);
  List.rev !rows

let line_count ~max_depth json =
  let rec count depth total (node : Yojson.Safe.t) =
    let total = total + 1 in
    if depth <= 0 then total
    else
      let child_depth = depth - 1 in
      match node with
      | `Assoc fields ->
          List.fold_left (fun n (_, child) -> count child_depth n child) total fields
      | `List items -> List.fold_left (count child_depth) total items
      | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> total
  in
  count max_depth 0 json

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ?(scroll = 0) ?selected
    (lines : line list) =
  let total = List.length lines in
  if Rect.is_empty rect || total = 0 then total
  else
    let max_start = Int.max 0 (total - rect.h) in
    let start = Int.max 0 (Int.min max_start scroll) in
    let visible = Int.min rect.h (total - start) in
    if visible > 0 then begin
      let base_bg = Color.of_rgb theme.surface_1 in
      let base_fill =
        Style.make ~fg:(Color.of_rgb theme.text_primary) ~bg:base_bg ()
      in
      let fill_r = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:visible in
      Cell_grid.fill_rect ~clip:rect grid ~rect:fill_r ~style:base_fill ();
      let base_muted = Style.make ~fg:(Color.of_rgb theme.text_muted) ~bg:base_bg () in
      let base_key = Style.make ~fg:(Color.of_rgb theme.status_active) ~bg:base_bg () in
      let base_str = Style.make ~fg:(Color.of_rgb theme.status_ok) ~bg:base_bg () in
      let base_num =
        Style.make ~fg:(Color.of_rgb theme.status_attention) ~bg:base_bg ()
      in
      let base_lit =
        Style.make ~fg:(Color.of_rgb theme.accent) ~bg:base_bg ~attrs:Attr.bold ()
      in
      let base_redact =
        Style.make ~fg:(Color.of_rgb theme.status_attention) ~bg:base_bg
          ~attrs:Attr.bold ()
      in
      let has_selection_gutter = Option.is_some selected in
      let limit = Rect.right rect in
      let rec drop k xs =
        if k <= 0 then xs
        else match xs with [] -> [] | _ :: rest -> drop (k - 1) rest
      in
      let rec paint i = function
        | [] -> ()
        | line :: rest ->
            if i < visible then begin
              let idx = start + i in
              let py = rect.y + i in
              let row_rect = Rect.make ~x:rect.x ~y:py ~w:rect.w ~h:1 in
              let is_selected =
                match selected with Some s -> Int.equal s idx | None -> false
              in
              let muted_style, key_style, str_style, num_style, lit_style, redact_style =
                if not is_selected then
                  (base_muted, base_key, base_str, base_num, base_lit, base_redact)
                else
                  let bg = Color.of_rgb theme.selection_bg in
                  let fill_style =
                    Style.make ~fg:(Color.of_rgb theme.text_bright) ~bg ()
                  in
                  Cell_grid.fill_rect ~clip:rect grid ~rect:row_rect
                    ~style:fill_style ();
                  Cell_grid.put_glyph ~clip:row_rect grid ~x:rect.x ~y:py
                    ~style:
                      (Style.make ~fg:(Color.of_rgb theme.accent) ~bg
                         ~attrs:Attr.bold ())
                    Glyph.Left_rail;
                  ( Style.make ~fg:(Color.of_rgb theme.text_muted) ~bg (),
                    Style.make ~fg:(Color.of_rgb theme.status_active) ~bg
                      ~attrs:Attr.bold (),
                    Style.make ~fg:(Color.of_rgb theme.status_ok) ~bg (),
                    Style.make ~fg:(Color.of_rgb theme.status_attention) ~bg (),
                    Style.make ~fg:(Color.of_rgb theme.accent) ~bg
                      ~attrs:Attr.bold (),
                    Style.make ~fg:(Color.of_rgb theme.status_attention) ~bg
                      ~attrs:Attr.bold () )
              in
              let sanitize_inline s =
                let needs_map =
                  String.contains s '\n' || String.contains s '\r'
                  || String.contains s '\t'
                in
                if not needs_map then s
                else
                  String.map
                    (function '\n' | '\r' | '\t' -> ' ' | c -> c)
                    s
              in
              let cx = ref (if has_selection_gutter then rect.x + 2 else rect.x) in
              (* Indent guides — cap visual depth on narrow panes so deep JSON
                 trees never push keys and values completely past the right edge. *)
              let avail_cols = Int.max 0 (limit - !cx) in
              let max_indent_levels =
                if avail_cols >= 22 then (avail_cols - 16) / 2
                else Int.max 0 ((avail_cols - 6) / 2)
              in
              if line.depth <= max_indent_levels then begin
                for _ = 1 to line.depth do
                  if !cx + 2 <= limit then begin
                    Cell_grid.put_glyph ~clip:row_rect grid ~x:!cx ~y:py
                      ~style:muted_style Glyph.Tree_pipe;
                    cx := !cx + 2
                  end
                done
              end
              else begin
                let shown_guides = Int.max 0 (max_indent_levels - 1) in
                for _ = 1 to shown_guides do
                  if !cx + 2 <= limit then begin
                    Cell_grid.put_glyph ~clip:row_rect grid ~x:!cx ~y:py
                      ~style:muted_style Glyph.Tree_pipe;
                    cx := !cx + 2
                  end
                done;
                if max_indent_levels >= 1 && !cx + 2 <= limit then begin
                  ignore
                    (Cell_grid.put_text ~clip:row_rect grid ~x:!cx ~y:py
                       ~style:muted_style "…");
                  cx := !cx + 2
                end
              end;
              (* Expand/collapse indicator *)
              if !cx + 2 <= limit then begin
                if line.collapsible then
                  let g =
                    if line.expanded then Glyph.Expand_open
                    else Glyph.Expand_closed
                  in
                  Cell_grid.put_glyph ~clip:row_rect grid ~x:!cx ~y:py
                    ~style:muted_style g
                else
                  Cell_grid.put_glyph ~clip:row_rect grid ~x:!cx ~y:py
                    ~style:muted_style Glyph.Separator_dot;
                cx := !cx + 2
              end;
              (* Optional key — truncate cleanly so long keys never swallow ": <value>" *)
              (match line.key with
               | Some k when !cx < limit ->
                   let k_clean = sanitize_inline k in
                   let rem = limit - !cx in
                   let key_cap =
                     if rem >= 14 then
                       let val_reserve = Int.min 12 (rem / 3) in
                       Int.max 1 (rem - val_reserve - 2)
                     else Int.max 1 (rem - 2)
                   in
                   let k_fit =
                     Grapheme.truncate_to_width ~max_width:key_cap k_clean
                   in
                   let adv_k =
                     Cell_grid.put_text ~clip:row_rect grid ~x:!cx ~y:py
                       ~style:key_style k_fit
                   in
                   cx := !cx + adv_k;
                   if !cx < limit then begin
                     let sep = if limit - !cx >= 2 then ": " else ":" in
                     let adv_sep =
                       Cell_grid.put_text ~clip:row_rect grid ~x:!cx ~y:py
                         ~style:muted_style sep
                     in
                     cx := !cx + adv_sep
                   end
               | Some _ | None -> ());
              (* Value display *)
              let avail = Int.max 0 (limit - !cx) in
              if avail > 0 then begin
                let put_val style s =
                  let fit =
                    Grapheme.truncate_to_width ~max_width:avail
                      (sanitize_inline s)
                  in
                  ignore
                    (Cell_grid.put_text ~clip:row_rect grid ~x:!cx ~y:py ~style
                       fit)
                in
                match line.value with
                | Object_node { count } ->
                    let summary =
                      if line.expanded then "{" ^ Int.to_string count ^ "}"
                      else "{" ^ Int.to_string count ^ " keys}"
                    in
                    put_val muted_style summary
                | Array_node { count } ->
                    let summary =
                      if line.expanded then "[" ^ Int.to_string count ^ "]"
                      else "[" ^ Int.to_string count ^ " items]"
                    in
                    put_val muted_style summary
                | String_val s -> put_val str_style ("\"" ^ s ^ "\"")
                | Redacted_secret -> put_val redact_style "[redacted]"
                | Int_val n -> put_val num_style (Int.to_string n)
                | Float_val f -> put_val num_style (Printf.sprintf "%g" f)
                | Bool_val b -> put_val lit_style (if b then "true" else "false")
                | Null_val -> put_val lit_style "null"
              end;
              paint (i + 1) rest
            end
      in
      paint 0 (drop start lines)
    end;
    total

let draw_viewport grid ~(rect : Rect.t) ~theme ?(scroll = 0) ?max_depth ?collapsed ?expanded
    ?(redact_secrets = true) json =
  if not (Rect.is_empty rect) then begin
    (* If the document ends before the requested page fills, [draw] aligns the
       final page to the bottom. Keep the last page until that is known. *)
    let window = Queue.create () in
    let skip = ref (Int.max 0 scroll) in
    let remaining = ref rect.h in
    let exception Page_full in
    (try iter_nodes ?max_depth ?collapsed ?expanded ~redact_secrets json
        ~emit:(fun ~path ~depth ~key ~in_secret_container ~expanded node ->
          if Queue.length window = rect.h then Queue.drop window;
          Queue.add (fun () ->
            line_of_node ~redact_secrets ~path ~depth ~key ~in_secret_container ~expanded node) window;
          if !skip > 0 then decr skip
          else begin
            decr remaining;
            if !remaining = 0 then raise Page_full
          end)
     with Page_full -> ());
    let lines =
      Queue.to_seq window |> Seq.map (fun make_line -> make_line ()) |> List.of_seq
    in
    ignore (draw grid ~rect ~theme lines : int)
  end
