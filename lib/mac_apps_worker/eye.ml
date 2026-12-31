open Mac_apps.Mac_port
open Result.Syntax

(* -- Two glimpses of a window. -- *)

type glimpse = { wide : int; high : int; grey : string }

(* A glimpse has a pixel for this many points, which is enough to see that something moves and quick to compare. *)
let points_in_a_pixel = 4.

(* macOS can draw the same thing with slightly other greys. *)
let faint = 24

let changed ?besides before after =
  let all = { View.x = 0; y = 0; width = after.wide; height = after.high } in
  let counts = match besides with
    | None -> fun _ _ -> true
    | Some { View.x = left; y = top; width; height } ->
      fun x y -> x < left || y < top || x >= left + width || y >= top + height in
  if before.wide <> after.wide || before.high <> after.high then Some all
  else begin
    let left = ref after.wide and right = ref (-1) and top = ref after.high and bottom = ref (-1) in
    String.iteri (fun at grey ->
        if abs (Char.code grey - Char.code before.grey.[at]) > faint then begin
          let x = at mod after.wide and y = at / after.wide in
          if counts x y then begin
            left := min !left x; right := max !right x; top := min !top y; bottom := max !bottom y
          end
        end) after.grey;
    if !right < 0 then None
    else Some { View.x = !left; y = !top; width = !right - !left + 1; height = !bottom - !top + 1 }
  end

(* The caret of a text blinks for as long as anyone looks. It is this many points wide at most. *)
let caret = 8.

let movement ?besides before after =
  let is_a_caret (area : View.area) = Float.of_int area.width *. points_in_a_pixel <= caret in
  Option.bind (changed ?besides before after) (fun area -> if is_a_caret area then None else Some area)

type rest = { since : float; looks : glimpse }
type quiet = Quiet of rest | Moving of { last : glimpse; where : View.area } | Unseen of string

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

  let changes eye window =
    let look () = Result.to_option (grey eye window ~points_in_a_pixel:1.) in
    Option.map (fun before () -> Option.is_some (Option.bind (look ()) (changed before))) (look ())

  let keep eye windows =
    Mutex.protect eye.lock (fun () ->
        Hashtbl.filter_map_inplace (fun number lens ->
            if List.exists (fun (window : window) -> window.number = number) windows then Some lens else None)
          eye.lenses)

  let watch eye (clock : Clock.t) ?rest ?besides window ~still ~most =
    let began = clock.now () in
    (* Everything is compared with the first glimpse of the quiet time, so that what moves slowly adds up. *)
    let rec look rest ~moved =
      let* now = glimpse eye window in
      let time = clock.now () in
      let rest, moved = match movement ?besides rest.looks now with
        | Some area -> { since = time; looks = now }, (time, area) :: moved
        | None -> rest, moved in
      if time -. rest.since >= still then Ok (Quiet rest)
      else
        match List.filter (fun (at, _) -> time -. at <= lately) moved with
        | (_, last) :: before when time -. began >= most ->
          Ok (Moving { last = now; where = List.fold_left (fun all (_, area) -> both all area) last before })
        | moved -> clock.sleep pause; look rest ~moved in
    let seen = match rest with
      | Some rest -> look rest ~moved:[]
      | None ->
        let* first = glimpse eye window in
        let rest = { since = clock.now (); looks = first } in
        clock.sleep pause;
        look rest ~moved:[] in
    match seen with Ok quiet -> quiet | Error why -> Unseen why
end
