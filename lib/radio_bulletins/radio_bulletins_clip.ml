module Laws = Radio_bulletins_laws
module Voice = Radio_sounds.Voice

type t = { title : string; words : string; file : Voice.t; seconds : float; from : float; until : float }

(* In whole milliseconds, so that nothing seems to end earlier or a gap to be
   longer than it is. *)
let at_most seconds = int_of_float (Float.ceil (seconds *. 1000.))
let at_least seconds = int_of_float (Float.floor (seconds *. 1000.))

let fits { from; until; seconds; title = _; words = _; file = _ } ~now ~room =
  (* A gap that is over has no room. The laws count from 0 on. *)
  let room = Option.map (fun room -> max 0 (at_least room)) room in
  Laws.fits (at_most from) (at_least until) (at_most seconds) (at_most now) room

let may_start clip ~folder ~now ~room =
  fits clip ~now ~room && match Voice.look ~folder clip.file with
    | Ok (Some (_ : Fs_compat.owned_regular_file_snapshot)) -> true
    | Ok None | Error _ -> false
