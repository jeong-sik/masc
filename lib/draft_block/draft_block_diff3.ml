let ( let* ) = Result.bind

type 'a generic_hunk =
  | G_same of 'a list
  | G_changed of { base : 'a list; ours : 'a list; theirs : 'a list }

type 'a diff3_result =
  | Clean of 'a list
  | Conflict of 'a generic_hunk list

(* LCS alignment returning an array [match_b] of length [Array.length base]
   where [match_b.(bi) = Some si] iff [base.(bi)] aligns with [side.(si)]. *)
let lcs_match ~equal base side =
  let nb = Array.length base in
  let ns = Array.length side in
  let match_b = Array.make nb None in
  (* Strip common prefix and suffix in O(n) to keep DP table minimal. *)
  let prefix = ref 0 in
  while !prefix < nb && !prefix < ns && equal base.(!prefix) side.(!prefix) do
    match_b.(!prefix) <- Some !prefix;
    incr prefix
  done;
  let suffix = ref 0 in
  while
    !prefix + !suffix < nb
    && !prefix + !suffix < ns
    && equal base.(nb - 1 - !suffix) side.(ns - 1 - !suffix)
  do
    match_b.(nb - 1 - !suffix) <- Some (ns - 1 - !suffix);
    incr suffix
  done;
  let mid_b = nb - !prefix - !suffix in
  let mid_s = ns - !prefix - !suffix in
  if mid_b > 0 && mid_s > 0
  then (
    let dp = Array.make_matrix (mid_b + 1) (mid_s + 1) 0 in
    for i = mid_b - 1 downto 0 do
      for j = mid_s - 1 downto 0 do
        dp.(i).(j) <-
          (if equal base.(!prefix + i) side.(!prefix + j)
           then dp.(i + 1).(j + 1) + 1
           else Int.max dp.(i + 1).(j) dp.(i).(j + 1))
      done
    done;
    let rec backtrack i j =
      if i < mid_b && j < mid_s
      then (
        if equal base.(!prefix + i) side.(!prefix + j)
        then (
          match_b.(!prefix + i) <- Some (!prefix + j);
          backtrack (i + 1) (j + 1))
        else if dp.(i + 1).(j) >= dp.(i).(j + 1)
        then backtrack (i + 1) j
        else backtrack i (j + 1))
    in
    backtrack 0 0);
  match_b
;;

let slice arr from upto =
  if upto <= from
  then []
  else List.init (upto - from) (fun i -> arr.(from + i))
;;

let list_equal ~equal a b = List.equal equal a b

let merge_lines ~equal ~base ~ours ~theirs =
  let base_a = Array.of_list base in
  let ours_a = Array.of_list ours in
  let theirs_a = Array.of_list theirs in
  let nb = Array.length base_a in
  let no = Array.length ours_a in
  let nt = Array.length theirs_a in
  let match_o = lcs_match ~equal base_a ours_a in
  let match_t = lcs_match ~equal base_a theirs_a in
  let push_same acc xs =
    if xs = []
    then acc
    else (
      match acc with
      | G_same prev :: rest -> G_same (prev @ xs) :: rest
      | [] | G_changed _ :: _ -> G_same xs :: acc)
  in
  let emit_unstable acc b_slice o_slice t_slice =
    if b_slice = [] && o_slice = [] && t_slice = []
    then acc
    else if list_equal ~equal o_slice t_slice
    then push_same acc o_slice
    else if list_equal ~equal o_slice b_slice
    then push_same acc t_slice
    else if list_equal ~equal t_slice b_slice
    then push_same acc o_slice
    else G_changed { base = b_slice; ours = o_slice; theirs = t_slice } :: acc
  in
  let find_next_sync bi oi ti =
    let rec scan b =
      if b >= nb
      then None
      else (
        match match_o.(b), match_t.(b) with
        | Some o, Some t when o >= oi && t >= ti -> Some (b, o, t)
        | Some _, Some _ | Some _, None | None, Some _ | None, None ->
          scan (b + 1))
    in
    scan bi
  in
  let rec loop acc bi oi ti =
    match find_next_sync bi oi ti with
    | None ->
      let acc =
        emit_unstable
          acc
          (slice base_a bi nb)
          (slice ours_a oi no)
          (slice theirs_a ti nt)
      in
      List.rev acc
    | Some (sb, so, st) ->
      let acc =
        emit_unstable
          acc
          (slice base_a bi sb)
          (slice ours_a oi so)
          (slice theirs_a ti st)
      in
      let b_end = ref sb in
      let o_end = ref so in
      let t_end = ref st in
      while
        !b_end < nb
        && !o_end < no
        && !t_end < nt
        && match_o.(!b_end) = Some !o_end
        && match_t.(!b_end) = Some !t_end
      do
        incr b_end;
        incr o_end;
        incr t_end
      done;
      let acc = push_same acc (slice base_a sb !b_end) in
      loop acc !b_end !o_end !t_end
  in
  let hunks = loop [] 0 0 0 in
  let has_conflict =
    List.exists
      (function
        | G_changed _ -> true
        | G_same _ -> false)
      hunks
  in
  if not has_conflict
  then
    Clean
      (List.concat_map
         (function
           | G_same xs -> xs
           | G_changed _ -> [])
         hunks)
  else Conflict hunks
;;

type hunk =
  | Same of string list
  | Changed of { base : string list; ours : string list; theirs : string list }

let equal_hunk a b =
  match a, b with
  | Same x, Same y -> List.equal String.equal x y
  | Changed x, Changed y ->
    List.equal String.equal x.base y.base
    && List.equal String.equal x.ours y.ours
    && List.equal String.equal x.theirs y.theirs
  | Same _, Changed _ | Changed _, Same _ -> false
;;

let string_list_to_json xs = `List (List.map (fun s -> `String s) xs)

