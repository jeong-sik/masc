module Clock = Radio_store_clock
module Copy = Radio_store_copy
module Laws = Radio_scripts_laws
module Script = Radio_store_script
module Transcript = Radio_store_transcript

open Result.Syntax

let prepare db (ctx : Clock.context) ~author ~words ~reflection (about : Copy.presenter) =
  let+ repeats =
    if not ctx.station.review_repeated_questions then Ok None
    else
      let* programme = Option.to_result ctx.programme ~none:"The current programme has ended" in
      let copy = Copy.Presents { about; words; reflection } in
      Transcript.prior db ~channel:ctx.place.channel.id ~author ~programme copy in
  { about with repeats }

let bind db ctx ~author = function
  | Copy.Presents { about; words; reflection } ->
    let+ about = prepare db ctx ~author ~words ~reflection about in
    Copy.Presents { about; words; reflection }
  | (Answers _ | Reads _) as copy -> Ok copy

(* Compare the spoken proposal first. A private source can conflict with
   a pending receipt but cannot make the same speech a second take.
   Keep a panel report with the question it supports. *)
let proposal (about : Copy.presenter) =
  let choice (song : Copy.song) =
    let allowed = Option.value song.station_music ~default:false in
    { song with offer = None; station_music = Some allowed } in
  let citation, source = match about.citation with
    | Some (Checked _) -> None, about.citation
    | Some (Panel _) | None -> about.citation, None in
  { about with citation; song = Option.map choice about.song; continues = None; repeats = None }, source

type result_of_submission = New | Pending of Script.kept | Awaiting_revision | Source_conflict

let find db ~usable ~channel ~author ~programme ~except = function
  | Copy.Answers _ | Copy.Reads _ -> Ok New
  | Copy.Presents { words; about; reflection } ->
    let revising = Option.is_some except in
    let story = Option.is_none about.song && Option.is_none about.request in
    let wanted, source = proposal about in
    let marked = Option.is_some about.continues || Option.is_some about.repeats ||
                 Option.is_some reflection || Option.is_some source in
    let compare (other : Script.kept) =
      match other.version.copy with
      | Presents { about = saved; words = earlier; reflection = note } ->
        let matches = String.equal words earlier && Laws.answer_matches revising about.continues saved.continues in
        let prior, reference = proposal saved in
        let same = matches && wanted = prior in
        let plain = matches && wanted = { prior with song = None } in
        let pick = Option.is_some prior.song && Option.is_none prior.request in
        let check_saved = marked || Option.is_some note || Option.is_some reference in
        Laws.earlier_submission revising story check_saved same plain pick other.script, source = reference
      | Answers _ | Reads _ -> Laws.Separate, false in
    let* pending = Script.outstanding db ~channel ~author ~programme () in
    (* An exact receipt can follow a song introduction still awaiting
       revision. Check the rest before asking the author to rewrite. *)
    let rec seek fallback = function
      | [] -> Ok fallback
      | (other : Script.kept) :: rest ->
        if Option.equal String.equal except (Some other.script.sc_id) then seek fallback rest
        else
          match compare other with
          | Separate, _ -> seek fallback rest
          | ((Existing_copy | Revise_introduction) as kind), same_source ->
            let* current = usable other in
            if not current then seek fallback rest
            else if kind = Existing_copy then Ok (if same_source then Pending other else Source_conflict)
            else seek Awaiting_revision rest in
    seek New pending
