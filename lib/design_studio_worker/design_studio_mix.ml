module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Laws = Design_lines_laws
module Protocol = Design_studio_protocol
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

type role =
  | Base
  | Donor

type parent_pin = {
  design : string;
  draft : int;
  render : string;
}

type origin =
  | Base_line
  | Taken
  | Amended

type token_line = {
  name : string;
  facet : Foundation.facet option;
  value : string;
  dark : string option;
  because : string option;
  deps : string list;
  written : string;
  origin : origin;
  post_take_value : string;
  post_take_dark : string option;
}

type promise_line = {
  key : string;
  facet : Foundation.facet option;
  text : string;
  because : string option;
  deps : string list;
}

type foundation_view = {
  design : string;
  draft : int;
  render : string;
  name : string;
  about : string option;
  lines : token_line list;
  promises : promise_line list;
  order : string list;
}

type mix_request = {
  base : parent_pin;
  donor : parent_pin option;
  facets : Foundation.facet list;
  amend : (string * string) list;
  note : string;
}

type preview = {
  design : string;
  base : parent_pin;
  donor : parent_pin option;
  facets : Foundation.facet list;
  foundation : Foundation.t;
  lines : token_line list;
  promises : promise_line list;
  order : string list;
  pulled_deps : string list;
  changed_names : string list;
  stayed_names : string list;
  took : (Foundation.facet * string) list;
}

type draw_state =
  | Drawn
  | Drawing
  | Not_drawn

type applied = {
  draft : int;
  from : int;
  took : (Foundation.facet * string) list;
  state : draw_state;
  changed_names : string list;
  order : string list;
}

type error =
  | Missing_design of string
  | Missing_draft of { design : string; draft : int }
  | Parent_not_drawn of { role : role; design : string; draft : int }
  | Render_mismatch of {
      role : role;
      design : string;
      draft : int;
      expected : string;
      actual : string;
    }
  | Missing_donor_for_facets
  | No_foundation of { role : role; design : string; draft : int }
  | Unknown_token of string
  | Invalid_amend of { name : string; why : string }
  | Flawed_foundation of Foundation.flaw
  | No_changes
  | Storage of string

(* -- Render identity pinned strictly to the drawn pictures. -- *)

let render_id_of_drawn (drawn : Protocol.drawn) : string option =
  match drawn.shown with
  | [] -> None
  | shown ->
    let sorted =
      List.sort (fun (a : Protocol.shown) (b : Protocol.shown) -> String.compare a.frame b.frame) shown
    in
    Some
      (String.concat ","
         (List.map (fun (s : Protocol.shown) -> Printf.sprintf "%s:%s" s.frame s.picture) sorted))

let current_render (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) : string option =
  match Drawings.state kit.drawings { Drawings.draft; brief = design.brief } with
  | Drawings.Drawn drawn -> render_id_of_drawn drawn
  | Being_drawn | Not_drawn _ | Never_drawn -> None

(* -- Structured reading and safe amendment of foundation lines. -- *)

let is_space = function ' ' | '\t' -> true | _ -> false
let is_lower = function 'a' .. 'z' -> true | _ -> false
let is_digit = function '0' .. '9' -> true | _ -> false
let is_alpha = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false
let is_hex = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false

let is_ident_body = function 'a' .. 'z' | '0' .. '9' | '-' -> true | _ -> false

(* As in CSS, all that is beyond ASCII is a letter. *)
let is_letter c = is_alpha c || c = '_' || Char.code c >= 0x80

let has_forbidden_control text =
  String.exists (fun c ->
      let code = Char.code c in
      (code < 0x20 && c <> '\t') || code = 0x7f)
    text

(* Mirrors tools/design/src/foundation.ts splitReason outside quoted strings. *)
let split_reason text =
  let len = String.length text in
  let keyword = "because" in
  let klen = String.length keyword in
  let rec scan i in_quote =
    if i >= len then String.trim text, None
    else
      let c = text.[i] in
      if c = '"' then scan (i + 1) (not in_quote)
      else if (not in_quote) && is_space c && i + 1 + klen < len
              && String.equal (String.sub text (i + 1) klen) keyword
              && is_space text.[i + 1 + klen]
      then
        let left = String.trim (String.sub text 0 i) in
        let right = String.trim (String.sub text (i + 1 + klen) (len - i - 1 - klen)) in
        left, (if String.equal right "" then None else Some right)
      else scan (i + 1) in_quote
  in
  scan 0 false

