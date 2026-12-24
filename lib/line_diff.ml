(* Hirschberg: the longest common lines in memory linear in the two texts. *)

type line =
  | Context of
      { old_line : int
      ; new_line : int
      ; text : string
      }
  | Removed of
      { old_line : int
      ; text : string
      }
  | Added of
      { new_line : int
      ; text : string
      }

type hunk =
  { old_start : int
  ; old_count : int
  ; new_start : int
  ; new_count : int
  ; lines : line list
  }

let context_lines = 3

let lcs_row ~reverse a a0 a_len b b0 b_len =
  let prev = Array.make (b_len + 1) 0 in
  let curr = Array.make (b_len + 1) 0 in
  for i = 0 to a_len - 1 do
    let ai = if reverse then a.(a0 + a_len - 1 - i) else a.(a0 + i) in
    curr.(0) <- 0;
    for j = 0 to b_len - 1 do
      let bj = if reverse then b.(b0 + b_len - 1 - j) else b.(b0 + j) in
      curr.(j + 1)
      <- (if String.equal ai bj
          then prev.(j) + 1
          else Int.max prev.(j + 1) curr.(j))
    done;
    Array.blit curr 0 prev 0 (b_len + 1)
  done;
  prev
;;

let rec hirschberg a a0 a_len b b0 b_len acc =
  let p = ref 0 in
  while !p < a_len && !p < b_len && String.equal a.(a0 + !p) b.(b0 + !p) do
    incr p
  done;
  let acc = ref acc in
  for k = 0 to !p - 1 do
    acc :=
      Context { old_line = a0 + k + 1; new_line = b0 + k + 1; text = a.(a0 + k) }
      :: !acc
  done;
  let a0' = a0 + !p in
  let a_len' = a_len - !p in
  let b0' = b0 + !p in
  let b_len' = b_len - !p in
  let s = ref 0 in
  while
    !s < a_len'
    && !s < b_len'
    && String.equal a.(a0' + a_len' - 1 - !s) b.(b0' + b_len' - 1 - !s)
  do
    incr s
  done;
  let a_mid = a_len' - !s in
  let b_mid = b_len' - !s in
  let mid_acc =
    if a_mid = 0
    then (
      let cur = ref !acc in
      for j = 0 to b_mid - 1 do
        cur := Added { new_line = b0' + j + 1; text = b.(b0' + j) } :: !cur
      done;
      !cur)
    else if b_mid = 0
    then (
      let cur = ref !acc in
      for i = 0 to a_mid - 1 do
        cur := Removed { old_line = a0' + i + 1; text = a.(a0' + i) } :: !cur
      done;
      !cur)
    else if a_mid = 1
    then (
      let target = a.(a0') in
      let found = ref (-1) in
      let j = ref 0 in
      while !j < b_mid && !found < 0 do
        if String.equal target b.(b0' + !j) then found := !j;
        incr j
      done;
      let cur = ref !acc in
      if !found >= 0
      then (
        for k = 0 to !found - 1 do
          cur := Added { new_line = b0' + k + 1; text = b.(b0' + k) } :: !cur
        done;
        cur :=
          Context { old_line = a0' + 1; new_line = b0' + !found + 1; text = target }
          :: !cur;
        for k = !found + 1 to b_mid - 1 do
          cur := Added { new_line = b0' + k + 1; text = b.(b0' + k) } :: !cur
        done;
        !cur)
      else (
        cur := Removed { old_line = a0' + 1; text = target } :: !cur;
        for k = 0 to b_mid - 1 do
          cur := Added { new_line = b0' + k + 1; text = b.(b0' + k) } :: !cur
        done;
        !cur))
    else (
      let mid = a_mid / 2 in
      let fwd = lcs_row ~reverse:false a a0' mid b b0' b_mid in
      let bwd = lcs_row ~reverse:true a (a0' + mid) (a_mid - mid) b b0' b_mid in
      let best_k = ref 0 in
      let best_score = ref (-1) in
      for k = 0 to b_mid do
        let score = fwd.(k) + bwd.(b_mid - k) in
        if score > !best_score
        then (
          best_score := score;
          best_k := k)
      done;
      let left_acc = hirschberg a a0' mid b b0' !best_k !acc in
      hirschberg
        a
        (a0' + mid)
        (a_mid - mid)
        b
        (b0' + !best_k)
        (b_mid - !best_k)
        left_acc)
  in
  let out = ref mid_acc in
  for k = 0 to !s - 1 do
    out :=
      Context
        { old_line = a0' + a_mid + k + 1
        ; new_line = b0' + b_mid + k + 1
        ; text = a.(a0' + a_mid + k)
        }
      :: !out
  done;
  !out
;;

let group lines =
  let arr = Array.of_list lines in
  let len = Array.length arr in
  if len = 0
  then [], 0, 0
  else (
    let old_before = Array.make (len + 1) 0 in
    let new_before = Array.make (len + 1) 0 in
    let removed_total = ref 0 in
    let added_total = ref 0 in
    let ranges_rev = ref [] in
    for i = 0 to len - 1 do
      let ob = old_before.(i) in
      let nb = new_before.(i) in
      match arr.(i) with
      | Context _ ->
        old_before.(i + 1) <- ob + 1;
        new_before.(i + 1) <- nb + 1
      | Removed _ ->
        old_before.(i + 1) <- ob + 1;
        new_before.(i + 1) <- nb;
        incr removed_total;
        let lo = Int.max 0 (i - context_lines) in
        let hi = Int.min (len - 1) (i + context_lines) in
        ranges_rev :=
          (match !ranges_rev with
           | (prev_lo, prev_hi) :: rest when lo <= prev_hi + 1 ->
             (prev_lo, Int.max prev_hi hi) :: rest
           | ([] | _ :: _) as current -> (lo, hi) :: current)
      | Added _ ->
        old_before.(i + 1) <- ob;
        new_before.(i + 1) <- nb + 1;
        incr added_total;
        let lo = Int.max 0 (i - context_lines) in
        let hi = Int.min (len - 1) (i + context_lines) in
        ranges_rev :=
          (match !ranges_rev with
           | (prev_lo, prev_hi) :: rest when lo <= prev_hi + 1 ->
             (prev_lo, Int.max prev_hi hi) :: rest
           | ([] | _ :: _) as current -> (lo, hi) :: current)
    done;
    let hunks =
      List.rev !ranges_rev
      |> List.map (fun (lo, hi) ->
        let lines =
          List.init (hi - lo + 1) (fun offset -> arr.(lo + offset))
        in
        let old_count = old_before.(hi + 1) - old_before.(lo) in
        let new_count = new_before.(hi + 1) - new_before.(lo) in
        let old_start =
          old_before.(lo) + if old_count = 0 then 0 else 1
        in
        let new_start =
          new_before.(lo) + if new_count = 0 then 0 else 1
        in
        { old_start; old_count; new_start; new_count; lines })
    in
    hunks, !added_total, !removed_total)
;;

let hunks ~before ~after =
  hirschberg before 0 (Array.length before) after 0 (Array.length after) []
  |> List.rev
  |> group
;;
