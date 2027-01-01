open Mac_apps.Mac_port
open Result.Syntax

(* -- Two glimpses of a window. -- *)

type glimpse = { wide : int; high : int; grey : string }

(* A glimpse has a pixel for this many points, which is enough to see that something moves and quick to compare. *)
let points_in_a_pixel = 4.

(* macOS can draw the same thing with slightly other greys. *)
let faint = 24

(* What moves in two corners leaves all between them at rest, so where something moves is told by squares, too. *)
module Squares = Set.Make (struct
    type t = int * int
    let compare (x, y) (other_x, other_y) =
      match Int.compare x other_x with 0 -> Int.compare y other_y | order -> order
  end)

(* Of a square, in pixels of a glimpse. *)
let side = 8

let squares_along length = (length + side - 1) / side
let how_many_squares { wide; high; grey = _ } = squares_along wide * squares_along high

(* They have numbers, too, row by row. *)
let square glimpse nth = nth mod squares_along glimpse.wide, nth / squares_along glimpse.wide

let squares_of glimpse ~which =
  Seq.init (how_many_squares glimpse) Fun.id |> Seq.filter which |> Seq.map (square glimpse) |> Squares.of_seq

type change = { area : View.area; squares : Squares.t }

let changed ?(besides = Squares.empty) before after =
  if before.wide <> after.wide || before.high <> after.high then
    let area = { View.x = 0; y = 0; width = after.wide; height = after.high } in
    Some { area; squares = squares_of after ~which:(Fun.const true) }
  else begin
    let left = ref after.wide and right = ref (-1) and top = ref after.high and bottom = ref (-1) in
    let counts = Array.init (how_many_squares after) (fun nth -> not (Squares.mem (square after nth) besides)) in
    let has_changed = Array.make (how_many_squares after) false in
    let across = squares_along after.wide in
    String.iteri (fun at grey ->
        if abs (Char.code grey - Char.code before.grey.[at]) > faint then begin
          let x = at mod after.wide and y = at / after.wide in
          let nth = y / side * across + x / side in
          if counts.(nth) then begin
            left := min !left x; right := max !right x; top := min !top y; bottom := max !bottom y;
            has_changed.(nth) <- true
          end
        end) after.grey;
    if !right < 0 then None
    else
      let area = { View.x = !left; y = !top; width = !right - !left + 1; height = !bottom - !top + 1 } in
      Some { area; squares = squares_of after ~which:(Array.get has_changed) }
  end

let differ before after = Option.is_some (changed before after)

(* The caret of a text blinks for as long as anyone looks. It is this many points wide at most. *)
let caret = 8.

let movement ?besides before after =
  let is_a_caret { area; squares = _ } = Float.of_int area.width *. points_in_a_pixel <= caret in
  Option.bind (changed ?besides before after) (fun change -> if is_a_caret change then None else Some change)

type rest = { since : float; looks : glimpse }
type quiet =
  | Quiet of { rest : rest; last : glimpse }
  | Moving of { last : glimpse; where : View.area; restless : Squares.t }
  | Unseen of string

let both (one : View.area) (other : View.area) =
  let x = min one.x other.x and y = min one.y other.y in
  { View.x; y; width = max (one.x + one.width) (other.x + other.width) - x;
    height = max (one.y + one.height) (other.y + other.height) - y }

let in_points ({ x; y; width; height } : View.area) =
  let points length = Float.of_int length *. points_in_a_pixel in
  { left = points x; top = points y; wide = points width; high = points height }

(* So long between two glimpses. Each takes some time itself. *)
let pause = 0.03

(* What still moves is what has moved within this time. A page that has come at its beginning is no part of that. *)
let lately = 1.

(* Not every part of a thing moves each time. *)
let with_those_around squares =
  let near = [ -1; 0; 1 ] in
  let around (x, y) = List.concat_map (fun right -> List.map (fun down -> x + right, y + down) near) near in
  Squares.of_list (List.concat_map around (Squares.elements squares))

(* Whole things among them: all that hangs together with this part. *)
let rec things_with part ~among =
  let more = Squares.inter among (with_those_around part) in
  if Squares.equal more part then part else things_with more ~among

(* What never rests has moved in the first third of the time, and in each of the others. What comes in a window does
   so once, or in a few parts. In a shorter time a sheet that slides down moves in all three, too. *)
let without_rest ~began ~ended ~all moved =
  let in_the_third nth =
    let is_in at = min 2 (Float.to_int ((at -. began) /. (ended -. began) *. 3.)) = nth in
    let add so_far (at, { area = _; squares }) = if is_in at then Squares.union squares so_far else so_far in
    List.fold_left add Squares.empty moved in
  let them = Squares.inter (in_the_third 0) (Squares.inter (in_the_third 1) (in_the_third 2)) in
  let them = Squares.inter all (with_those_around them) in
  (* What a step does shows in the rest of the window, and not when that is the smaller part. *)
  if ended -. began < lately || 2 * Squares.cardinal them > Squares.cardinal all then Squares.empty else them