(* Splits "light | dark: value" outside quoted strings. *)
let split_light_dark text =
  let len = String.length text in
  let rec find_pipes i in_quote acc =
    if i >= len then List.rev acc
    else
      let c = text.[i] in
      if c = '"' then find_pipes (i + 1) (not in_quote) acc
      else if (not in_quote) && c = '|' then find_pipes (i + 1) in_quote (i :: acc)
      else find_pipes (i + 1) in_quote acc
  in
  match find_pipes 0 false [] with
  | [] -> Ok (String.trim text, None)
  | [ pipe ] ->
    let light = String.trim (String.sub text 0 pipe) in
    let rest = String.trim (String.sub text (pipe + 1) (len - pipe - 1)) in
    let prefix = "dark:" in
    let plen = String.length prefix in
    if String.starts_with ~prefix rest then
      let dark = String.trim (String.sub rest plen (String.length rest - plen)) in
      if String.equal dark "" then Error "dark: 뒤에 값이 없습니다."
      else Ok (light, Some dark)
    else Error "'|' 뒤에는 'dark: 값' 형식을 써야 합니다."
  | _ :: _ :: _ -> Error "다크 모드 값은 하나만 적을 수 있습니다."

let parse_definition_written written =
  let len = String.length written in
  match String.index_opt written '=' with
  | None -> String.trim written, None, None
  | Some eq ->
    let rhs = String.sub written (eq + 1) (len - eq - 1) in
    let expr_part, because = split_reason rhs in
    (match split_light_dark expr_part with
     | Ok (value, dark) -> value, dark, because
     | Error (_ : string) -> expr_part, None, because)

(* -- Expression validator & dependency extractor matching tools/design/src/expression.ts. -- *)

type expr_tok =
  | Number of float * string
  | Word of string
  | Text of string
  | Bare of string  (* Words that cannot be the name of a line, such as [Noto Sans KR]. *)
  | Hex of string
  | Mark of string

let allowed_units = [ ""; "px"; "em"; "ms"; "%"; "deg" ]
let max_expr_tokens = 1000

let dedup_preserve_order items =
  let rec go seen acc = function
    | [] -> List.rev acc
    | item :: rest ->
      if List.mem item seen then go seen acc rest
      else go (item :: seen) (item :: acc) rest
  in
  go [] [] items

let tokenize_expr expr =
  let len = String.length expr in
  let rec skip_spaces i = if i < len && is_space expr.[i] then skip_spaces (i + 1) else i in
  let rec read_alnum i =
    if i < len && (is_digit expr.[i] || is_alpha expr.[i]) then read_alnum (i + 1) else i
  in
  let rec read_digits i = if i < len && is_digit expr.[i] then read_digits (i + 1) else i in
  let rec read_unit i =
    if i < len && (is_alpha expr.[i] || expr.[i] = '%') then read_unit (i + 1) else i
  in
  let rec read_ident i =
    if i < len && is_ident_body expr.[i] then read_ident (i + 1)
    else if i + 1 < len && expr.[i] = '.' && (is_lower expr.[i + 1] || is_digit expr.[i + 1]) then
      read_ident (i + 2)
    else i
  in
  let rec read_quote mark i =
    if i >= len then Error "따옴표가 닫히지 않았습니다."
    else if expr.[i] = mark then Ok i
    else read_quote mark (i + 1)
  in
  let is_word_body c = is_letter c || is_digit c in
  let rec read_word i =
    if i < len && (is_word_body expr.[i] || expr.[i] = '-') then read_word (i + 1) else i
  in
  let rec read_words i =
    let j = read_word i in
    let next = skip_spaces j in
    if next > j && next < len && is_word_body expr.[next] then read_words next else j
  in
  let is_single_mark = function
    | '+' | '-' | '*' | '/' | '(' | ')' | ',' | '|' | ':' -> true
    | _ -> false
  in
  let rec go i count acc =
    let i = skip_spaces i in
    if i >= len then Ok (List.rev acc)
    else if count >= max_expr_tokens then
      Error (Printf.sprintf "식은 토큰 %d개를 넘을 수 없습니다." max_expr_tokens)
    else
      let c = expr.[i] in
      let bare () =
        let j = read_words i in
        go j (count + 1) (Bare (String.sub expr i (j - i)) :: acc)
      in
      if c = '.' && i + 1 < len && expr.[i + 1] = '.' then go (i + 2) (count + 1) (Mark ".." :: acc)
      else if c = '#' then
        let j = read_alnum (i + 1) in
        if j = i + 1 then Error "'#' 뒤에 색상 값이 없습니다."
        else go j (count + 1) (Hex (String.sub expr i (j - i)) :: acc)
      else if is_digit c || (c = '.' && i + 1 < len && is_digit expr.[i + 1]) then
        let int_end = read_digits i in
        let num_end =
          if int_end < len && expr.[int_end] = '.' && int_end + 1 < len && is_digit expr.[int_end + 1] then
            read_digits (int_end + 1)
          else int_end
        in
        let unit_end = read_unit num_end in
        let num_text = String.sub expr i (num_end - i) in
        let unit = String.sub expr num_end (unit_end - num_end) in
        if not (List.mem unit allowed_units) then
          Error (Printf.sprintf "\"%s\" 단위는 쓸 수 없습니다. px, em, ms, %%, deg 중 하나를 써 주세요." unit)
        else
          (match Float.of_string_opt num_text with
           | Some value when Float.is_finite value ->
             go unit_end (count + 1) (Number (value, unit) :: acc)
           | Some _ | None -> Error "계산할 수 없는 숫자입니다.")
      else if is_lower c then
        let j = read_ident (i + 1) in
        if j < len && is_letter expr.[j] then bare ()
        else go j (count + 1) (Word (String.sub expr i (j - i)) :: acc)
      else if is_letter c then bare ()
      else if c = '"' || c = '\'' then
        let* close = read_quote c (i + 1) in
        let text = String.sub expr (i + 1) (close - i - 1) in
        go (close + 1) (count + 1) (Text text :: acc)
      else if is_single_mark c then go (i + 1) (count + 1) (Mark (String.make 1 c) :: acc)
      else
        let snippet = String.sub expr i (Int.min 24 (len - i)) in
        Error (Printf.sprintf "\"%s\" 부분을 읽을 수 없습니다." (String.trim snippet))
  in
  go 0 0 []