let string_list_of_json = function
  | `List items ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | `String s :: rest when String.is_valid_utf_8 s -> loop (s :: acc) rest
      | _ :: _ -> Error "hunk line must be valid UTF-8 string"
    in
    loop [] items
  | _ -> Error "expected array of strings"
;;

let hunk_to_json = function
  | Same lines ->
    `Assoc [ "kind", `String "same"; "lines", string_list_to_json lines ]
  | Changed { base; ours; theirs } ->
    `Assoc
      [ "kind", `String "changed"
      ; "base", string_list_to_json base
      ; "ours", string_list_to_json ours
      ; "theirs", string_list_to_json theirs
      ]
;;

let expect_fields allowed = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if
      List.length names <> List.length (List.sort_uniq String.compare names)
      || List.exists (fun name -> not (List.mem name allowed)) names
    then Error "duplicate or unknown hunk field"
    else Ok fields
  | _ -> Error "expected hunk object"
;;

let hunk_of_json json =
  let* raw =
    match json with
    | `Assoc fields -> Ok fields
    | _ -> Error "expected hunk object"
  in
  let* kind =
    match List.assoc_opt "kind" raw with
    | Some (`String k) -> Ok k
    | Some _ | None -> Error "missing hunk kind"
  in
  match kind with
  | "same" ->
    let* fields = expect_fields [ "kind"; "lines" ] json in
    let* lines =
      match List.assoc_opt "lines" fields with
      | Some j -> string_list_of_json j
      | None -> Error "missing same hunk lines"
    in
    Ok (Same lines)
  | "changed" ->
    let* fields = expect_fields [ "kind"; "base"; "ours"; "theirs" ] json in
    let get name =
      match List.assoc_opt name fields with
      | Some j -> string_list_of_json j
      | None -> Error ("missing changed hunk " ^ name)
    in
    let* base = get "base" in
    let* ours = get "ours" in
    let* theirs = get "theirs" in
    Ok (Changed { base; ours; theirs })
  | _ -> Error ("unknown hunk kind: " ^ kind)
;;

type block_merge_result =
  | Merged of Draft_block.body
  | Overlap of hunk list
  | Kind_changed

let map_hunks ~render hunks =
  List.map
    (function
      | G_same xs -> Same (List.map render xs)
      | G_changed { base; ours; theirs } ->
        Changed
          { base = List.map render base
          ; ours = List.map render ours
          ; theirs = List.map render theirs
          })
    hunks
;;

let whole_block_overlap ~base ~ours ~theirs =
  Overlap
    [ Changed
        { base = [ Draft_block_markdown.render_body base ]
        ; ours = [ Draft_block_markdown.render_body ours ]
        ; theirs = [ Draft_block_markdown.render_body theirs ]
        }
    ]
;;

let render_check_item (item : Draft_block.check_item) =
  let box = if item.checked then "[x]" else "[ ]" in
  Printf.sprintf "- %s %s" box (Draft_block.inline_to_string item.text)
;;

let render_table_row cells =
  let escape s =
    let buf = Buffer.create (String.length s) in
    String.iter
      (function
        | '|' -> Buffer.add_string buf "\\|"
        | '\n' -> Buffer.add_char buf ' '
        | c -> Buffer.add_char buf c)
      s;
    Buffer.contents buf
  in
  "| "
  ^ String.concat
      " | "
      (List.map (fun c -> escape (Draft_block.inline_to_string c)) cells)
  ^ " |"
;;

let merge_typed_list ~equal ~render ~build ~base ~ours ~theirs =
  match merge_lines ~equal ~base ~ours ~theirs with
  | Conflict hunks -> Overlap (map_hunks ~render hunks)
  | Clean merged ->
    (match build merged with
     | Ok body -> Merged body
     | Error _ ->
       Overlap
         [ Changed
             { base = List.map render base
             ; ours = List.map render ours
             ; theirs = List.map render theirs
             }
         ])
;;

let as_bullets = function
  | Draft_block.Bullets xs -> Some xs
  | Heading _ | Paragraph _ | Numbered _ | Checklist _ | Table _ | Code _
  | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider ->
    None
