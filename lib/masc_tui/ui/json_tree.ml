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
  | String_row of { text : string; first : bool }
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
  | String_row x, String_row y ->
      Bool.equal x.first y.first && String.equal x.text y.text
  | Redacted_secret, Redacted_secret -> true
  | Int_val x, Int_val y -> Int.equal x y
  | Float_val x, Float_val y -> Float.equal x y
  | Bool_val x, Bool_val y -> Bool.equal x y
  | Null_val, Null_val -> true
  | ( Object_node _
    | Array_node _
    | String_val _
    | String_row _
    | Redacted_secret
    | Int_val _
    | Float_val _
    | Bool_val _
    | Null_val ),
    _ ->
      false

let is_ascii_alnum = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

let is_bearer_token_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
  | '-' | '.' | '_' | '~' | '+' | '/' | '=' -> true
  | _ -> false

(* A standalone JSON string holding only [Bearer <token>] (such as a stored
   Authorization header value ["Bearer abcdefghijkl"] or ["Bearer sample-value"])
   is redacted even without a digit, while multi-word prose phrases (such as
   ["Bearer authentication header"]) stay visible. Mirrors Dashboard
   [structured-payload.ts]. *)
let is_standalone_bearer_value s =
  let len = String.length s in
  len >= 13
  && String.equal "bearer" (String.lowercase_ascii (String.sub s 0 6))
  && (Char.equal s.[6] ' ' || Char.equal s.[6] '\t')
  &&
  let rec skip_hspace i =
    if i < len && (Char.equal s.[i] ' ' || Char.equal s.[i] '\t')
    then skip_hspace (i + 1)
    else i
  in
  let tok_start = skip_hspace 6 in
  let tok_len = len - tok_start in
  tok_len >= 6
  && is_ascii_alnum s.[tok_start]
  &&
  let rec all_token_chars i =
    i >= len || (is_bearer_token_char s.[i] && all_token_chars (i + 1))
  in
  all_token_chars (tok_start + 1)

let is_secret_value raw =
  let s = String.trim raw in
  String.length s >= 8
  && (Secret_patterns.has_secret_token_shape s || is_standalone_bearer_value s)

let toggle_path path ~collapsed =
  if List.exists (String.equal path) collapsed then
    List.filter (fun p -> not (String.equal p path)) collapsed
  else path :: collapsed

let format_value = function
  | Object_node { count } -> Printf.sprintf "{%d keys}" count
  | Array_node { count } -> Printf.sprintf "[%d items]" count
  | String_val s -> s
  | String_row { text; first = _ } -> text
  | Redacted_secret -> "[REDACTED]"
  | Int_val n -> Int.to_string n
  | Float_val f -> Printf.sprintf "%g" f
  | Bool_val b -> if b then "true" else "false"
  | Null_val -> "null"

let copy_payload_of_line (line : line) = (line.path, format_value line.value)

let line_of_node ~redact_secrets ~path ~depth ~key ~in_secret_container ~expanded
    (node : Yojson.Safe.t) =
  let secret_by_key =
    redact_secrets
    && (in_secret_container || Option.exists Secret_key_name.is_secret key)
  in
  let collapsible, value =
    match node with
    | `Assoc fields -> fields <> [], Object_node { count = List.length fields }
    | `List items -> items <> [], Array_node { count = List.length items }
    | `String s ->
        let secret = secret_by_key || (redact_secrets && is_secret_value s) in
        false, (if secret then Redacted_secret else String_val s)
    | `Int n -> false, (if secret_by_key then Redacted_secret else Int_val n)
    | `Intlit s ->
        false, (if secret_by_key then Redacted_secret else String_val s)
    | `Float f ->
        false, (if secret_by_key then Redacted_secret else Float_val f)
    | `Bool b -> false, (if secret_by_key then Redacted_secret else Bool_val b)
    | `Null -> false, (if secret_by_key then Redacted_secret else Null_val)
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
        in_secret_container || (redact_secrets && Option.exists Secret_key_name.is_secret key)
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

(* Narrow panes cap the indent, so deep JSON never pushes keys and values past
   the right edge. *)