let is_valid_hex_colour text =
  let len = String.length text in
  (len = 4 || len = 5 || len = 7 || len = 9)
  && text.[0] = '#'
  &&
  let rec check i = if i >= len then true else is_hex text.[i] && check (i + 1) in
  check 1

let valid_family_name name =
  not
    (String.exists
       (fun c ->
          let code = Char.code c in
          c = '\\' || c = '<' || c = '"' || code < 0x20 || code = 0x7f)
       name)

let call_arity = function
  | "mix" -> Some 3
  | "alpha" -> Some 2
  | "over" -> Some 3
  | "clear" -> Some 3
  | "shadow" -> Some 4
  | _ -> None

type expr_reader = {
  tokens : expr_tok array;
  is_type : bool;  (* Whether a font can stand here without quotes. *)
  mutable pos : int;
}

let peek_tok r = if r.pos < Array.length r.tokens then Some r.tokens.(r.pos) else None

let next_tok r =
  if r.pos < Array.length r.tokens then (
    let tok = r.tokens.(r.pos) in
    r.pos <- r.pos + 1;
    Ok tok)
  else Error "값이 중간에 끝났습니다."

let sees_mark mark r =
  match peek_tok r with
  | Some (Mark m) -> String.equal m mark
  | Some (Number _ | Word _ | Text _ | Bare _ | Hex _) | None -> false

let take_mark mark r =
  if sees_mark mark r then (
    r.pos <- r.pos + 1;
    true)
  else false

let wants_mark mark r =
  if take_mark mark r then Ok () else Error (Printf.sprintf "\"%s\" 기호가 필요합니다." mark)

let parse_plain allowed r =
  let neg = take_mark "-" r in
  match next_tok r with
  | Ok (Number (value, unit)) ->
    (match List.assoc_opt unit allowed with
     | None -> Error (Printf.sprintf "%g%s 단위는 여기에 쓸 수 없습니다." value unit)
     | Some scale -> Ok (if neg then -.value *. scale else value *. scale))
  | Ok (Word _ | Text _ | Bare _ | Hex _ | Mark _) -> Error "숫자가 필요합니다."
  | Error _ as e -> e

(* One family of a list, in quotes or as words. [-apple-system] begins with a hyphen. *)
let parse_family r =
  let rec words read =
    match peek_tok r with
    | Some (Word word | Bare word) ->
      r.pos <- r.pos + 1;
      words (word :: read)
    | Some (Number _ | Text _ | Hex _ | Mark _) | None -> List.rev read
  in
  match peek_tok r with
  | Some (Text name) ->
    r.pos <- r.pos + 1;
    Ok name
  | Some (Number _ | Word _ | Bare _ | Hex _ | Mark _) | None ->
    let hyphen = if take_mark "-" r then "-" else "" in
    let read = words [] in
    (match List.find_opt (fun word -> String.contains word '.') read, read with
     | Some line, _ ->
       Error (Printf.sprintf "글꼴 목록에는 토큰 이름을 쓸 수 없습니다. %s 값을 따르게 하려면 그 이름만 써 주세요." line)
     | None, [] -> Error "글꼴 이름을 쉼표로 이어 써 주세요. 읽지 못하는 이름은 따옴표로 감싸 주세요."
     | None, _ :: _ -> Ok (hyphen ^ String.concat " " read))