;;

let as_numbered = function
  | Draft_block.Numbered xs -> Some xs
  | Heading _ | Paragraph _ | Bullets _ | Checklist _ | Table _ | Code _
  | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider ->
    None
;;

let as_checklist = function
  | Draft_block.Checklist xs -> Some xs
  | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Table _ | Code _
  | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider ->
    None
;;

let as_table = function
  | Draft_block.Table t -> Some (t.header, t.rows)
  | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _ | Code _
  | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider ->
    None
;;

let as_code = function
  | Draft_block.Code c -> Some (c.language, c.text)
  | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _ | Table _
  | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider ->
    None
;;

let as_math = function
  | Draft_block.Math s -> Some s
  | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _ | Table _
  | Code _ | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Divider ->
    None
;;

let merge_body ~base ~ours ~theirs =
  if Draft_block.equal_body base ours
  then Merged theirs
  else if Draft_block.equal_body base theirs
  then Merged ours
  else if Draft_block.equal_body ours theirs
  then Merged ours
  else if
    not
      (Draft_block.equal_kind
         (Draft_block.kind_of_body base)
         (Draft_block.kind_of_body ours))
    || not
         (Draft_block.equal_kind
            (Draft_block.kind_of_body base)
            (Draft_block.kind_of_body theirs))
  then Kind_changed
  else (
    match base with
    | Draft_block.Bullets b ->
      (match as_bullets ours, as_bullets theirs with
       | Some o, Some t ->
         merge_typed_list
           ~equal:Draft_block.equal_inline
           ~render:(fun item -> "- " ^ Draft_block.inline_to_string item)
           ~build:Draft_block.bullets
           ~base:b
           ~ours:o
           ~theirs:t
       | Some _, None | None, Some _ | None, None -> Kind_changed)
    | Draft_block.Numbered b ->
      (match as_numbered ours, as_numbered theirs with
       | Some o, Some t ->
         merge_typed_list
           ~equal:Draft_block.equal_inline
           ~render:(fun item -> "1. " ^ Draft_block.inline_to_string item)
           ~build:Draft_block.numbered
           ~base:b
           ~ours:o
           ~theirs:t
       | Some _, None | None, Some _ | None, None -> Kind_changed)
    | Draft_block.Checklist b ->
      (match as_checklist ours, as_checklist theirs with
       | Some o, Some t ->
         merge_typed_list
           ~equal:Draft_block.equal_check_item
           ~render:render_check_item
           ~build:Draft_block.checklist
           ~base:b
           ~ours:o
           ~theirs:t
       | Some _, None | None, Some _ | None, None -> Kind_changed)
    | Draft_block.Table b ->
      (match as_table ours, as_table theirs with
       | Some (oh, orows), Some (th, trows) ->
         let build = function
           | header :: rows -> Draft_block.table ~header ~rows
           | [] -> Error Draft_block.No_columns
         in
         merge_typed_list
           ~equal:(List.equal Draft_block.equal_inline)
           ~render:render_table_row
           ~build
           ~base:(b.header :: b.rows)
           ~ours:(oh :: orows)
           ~theirs:(th :: trows)
       | Some _, None | None, Some _ | None, None -> Kind_changed)
    | Draft_block.Code b ->
      (match as_code ours, as_code theirs with
       | Some (ol, ot), Some (tl, tt) ->
         let merged_lang =
           if Option.equal String.equal b.language ol
           then Ok tl
           else if Option.equal String.equal b.language tl
           then Ok ol
           else if Option.equal String.equal ol tl
           then Ok ol
           else Error ()
         in
         (match merged_lang with
          | Error () -> whole_block_overlap ~base ~ours ~theirs
          | Ok language ->
            let split = String.split_on_char '\n' in
            let build lines =
              Draft_block.code ?language (String.concat "\n" lines)
            in
            merge_typed_list
              ~equal:String.equal
              ~render:Fun.id
              ~build
              ~base:(split b.text)
              ~ours:(split ot)
              ~theirs:(split tt))
       | Some _, None | None, Some _ | None, None -> Kind_changed)
    | Draft_block.Math b ->
      (match as_math ours, as_math theirs with
       | Some o, Some t ->
         let split = String.split_on_char '\n' in
         let build lines = Draft_block.math (String.concat "\n" lines) in
         merge_typed_list
           ~equal:String.equal
           ~render:Fun.id
           ~build
           ~base:(split b)
           ~ours:(split o)
           ~theirs:(split t)
       | Some _, None | None, Some _ | None, None -> Kind_changed)
    | Draft_block.Heading _
    | Draft_block.Paragraph _
    | Draft_block.Quote _
    | Draft_block.Callout _
    | Draft_block.Toggle _
    | Draft_block.Media _
    | Draft_block.Youtube _
    | Draft_block.Divider -> whole_block_overlap ~base ~ours ~theirs)
;;