let max_indent_levels ~cols =
  if cols >= 22 then (cols - 16) / 2 else Int.max 0 ((cols - 6) / 2)

(* A long key never swallows ": <value>". *)
let key_cap ~cols =
  if cols >= 14 then
    let val_reserve = Int.min 12 (cols / 3) in
    Int.max 1 (cols - val_reserve - 2)
  else Int.max 1 (cols - 2)

let fits_one_row ~cols texts =
  List.fold_left (fun sum text -> sum + Grapheme.display_width text) 0 texts <= cols

let wrap_strings ~width lines =
  let wrap (line : line) =
    match line.value with
    | Object_node _ | Array_node _ | String_row _ | Redacted_secret | Int_val _
    | Float_val _ | Bool_val _ | Null_val -> [ line ]
    | String_val s ->
        (* Under the key: past the indent and the two columns of the dot. *)
        let next_x = (2 * Int.min line.depth (max_indent_levels ~cols:width)) + 2 in
        let first_x =
          match line.key with
          | None -> next_x
          | Some key ->
              let shown =
                Grapheme.truncate_to_width
                  ~max_width:(key_cap ~cols:(width - next_x))
                  (Grapheme.reveal_hidden key)
              in
              next_x + Grapheme.display_width shown + 2
        in
        let wrap_from ~cols text = Grapheme.wrap_line ~width:(Int.max 1 cols) text in
        let rec rows = function
          | [] -> []
          | [ last ] -> [ last ^ "\"" ]
          | text :: rest -> (text ^ "\n") :: rows rest
        in
        let sources =
          rows (String.split_on_char '\n' ("\"" ^ s)) |> List.map Grapheme.reveal_hidden
        in
        let texts =
          match sources with
          | [] -> []
          | sources when fits_one_row ~cols:(width - first_x) sources -> [ s ]
          | source :: rest ->
              let head =
                match wrap_from ~cols:(width - first_x) source with
                | head :: _ -> head
                | [] -> source
              in
              let taken = String.length head in
              let left = String.sub source taken (String.length source - taken) in
              let rest = if String.equal left "" then rest else left :: rest in
              head :: List.concat_map (wrap_from ~cols:(width - next_x)) rest
        in
        (match texts with
         | [] | [ _ ] -> [ line ]
         | texts ->
             List.mapi
               (fun i text ->
                 let first = Int.equal i 0 in
                 { line with
                   key = (if first then line.key else None);
                   value = String_row { text; first } })
               texts)
  in
  List.concat_map wrap lines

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
              let cx = ref (if has_selection_gutter then rect.x + 2 else rect.x) in
              let max_indent_levels =
                max_indent_levels ~cols:(Int.max 0 (limit - !cx))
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
                (match line.value with
                 | String_row { first = false; text = _ } -> ()
                 | String_row { first = true; text = _ }
                 | Object_node _ | Array_node _ | String_val _ | Redacted_secret
                 | Int_val _ | Float_val _ | Bool_val _ | Null_val ->
                     Cell_grid.put_glyph ~clip:row_rect grid ~x:!cx ~y:py
                       ~style:muted_style
                       (if not line.collapsible then Glyph.Separator_dot
                        else if line.expanded then Glyph.Expand_open
                        else Glyph.Expand_closed));
                cx := !cx + 2
              end;
              (match line.key with
               | Some k when !cx < limit ->
                   let k_clean = Grapheme.reveal_hidden k in
                   let k_fit =
                     Grapheme.truncate_to_width
                       ~max_width:(key_cap ~cols:(limit - !cx)) k_clean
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
                      (Grapheme.reveal_hidden s)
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
                | String_row { text; first = _ } -> put_val str_style text
                | Redacted_secret -> put_val redact_style "[redacted]"
                | Int_val n -> put_val num_style (Int.to_string n)
                | Float_val f -> put_val num_style (Printf.sprintf "%g" f)
                | Bool_val b -> put_val lit_style (if b then "true" else "false")
                | Null_val -> put_val lit_style "null"
              end;
              paint (i + 1) rest
            end
      in
      paint 0 (List.drop start lines)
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