let parse_face first r =
  let rec loop families =
    if take_mark "," r then
      let* family = parse_family r in
      loop (family :: families)
    else Ok families
  in
  let* families = loop [ first ] in
  if List.for_all valid_family_name families then Ok []
  else Error "글꼴 이름에는 따옴표, 역슬래시, '<', 제어 문자를 넣을 수 없습니다."

(* own(Pretendard, sans-serif): fonts that are drawn as large as they are by themselves. *)
let parse_own r =
  let* first = parse_family r in
  let* deps = parse_face first r in
  let+ () = wants_mark ")" r in
  deps

let parse_oklch r =
  let* l = parse_plain [ "", 1.; "%", 0.01 ] r in
  let* c = parse_plain [ "", 1.; "%", 0.004 ] r in
  let* (_h : float) = parse_plain [ "", 1.; "deg", 1. ] r in
  let* a = if take_mark "/" r then parse_plain [ "", 1.; "%", 0.01 ] r else Ok 1. in
  let* () = wants_mark ")" r in
  if l < 0. || l > 1. then Error "oklch 밝기는 0에서 1 사이여야 합니다."
  else if c < 0. then Error "oklch 채도는 0 이상이어야 합니다."
  else if a < 0. || a > 1. then Error "oklch 투명도는 0에서 1 사이여야 합니다."
  else Ok []

let parse_curve r =
  let rec read_points acc =
    let* p = parse_plain [ "", 1. ] r in
    let acc = p :: acc in
    if take_mark "," r then read_points acc else Ok (List.rev acc)
  in
  let* points = read_points [] in
  let* () = wants_mark ")" r in
  match points with
  | [ a; _b; c; _d ] ->
    if a < 0. || a > 1. || c < 0. || c > 1. then
      Error "curve의 첫 번째와 세 번째 숫자는 0에서 1 사이여야 합니다."
    else Ok []
  | [] | [ _ ] | [ _; _ ] | [ _; _; _ ] | _ :: _ :: _ :: _ :: _ :: _ ->
    Error "curve는 숫자 4개를 받습니다."

let rec parse_range r =
  let* left = parse_sum r in
  if take_mark ".." r then
    let+ right = parse_sum r in
    left @ right
  else Ok left

and parse_sum r =
  let rec loop acc =
    if take_mark "+" r || take_mark "-" r then
      let* right = parse_product r in
      loop (acc @ right)
    else Ok acc
  in
  let* first = parse_product r in
  loop first

and parse_product r =
  let rec loop acc =
    if take_mark "*" r || take_mark "/" r then
      let* right = parse_single r in
      loop (acc @ right)
    else Ok acc
  in
  let* first = parse_single r in
  loop first

and parse_single r =
  if take_mark "(" r then
    let* inner = parse_range r in
    let+ () = wants_mark ")" r in
    inner
  else if take_mark "-" r then parse_single r
  else
    match next_tok r with
    | Ok (Number _) -> Ok []
    | Ok (Hex hex) ->
      if is_valid_hex_colour hex then Ok []
      else Error (Printf.sprintf "%s은 올바른 16진 색상이 아닙니다." hex)
    | Ok (Text first) -> parse_face first r
    | Ok (Bare first) ->
      if r.is_type then parse_face first r
      else
        Error
          (Printf.sprintf
             "\"%s\" 부분은 값도 토큰 이름도 아닙니다. 토큰 이름은 소문자로 쓰고, 글꼴은 따옴표로 감싸 주세요." first)
    | Ok (Word word) ->
      if sees_mark "(" r then parse_call word r else Ok [ word ]
    | Ok (Mark mark) -> Error (Printf.sprintf "\"%s\" 앞에 값이 없습니다." mark)
    | Error _ as e -> e

and parse_call name r =
  let* () = wants_mark "(" r in
  if String.equal name "oklch" then parse_oklch r
  else if String.equal name "curve" then parse_curve r
  else if String.equal name "own" then parse_own r
  else
    match call_arity name with
    | None ->
      Error (Printf.sprintf "%s() 함수는 지원하지 않습니다. oklch, curve, own, mix, alpha, over, clear, shadow만 쓸 수 있습니다." name)
    | Some arity ->
      let rec read_args acc =
        let* arg = parse_sum r in
        let acc = arg :: acc in
        if take_mark "," r then read_args acc else Ok (List.rev acc)
      in
      let* args = read_args [] in
      let* () = wants_mark ")" r in
      if List.length args = arity then Ok (List.concat args)
      else Error (Printf.sprintf "%s()는 값 %d개를 받습니다." name arity)

