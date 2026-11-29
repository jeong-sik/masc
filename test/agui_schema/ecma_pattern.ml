type node =
  | Set of { negated : bool; ranges : (int * int) list }
  | Seq of node list
  | Alt of node list
  | Repeat of { body : node; min : int; max : int option }
  | Input_start
  | Input_end

type t = node

let ( let* ) = Result.bind

let code_points text =
  let rec go i acc =
    if i >= String.length text then Array.of_list (List.rev acc)
    else
      let decoded = String.get_utf_8_uchar text i in
      let cp =
        if Uchar.utf_decode_is_valid decoded then Uchar.to_int (Uchar.utf_decode_uchar decoded)
        else 0xFFFD
      in
      go (i + Uchar.utf_decode_length decoded) (cp :: acc)
  in
  go 0 []

(* SyntaxCharacter of ECMA-262 §22.2.1. Under the u flag an IdentityEscape
   is one of these or '/'. *)
let syntax_char cp = cp < 128 && String.contains "^$\\.*+?()[]{}|" (Char.chr cp)
let escapable cp = syntax_char cp || cp = Char.code '/'
let literal cp = Set { negated = false; ranges = [ (cp, cp) ] }

(* '.' matches any code point but a LineTerminator (ECMA-262 §22.2.2.7). *)
let dot = Set { negated = true; ranges = [ (0x0A, 0x0A); (0x0D, 0x0D); (0x2028, 0x2029) ] }

let compile source =
  let cps = code_points source in
  let n = Array.length cps in
  let at i = if i < n then Some cps.(i) else None in
  let is i c = at i = Some (Char.code c) in
  let fail i reason = Error (Printf.sprintf "at code point %d: %s" i reason) in
  let rec digits i acc =
    match at i with
    | Some cp when cp >= Char.code '0' && cp <= Char.code '9' ->
      digits (i + 1) ((acc * 10) + cp - Char.code '0')
    | Some _ | None -> (acc, i)
  in
  let read_count i =
    let value, next = digits i 0 in
    if next = i || next - i > 6 then fail i "a {n,m} count needs 1 to 6 digits" else Ok (value, next)
  in
  let quantifier i =
    let* bounds, next =
      match at i with
      | Some 0x2A -> Ok (Some (0, None), i + 1)
      | Some 0x2B -> Ok (Some (1, None), i + 1)
      | Some 0x3F -> Ok (Some (0, Some 1), i + 1)
      | Some 0x7B ->
        let* low, j = read_count (i + 1) in
        if is j '}' then Ok (Some (low, Some low), j + 1)
        else if is j ',' && is (j + 1) '}' then Ok (Some (low, None), j + 2)
        else if is j ',' then
          let* high, k = read_count (j + 1) in
          if not (is k '}') then fail k "expected } to close {n,m}"
          else if high < low then fail i "{n,m} needs n <= m"
          else Ok (Some (low, Some high), k + 1)
        else fail j "expected } or , in {n,m}"
      | Some _ | None -> Ok (None, i)
    in
    match bounds with
    | Some _ when is next '?' -> fail next "lazy quantifiers are not supported"
    | Some _ | None -> Ok (bounds, next)
  in
  let class_atom i =
    match at i with
    | Some 0x5C ->
      (match at (i + 1) with
       | Some cp when escapable cp || cp = Char.code '-' -> Ok (cp, i + 2)
       | Some _ | None -> fail i "only a syntax character or - may follow \\ in a class")
    | Some 0x5B -> fail i "escape [ inside a class"
    | Some 0x2D -> fail i "escape - inside a class unless it joins a range"
    | Some cp -> Ok (cp, i + 1)
    | None -> fail i "unterminated class"
  in
  let rec class_items i acc =
    match at i with
    | Some 0x5D when acc <> [] -> Ok (List.rev acc, i + 1)
    | Some 0x5D -> fail i "an empty class is not supported"
    | Some _ | None ->
      let* low, j = class_atom i in
      if is j '-' && not (is (j + 1) ']') then
        let* high, k = class_atom (j + 1) in
        if high < low then fail i "a class range needs low <= high"
        else class_items k ((low, high) :: acc)
      else class_items j ((low, low) :: acc)
  in
  let rec alternation i =
    let* first, j = sequence i [] in
    let rec more j acc =
      if is j '|' then
        let* next, k = sequence (j + 1) [] in
        more k (next :: acc)
      else Ok ((match acc with [ single ] -> single | _ :: _ | [] -> Alt (List.rev acc)), j)
    in
    more j [ first ]
  and sequence i acc =
    match at i with
    | None | Some 0x7C | Some 0x29 -> Ok (Seq (List.rev acc), i)
    | Some _ ->
      let* node, quantifiable, j = atom i in
      let* bounds, k = quantifier j in
      (match bounds, quantifiable with
       | None, _ -> sequence k (node :: acc)
       | Some (min, max), true -> sequence k (Repeat { body = node; min; max } :: acc)
       | Some _, false -> fail j "an anchor cannot be repeated")
  and atom i =
    match at i with
    | Some 0x28 when is (i + 1) '?' -> fail i "(? groups are not supported"
    | Some 0x28 ->
      let* inner, j = alternation (i + 1) in
      if is j ')' then Ok (inner, true, j + 1) else fail j "expected )"
    | Some 0x5B ->
      let negated = is (i + 1) '^' in
      let* ranges, j = class_items (if negated then i + 2 else i + 1) [] in
      Ok (Set { negated; ranges }, true, j)
    | Some 0x5E -> Ok (Input_start, false, i + 1)
    | Some 0x24 -> Ok (Input_end, false, i + 1)
    | Some 0x2E -> Ok (dot, true, i + 1)
    | Some 0x5C ->
      (match at (i + 1) with
       | Some cp when escapable cp -> Ok (literal cp, true, i + 2)
       | Some _ | None -> fail i "only a syntax character or / may follow \\")
    | Some cp when syntax_char cp -> fail i (Printf.sprintf "%c needs an escape here" (Char.chr cp))
    | Some cp -> Ok (literal cp, true, i + 1)
    | None -> fail i "unexpected end"
  in
  let* root, j = alternation 0 in
  if j = n then Ok root else fail j "unbalanced )"

let in_set ~negated ranges cp =
  List.exists (fun (low, high) -> cp >= low && cp <= high) ranges <> negated

let search pattern text =
  let cps = code_points text in
  let n = Array.length cps in
  let rec go node i k =
    match node with
    | Set { negated; ranges } -> i < n && in_set ~negated ranges cps.(i) && k (i + 1)
    | Seq nodes -> sequence nodes i k
    | Alt nodes -> List.exists (fun node -> go node i k) nodes
    | Repeat { body; min; max } -> repeat body min max i k
    | Input_start -> i = 0 && k i
    | Input_end -> i = n && k i
  and sequence nodes i k =
    match nodes with [] -> k i | node :: rest -> go node i (fun j -> sequence rest j k)
  (* Past [min], an iteration must consume input: an empty one leaves the
     position where stopping already leaves it, and allowing it would loop. *)
  and repeat body min max i k =
    let remaining = Option.map (fun max -> max - 1) max in
    if min > 0 then go body i (fun j -> repeat body (min - 1) remaining j k)
    else
      (match max with
       | Some 0 -> false
       | Some _ | None -> go body i (fun j -> j > i && repeat body 0 remaining j k))
      || k i
  in
  let rec from start = start <= n && (go pattern start (fun _ -> true) || from (start + 1)) in
  from 0