module Make (Mac : S) = struct
  type t = { lenses : (int, Mac.lens) Hashtbl.t; lock : Mutex.t }

  let create () = { lenses = Hashtbl.create 8; lock = Mutex.create () }

  let known eye window = Mutex.protect eye.lock (fun () -> Hashtbl.find_opt eye.lenses window)

  let fresh eye window =
    let+ lens = Mac.lens window in
    Mutex.protect eye.lock (fun () -> Hashtbl.replace eye.lenses window lens);
    lens

  let forget eye window = Mutex.protect eye.lock (fun () -> Hashtbl.remove eye.lenses window)

  (* A lens is slow to make and serves as long as its window. The one at hand may be of a window that was closed. *)
  let through eye window look = match known eye window with
    | None -> Result.bind (fresh eye window) look
    | Some lens ->
      (match look lens with
       | Ok _ as seen -> seen
       | Error _ -> forget eye window; Result.bind (fresh eye window) look)

  let sharpness eye window = through eye window Mac.sharpness
  let picture eye window part ~width ~height =
    through eye window (fun lens -> Mac.picture lens part ~width ~height)

  let whole (window : window) = { left = 0.; top = 0.; wide = window.frame.wide; high = window.frame.high }

  let grey eye (window : window) ~points_in_a_pixel =
    let part = whole window in
    let pixels length = max 1 (Float.to_int (Float.round (length /. points_in_a_pixel))) in
    let wide = pixels part.wide and high = pixels part.high in
    let+ grey = through eye window.number (fun lens -> Mac.glimpse lens part ~width:wide ~height:high) in
    { wide; high; grey }

  let glimpse eye window = grey eye window ~points_in_a_pixel

  let from_now look ~is_other =
    let look () = Result.to_option (look ()) in
    Option.map (fun before () -> Option.fold (look ()) ~none:false ~some:(is_other before)) (look ())

  let changes eye window = from_now (fun () -> grey eye window ~points_in_a_pixel:1.) ~is_other:differ

  let moves eye ?besides window =
    from_now (fun () -> glimpse eye window) ~is_other:(fun before now -> Option.is_some (movement ?besides before now))

  let keep eye windows =
    Mutex.protect eye.lock (fun () ->
        Hashtbl.filter_map_inplace (fun number lens ->
            if List.exists (fun (window : window) -> window.number = number) windows then Some lens else None)
          eye.lenses)

  let still_moving eye (clock : Clock.t) window squares ~most =
    let moving = ref Squares.empty in
    let do_all first () = match glimpse eye window with
      | Error _ -> true
      | Ok now ->
        let moved = Option.fold (changed first now) ~none:Squares.empty ~some:(fun { squares; area = _ } -> squares) in
        moving := things_with (Squares.inter squares (Squares.union moved !moving)) ~among:squares;
        Squares.equal !moving squares in
    Result.iter (fun first -> ignore (Clock.until clock ~every:pause ~most (do_all first) : bool)) (glimpse eye window);
    !moving

  let watch eye (clock : Clock.t) ?rest ?(besides = Squares.empty) window ~still ~most =
    let began = clock.now () in
    (* Everything is compared with the first glimpse of the quiet time, so that what moves slowly adds up. *)
    let go_on ?besides rest ~now ~at = match movement ?besides rest.looks now with
      | Some change -> { since = at; looks = now }, Some change
      | None -> rest, None in
    let rec look ~whole ~beside_them ~moved =
      let* now = glimpse eye window in
      let at = clock.now () in
      let has_rested { since; looks = _ } = at -. since >= still in
      let whole, change = go_on whole ~now ~at in
      let beside_them, (_ : change option) = go_on beside_them ~besides ~now ~at in
      let moved = Option.fold change ~none:moved ~some:(fun change -> (at, change) :: moved) in
      if has_rested whole then Ok (Quiet { rest = whole; last = now })
      else
        match List.filter (fun (before, _) -> at -. before <= lately) moved with
        | (_, last) :: before when has_rested beside_them || at -. began >= most ->
          let where = List.fold_left (fun all (_, { area; squares = _ }) -> both all area) last.area before in
          let restless =
            if has_rested beside_them then besides
            else without_rest ~began ~ended:at ~all:(squares_of now ~which:(Fun.const true)) moved in
          Ok (Moving { last = now; where; restless })
        | _ :: _ | [] -> clock.sleep pause; look ~whole ~beside_them ~moved in
    let seen = match rest with
      | Some rest -> look ~whole:rest ~beside_them:rest ~moved:[]
      | None ->
        let* first = glimpse eye window in
        let rest = { since = clock.now (); looks = first } in
        clock.sleep pause;
        look ~whole:rest ~beside_them:rest ~moved:[] in
    match seen with Ok quiet -> quiet | Error why -> Unseen why
end