(* One word in small letters is the name of a line. With a comma after it, it is a font. *)
let begins_families r =
  let rec listed i =
    if i >= Array.length r.tokens then false
    else
      match r.tokens.(i) with
      | Word _ | Bare _ -> listed (i + 1)
      | Mark mark -> String.equal mark ","
      | Number _ | Text _ | Hex _ -> false
  in
  r.is_type && listed (if sees_mark "-" r then 1 else 0)

let validate_and_extract_deps ~is_type expr =
  let* tokens = tokenize_expr expr in
  match tokens with
  | [] -> Error "값이 비어 있습니다."
  | _ :: _ ->
    let r = { tokens = Array.of_list tokens; is_type; pos = 0 } in
    let* deps =
      if begins_families r then
        let* first = parse_family r in
        parse_face first r
      else parse_range r
    in
    if r.pos < Array.length r.tokens then Error "값 뒤에 남는 토큰이 있습니다."
    else Ok (dedup_preserve_order deps)

let build_amended_line ~(post_take : Foundation.line) name raw_value =
  if has_forbidden_control raw_value then
    Error (Invalid_amend { name; why = "줄바꿈이나 제어 문자는 넣을 수 없습니다." })
  else
    let trimmed = String.trim raw_value in
    if String.equal trimmed "" then Error (Invalid_amend { name; why = "값이 비어 있습니다." })
    else
      match post_take.sort with
      | Foundation.Promise _ ->
        Error (Invalid_amend { name; why = "keep 약속 줄은 토큰 수정으로 바꿀 수 없습니다." })
      | Top | Under _ ->
        let _old_val, post_take_dark, post_take_because =
          parse_definition_written post_take.text.Foundation.written
        in
        let expr_part, new_because = split_reason trimmed in
        let deps_of value =
          Result.map_error
            (fun why -> Invalid_amend { name; why })
            (validate_and_extract_deps ~is_type:(post_take.sort = Foundation.Under Foundation.Type) value)
        in
        let* new_light, new_dark =
          Result.map_error (fun why -> Invalid_amend { name; why }) (split_light_dark expr_part)
        in
        let* light_deps = deps_of new_light in
        let effective_dark =
          match new_dark with
          | Some _ as d -> d
          | None -> post_take_dark
        in
        let* dark_deps =
          match effective_dark with
          | None -> Ok []
          | Some dark -> deps_of dark
        in
        let effective_because =
          match new_because with
          | Some _ as b -> b
          | None -> post_take_because
        in
        let dark_suffix = Option.fold ~none:"" ~some:(fun d -> " | dark: " ^ d) effective_dark in
        let because_suffix = Option.fold ~none:"" ~some:(fun b -> " because " ^ b) effective_because in
        let written = Printf.sprintf "%s = %s%s%s" post_take.key new_light dark_suffix because_suffix in
        let deps = dedup_preserve_order (light_deps @ dark_deps) in
        Ok
          {
            Laws.key = post_take.key;
            sort = post_take.sort;
            needs = deps;
            text = { Foundation.written; wrong = None };
          }

(* -- Loading and verifying pinned parents. -- *)

let load_pinned (kit : Kit.t) ~role ({ design = design_name; draft = draft_n; render } : parent_pin) =
  let* found =
    Result.map_error (fun why -> Storage why)
      (Store.read kit.store (fun db ->
           let* design = Designs.find db design_name in
           match design with
           | None -> Ok None
           | Some design ->
             let+ draft = Drafts.find db ~design:design_name draft_n in
             Some (design, draft)))
  in
  match found with
  | None -> Error (Missing_design design_name)
  | Some (_, None) -> Error (Missing_draft { design = design_name; draft = draft_n })
  | Some (design, Some draft) ->
    (match current_render kit design draft with
     | None -> Error (Parent_not_drawn { role; design = design_name; draft = draft_n })
     | Some actual when not (String.equal actual render) ->
       Error (Render_mismatch { role; design = design_name; draft = draft_n; expected = render; actual })
     | Some actual ->
       let+ words = Result.map_error (fun why -> Storage why) (Words.get kit.kept draft.words) in
       design, draft, words, actual)

let canonical_facets facets =
  List.filter (fun facet -> List.mem facet facets) Foundation.facets

let empty_foundation (design : Designs.t) : Foundation.t =
  { Foundation.name = design.name; about = None; lines = [] }

