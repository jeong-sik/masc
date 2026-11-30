type node =
  | Set of { negated : bool; ranges : (int * int) list }
  | Seq of node list
  | Alt of node * node list
  | Repeat of { body : node; min : int; max : int option }
  | Input_start
  | Input_end

(* The automaton a pattern compiles to. A [Code_point] state reads one code
   point; the others move without reading. *)
type state =
  | Code_point of { negated : bool; ranges : (int * int) list; next : int }
  | Split of int * int
  | At_start of int
  | At_end of int
  | Accept

type t = { states : state array; start : int }

let ( let* ) = Result.bind

(* The code point at byte [i] and its length in bytes. Yojson writes an
   escaped lone surrogate such as \uDC00 as ED B0 80, which UTF-8 forbids;
   those three bytes read as the surrogate, the code point ECMA-262 sees. *)
let decode text i =
  let byte k = Char.code text.[k] in
  if i + 2 < String.length text && byte i = 0xED && byte (i + 1) land 0xE0 = 0xA0
     && byte (i + 2) land 0xC0 = 0x80
  then (0xD000 lor ((byte (i + 1) land 0x3F) lsl 6) lor (byte (i + 2) land 0x3F), 3)
  else
    let decoded = String.get_utf_8_uchar text i in
    ( (if Uchar.utf_decode_is_valid decoded then Uchar.to_int (Uchar.utf_decode_uchar decoded)
       else 0xFFFD),
      Uchar.utf_decode_length decoded )

let code_points text =
  let rec go i acc =
    if i >= String.length text then Array.of_list (List.rev acc)
    else
      let cp, length = decode text i in
      go (i + length) (cp :: acc)
  in
  go 0 []

(* SyntaxCharacter of ECMA-262 §22.2.1. Under the u flag an IdentityEscape
   is one of these or '/'. *)
let syntax_char cp = cp < 128 && String.contains "^$\\.*+?()[]{}|" (Char.chr cp)
let escapable cp = syntax_char cp || cp = Char.code '/'
let literal cp = Set { negated = false; ranges = [ (cp, cp) ] }

(* '.' matches any code point but a LineTerminator (ECMA-262 §22.2.2.7). *)
let dot = Set { negated = true; ranges = [ (0x0A, 0x0A); (0x0D, 0x0D); (0x2028, 0x2029) ] }

(* compile refuses a pattern whose counted repetitions expand it past this
   many states, so building the automaton and one pass over a string stay
   small. *)
let max_states = 100_000

(* The states [node] expands to, capped just past [max_states] so a count
   cannot overflow. *)
let rec size node =
  let cap x = Int.min x (max_states + 1) in
  match node with
  | Set _ | Input_start | Input_end -> 1
  | Seq nodes -> cap (List.fold_left (fun acc node -> acc + size node) 0 nodes)
  | Alt (first, rest) -> cap (List.fold_left (fun acc node -> acc + size node + 1) (size first) rest)
  | Repeat { body; min; max } ->
    (* An iteration of a body with no state still costs [emit] a step, so it
       counts as one: ((){999999}){999} would otherwise pass the cap. *)
    let body = Int.max 1 (size body) in
    let optional = match max with None -> body + 1 | Some max -> (body + 1) * (max - min) in
    cap ((body * min) + optional)

(* [emit node next] adds the states of [node], whose paths go on to state
   [next], and returns the state they start from. Past [min], an iteration
   is optional; ECMA-262 also refuses an iteration there that reads nothing,
   but such an iteration ends where skipping it does, so the strings that
   match are the same. *)
let program root =
  let states = Dynarray.create () in
  let add state =
    Dynarray.add_last states state;
    Dynarray.length states - 1
  in
  let rec emit node next =
    match node with
    | Set { negated; ranges } -> add (Code_point { negated; ranges; next })
    | Seq nodes -> List.fold_right emit nodes next
    | Alt (first, rest) ->
      List.fold_left (fun entry node -> add (Split (emit node next, entry))) (emit first next) rest
    | Repeat { body; min; max } ->
      let optional =
        match max with
        | None ->
          (* The loop state is set once its body, which returns to it, exists. *)
          let loop = add Accept in
          Dynarray.set states loop (Split (emit body loop, next));
          loop
        | Some max ->
          let rec copies k entry = if k = 0 then entry else copies (k - 1) (add (Split (emit body entry, next))) in
          copies (max - min) next
      in
      let rec required k entry = if k = 0 then entry else required (k - 1) (emit body entry) in
      required min optional
    | Input_start -> add (At_start next)
    | Input_end -> add (At_end next)
  in
  let accept = add Accept in
  let start = emit root accept in
  { states = Dynarray.to_array states; start }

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
    let rec more j rest =
      if is j '|' then
        let* next, k = sequence (j + 1) [] in
        more k (next :: rest)
      else Ok ((match rest with [] -> first | _ :: _ -> Alt (first, List.rev rest)), j)
    in
    more j []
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
  if j <> n then fail j "unbalanced )"
  else if size root > max_states then
    Error (Printf.sprintf "expands to more than %d states" max_states)
  else Ok (program root)

let in_set ~negated ranges cp =
  List.exists (fun (low, high) -> cp >= low && cp <= high) ranges <> negated

(* Runs every path of the automaton at once (Thompson's construction), so
   each code point costs at most one visit per state. [seen.(s) = at] marks
   state [s] as already live at byte [at]. *)
let search { states; start } text =
  let length = String.length text in
  let seen = Array.make (Array.length states) (-1) in
  let pending = Stack.create () in
  (* Adds to [live] the reading states [state] reaches at byte [at] without
     reading; true when one of the paths accepts. *)
  let reach live at state =
    let accepted = ref false in
    Stack.push state pending;
    while not (Stack.is_empty pending) do
      let s = Stack.pop pending in
      if seen.(s) <> at then begin
        seen.(s) <- at;
        match states.(s) with
        | Split (first, second) ->
          Stack.push second pending;
          Stack.push first pending
        | At_start next -> if at = 0 then Stack.push next pending
        | At_end next -> if at = length then Stack.push next pending
        | Code_point _ -> Dynarray.add_last live s
        | Accept -> accepted := true
      end
    done;
    !accepted
  in
  (* [live] holds the reading states live at byte [at]; [spare] is empty. A
     match may begin at any byte, so each one also starts a path. *)
  let rec scan at live spare =
    if reach live at start then true
    else if at >= length then false
    else begin
      let cp, width = decode text at in
      let next_at = at + width in
      let accepted =
        Dynarray.fold_left (fun accepted s ->
          match states.(s) with
          | Code_point { negated; ranges; next } when in_set ~negated ranges cp ->
            reach spare next_at next || accepted
          | Code_point _ | Split _ | At_start _ | At_end _ | Accept -> accepted)
          false live
      in
      Dynarray.clear live;
      accepted || scan next_at spare live
    end
  in
  scan 0 (Dynarray.create ()) (Dynarray.create ())