let split_lines_and_promises ~(base_lines : Foundation.line list) ~(post_take_lines : Foundation.line list)
    (lines : Foundation.line list) : token_line list * promise_line list =
  let find_in (collection : Foundation.line list) key = Laws.line_of String.equal key collection in
  let token_of facet (line : Foundation.line) =
    let value, dark, because = parse_definition_written line.text.Foundation.written in
    let post_take = find_in post_take_lines line.key in
    let base = find_in base_lines line.key in
    let post_take_value, post_take_dark =
      match post_take with
      | Some (pt : Foundation.line) ->
        let v, d, _ = parse_definition_written pt.text.Foundation.written in
        v, d
      | None -> value, dark
    in
    let origin =
      match post_take with
      | Some (pt : Foundation.line) when pt <> line -> Amended
      | Some (pt : Foundation.line) ->
        (match base with
         | Some (b : Foundation.line) when b = pt -> Base_line
         | Some _ | None -> Taken)
      | None -> Amended
    in
    Either.Left
      {
        name = line.key;
        facet;
        value;
        dark;
        because;
        deps = line.needs;
        written = line.text.Foundation.written;
        origin;
        post_take_value;
        post_take_dark;
      }
  in
  let tokens, promises =
    List.partition_map
      (fun (line : Foundation.line) ->
         match line.sort with
         | Foundation.Promise facet ->
           let _expr, because = split_reason line.text.Foundation.written in
           Either.Right { key = line.key; facet; text = line.text.Foundation.written; because; deps = line.needs }
         | Top -> token_of None line
         | Under facet -> token_of (Some facet) line)
      lines
  in
  tokens, promises

(* -- Read foundation of one pinned draft. -- *)

let read_foundation (kit : Kit.t) (pin : parent_pin) : (foundation_view, error) result =
  let* design, draft, words, actual_render = load_pinned kit ~role:Base pin in
  let foundation = Option.value words.Words.foundation ~default:(empty_foundation design) in
  let* order =
    Result.map_error (fun flaw -> Flawed_foundation flaw) (Foundation.order words.Words.foundation)
  in
  let lines, promises =
    split_lines_and_promises ~base_lines:foundation.lines ~post_take_lines:foundation.lines foundation.lines
  in
  Ok
    {
      design = design.name;
      draft = draft.n;
      render = actual_render;
      name = foundation.name;
      about = foundation.about;
      lines;
      promises;
      order;
    }

(* -- Deterministic mix computation (take + amend + order). -- *)

let apply_ordered_amends (crossed : Foundation.t) (amends : (string * string) list) =
  let rec collect current acc = function
    | [] -> Ok (List.rev acc)
    | (name, raw_value) :: rest ->
      (match Laws.line_of String.equal name crossed.lines, Laws.line_of String.equal name current with
       | Some post_take, Some (_ : Foundation.line) ->
         let* updated = build_amended_line ~post_take name raw_value in
         let change = Laws.Put updated in
         (match Laws.amend String.equal [ change ] current with
          | Laws.Amended next_lines -> collect next_lines (change :: acc) rest
          | Not_there missing -> Error (Unknown_token missing))
       | None, (Some _ | None) | Some _, None -> Error (Unknown_token name))
  in
  let* changes = collect crossed.lines [] amends in
  match Foundation.amend changes crossed with
  | Ok amended -> Ok amended
  | Error missing -> Error (Unknown_token missing)

let compute_mix (kit : Kit.t) ({ base; donor; facets; amend; note = _ } : mix_request) =
  let* base_design, base_draft, base_words, verified_base_render = load_pinned kit ~role:Base base in
  let verified_base = { base with render = verified_base_render } in
  let facets = canonical_facets facets in
  let* donor_loaded =
    match donor with
    | None ->
      if facets <> [] then Error Missing_donor_for_facets
      else Ok None
    | Some donor_pin ->
      let+ donor_design, donor_draft, donor_words, verified_donor_render =
        load_pinned kit ~role:Donor donor_pin
      in
      Some (donor_design, donor_draft, donor_words, { donor_pin with render = verified_donor_render })
  in
  let base_foundation = Option.value base_words.Words.foundation ~default:(empty_foundation base_design) in
  let* crossed, stayed_names, took, verified_donor, pulled_deps =
    match donor_loaded with
    | None -> Ok (base_foundation, [], [], None, [])
    | Some (donor_design, donor_draft, donor_words, verified_donor) ->
      if facets = [] then Ok (base_foundation, [], [], Some verified_donor, [])
      else
        (match donor_words.Words.foundation with
         | None ->
           Error (No_foundation { role = Donor; design = donor_design.name; draft = donor_draft.n })
         | Some donor_foundation ->
           let taken = List.map (fun facet -> facet, donor_foundation) facets in
           let crossed, stayed = Foundation.cross taken base_foundation in
           let donor_addr = Address.draft donor_design.name donor_draft.n in
           let took = List.map (fun facet -> facet, donor_addr) facets in
           let base_keys = Laws.keys base_foundation.lines in
           let is_requested_facet = function
             | Foundation.Under f -> List.mem f facets
             | Top | Promise _ -> false
           in
           let pulled =
             List.filter_map
               (fun (line : Foundation.line) ->
                  if (not (List.mem line.key base_keys)) && not (is_requested_facet line.sort) then
                    Some line.key
                  else None)
               crossed.lines
           in
           Ok (crossed, stayed, took, Some verified_donor, pulled))
  in
  let* amended = apply_ordered_amends crossed amend in
  let* order =
    Result.map_error (fun flaw -> Flawed_foundation flaw) (Foundation.order (Some amended))
  in
  let lines, promises =
    split_lines_and_promises ~base_lines:base_foundation.lines ~post_take_lines:crossed.lines amended.lines
  in
  let changed_names = Foundation.changed base_words.Words.foundation (Some amended) in
  let preview =
    {
      design = base_design.name;
      base = verified_base;
      donor = verified_donor;
      facets;
      foundation = amended;
      lines;
      promises;
      order;
      pulled_deps;
      changed_names;
      stayed_names;
      took;
    }
  in
  Ok (base_design, base_draft, base_words, preview)

let preview_mix (kit : Kit.t) (req : mix_request) : (preview, error) result =
  let+ _base_design, _base_draft, _base_words, preview = compute_mix kit req in
  preview

(* -- Persisting a new immutable mixed draft and initiating drawing. -- *)

let operator_who = "operator"

let parent_pin_json ({ design; draft; render } : parent_pin) : Yojson.Safe.t =
  `Assoc [ "design", `String design; "draft", `Int draft; "render", `String render ]

let call_of_request (req : mix_request) words_sha : Drafts.call =
  let donor_json = Option.fold ~none:`Null ~some:parent_pin_json req.donor in
  let facets_json =
    `List (List.map (fun f -> `String (Foundation.facet_text f)) (canonical_facets req.facets))
  in
  let amend_json = `List (List.map (fun (k, v) -> `List [ `String k; `String v ]) req.amend) in
  let payload =
    `Assoc
      [
        "tool", `String "mix_apply";
        "base", parent_pin_json req.base;
        "donor", donor_json;
        "facets", facets_json;
        "amend", amend_json;
        "note", `String req.note;
        "words", `String words_sha;
      ]
  in
  { Drafts.who = operator_who; hash = Bytes.name (Yojson.Safe.to_string (Yojson.Safe.sort payload)) }

let apply_mix (kit : Kit.t) (req : mix_request) : (applied, error) result =
  let* base_design, base_draft, base_words, preview = compute_mix kit req in
  let new_words = { base_words with Words.foundation = Some preview.foundation } in
  if (Option.is_none base_words.Words.foundation && preview.foundation.Foundation.lines = []) || new_words = base_words
  then Error No_changes
  else
    let* words_sha = Result.map_error (fun why -> Storage why) (Words.put kit.kept new_words) in
    let call = call_of_request req words_sha in
    let change =
      {
        Drafts.marks = None;
        edited = preview.changed_names;
        stayed = preview.stayed_names;
      }
    in
    let fresh =
      {
        Drafts.came_from = Some (base_draft.n, change);
        took = preview.took;
        wears = None;
        words = words_sha;
        frames = base_draft.frames;
        note = req.note;
        read_off = None;
      }
    in
    let* numbered =
      Result.map_error (fun why -> Storage why)
        (Store.write kit.store (fun db ->
             Drafts.keep db kit.names ~design:base_design.name ~now:(kit.now ()) call fresh))
    in
    let n = match numbered with Design_records_laws.Next n | Already n -> n in
    let* saved_opt =
      Result.map_error (fun why -> Storage why)
        (Store.read kit.store (fun db -> Drafts.find db ~design:base_design.name n))
    in
    let* saved =
      Option.to_result saved_opt
        ~none:(Storage (Printf.sprintf "saved mixed draft %s/%d is missing" base_design.name n))
    in
    let state =
      match Drawings.make kit.drawings { Drawings.draft = saved; brief = base_design.brief } ~fetch:true ~until:kit.until with
      | Ok _ -> Drawn
      | Error Drawings.Goes_on -> Drawing
      | Error (Drawings.Records _ | Flawed _ | Unanswered _) -> Not_drawn
    in
    Ok
      {
        draft = saved.n;
        from = base_draft.n;
        took = saved.took;
        state;
        changed_names = preview.changed_names;
        order = preview.order;
      }

(* -- Wire JSON formatting and Korean operator error messages. -- *)

let draw_state_text = function
  | Drawn -> "drawn"
  | Drawing -> "drawing"
  | Not_drawn -> "not_drawn"

let origin_text = function
  | Base_line -> "base"
  | Taken -> "taken"
  | Amended -> "amended"

let or_null f = Option.fold ~none:`Null ~some:f
let string_list items : Yojson.Safe.t = `List (List.map (fun s -> `String s) items)

let facet_opt_json facet = or_null (fun f -> `String (Foundation.facet_text f)) facet

let token_line_to_json
    { name; facet; value; dark; because; deps; written; origin; post_take_value; post_take_dark } :
    Yojson.Safe.t =
  `Assoc
    [
      "name", `String name;
      "facet", facet_opt_json facet;
      "value", `String value;
      "dark", or_null (fun s -> `String s) dark;
      "because", or_null (fun s -> `String s) because;
      "deps", string_list deps;
      "written", `String written;
      "origin", `String (origin_text origin);
      "post_take_value", `String post_take_value;
      "post_take_dark", or_null (fun s -> `String s) post_take_dark;
    ]

let promise_line_to_json { key; facet; text; because; deps } : Yojson.Safe.t =
  `Assoc
    [
      "key", `String key;
      "facet", facet_opt_json facet;
      "text", `String text;
      "because", or_null (fun s -> `String s) because;
      "deps", string_list deps;
    ]

let foundation_view_to_json { design; draft; render; name; about; lines; promises; order } :
    Yojson.Safe.t =
  `Assoc
    [
      "design", `String design;
      "draft", `Int draft;
      "render", `String render;
      "name", `String name;
      "about", or_null (fun s -> `String s) about;
      "lines", `List (List.map token_line_to_json lines);
      "promises", `List (List.map promise_line_to_json promises);
      "order", string_list order;
    ]

let preview_to_json
    {
      design;
      base;
      donor;
      facets;
      foundation;
      lines;
      promises;
      order;
      pulled_deps;
      changed_names;
      stayed_names;
      took;
    } : Yojson.Safe.t =
  `Assoc
    [
      "design", `String design;
      "base", parent_pin_json base;
      "donor", or_null parent_pin_json donor;
      "facets", string_list (List.map Foundation.facet_text facets);
      "lines", `List (List.map token_line_to_json lines);
      "promises", `List (List.map promise_line_to_json promises);
      "order", string_list order;
      "pulled_deps", string_list pulled_deps;
      "changed_names", string_list changed_names;
      "stayed_names", string_list stayed_names;
      "took", Drafts.took_json took;
      "text", `String (Foundation.text foundation);
    ]

let applied_to_json { draft; from; took; state; changed_names = _; order = _ } : Yojson.Safe.t =
  `Assoc
    [
      "draft", `Int draft;
      "from", `Int from;
      "took", Drafts.took_json took;
      "state", `String (draw_state_text state);
    ]

let role_label = function
  | Base -> "기준 시안"
  | Donor -> "가져올 시안"

let flaw_message = function
  | Foundation.Cannot_be_read _ -> "토대에 읽을 수 없는 줄이 있습니다."
  | Decided_twice name -> Printf.sprintf "토대에 %s 줄이 두 번 있습니다." name
  | One_in_css { first; later } ->
    Printf.sprintf "토대의 두 이름이 CSS에서 같습니다: %s, %s" first later
  | Lacks { who; what } -> Printf.sprintf "토대의 %s 줄에 필요한 %s 줄이 없습니다." who what
  | Runs_in_a_circle names -> "토대의 줄들이 서로를 필요로 합니다: " ^ String.concat ", " names

let error_message = function
  | Missing_design name -> Printf.sprintf "%s 디자인을 찾지 못했습니다." name
  | Missing_draft { design; draft } -> Printf.sprintf "%s/%d 시안을 찾지 못했습니다." design draft
  | Parent_not_drawn { role; design; draft } ->
    Printf.sprintf "%s(%s/%d)의 그림이 아직 없습니다." (role_label role) design draft
  | Render_mismatch { role; design; draft; expected = _; actual = _ } ->
    Printf.sprintf
      "%s(%s/%d)이 다시 그려졌습니다. 화면을 새로 고친 뒤 다시 시도해 주세요."
      (role_label role) design draft
  | Missing_donor_for_facets -> "항목을 가져오려면 가져올 시안을 먼저 골라 주세요."
  | No_foundation { role; design; draft } ->
    Printf.sprintf "%s(%s/%d)에 토대가 없습니다." (role_label role) design draft
  | Unknown_token name -> Printf.sprintf "토대에 %s 항목이 없습니다." name
  | Invalid_amend { name; why } -> Printf.sprintf "%s 값을 고칠 수 없습니다: %s" name why
  | Flawed_foundation flaw -> flaw_message flaw
  | No_changes -> "바뀐 내용이 없습니다."
  | Storage (_ : string) -> "저장된 기록을 읽거나 쓰지 못했습니다."
