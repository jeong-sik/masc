module Protocol = Design_studio_protocol
module Lines = Design_lines_laws
module Records = Design_records_laws

type verdict =
  | Kept
  | Broken of Protocol.reading list
  | Not_measured
  | Not_comparable

type judged = { bound : Protocol.bound; verdict : verdict; meant : Protocol.reading list }

let held (bound : Protocol.bound) readings =
  match Records.held bound.low bound.high (List.map (fun (reading : Protocol.reading) -> reading.value) readings) with
  | Records.Kept -> Kept
  | Broken places -> Broken (List.filteri (fun place _ -> List.mem place places) readings)
  | Not_measured -> Not_measured
  | Not_comparable -> Not_comparable

let judged (bound : Protocol.bound) =
  let meant, plain =
    List.partition (fun (reading : Protocol.reading) -> Option.is_some reading.meant) bound.readings in
  let verdict = match held bound plain, meant with
    (* Nothing is left to break it. *)
    | Not_measured, _ :: _ -> Kept
    | (Kept | Broken _ | Not_measured | Not_comparable) as verdict, _ -> verdict in
  let meant = match held bound meant with
    | Broken by -> by
    | Kept | Not_measured | Not_comparable -> [] in
  { bound; verdict; meant }

let promises (drawn : Protocol.drawn) = List.map judged drawn.bounds

let broken_by { verdict; _ } = match verdict with
  | Broken by -> by
  | Kept | Not_measured | Not_comparable -> []

let faults (drawn : Protocol.drawn) =
  let of_the_house = List.filter (fun { bound; _ } -> Option.is_some bound.house) (promises drawn) in
  List.length (List.concat_map broken_by of_the_house) + List.length drawn.lacking

(* -- Since the draft before. -- *)

type since = {
  newly : judged list;
  still : (judged * int) list;
  mended : judged list;
  asked : Protocol.changed list;
  followed : Protocol.changed list;
  unasked : Protocol.changed list;
  same : string list;
}

(* An edit can give another number to a place that was there before, so these
   are not only new ones. None of the new ones stands behind an old one. *)
let new_ones_first before by =
  let was_told (reading : Protocol.reading) =
    List.exists (fun (old : Protocol.reading) -> String.equal old.say reading.say) before in
  let old, others = List.partition was_told by in
  others @ old

(* Once a page is mended there can be nothing of the kind any more, such as a
   heading that runs over two lines. When that happens to a promise of the draft
   itself, it is not kept: there is nothing to hold it against. *)
let nothing_breaks { bound; verdict; _ } = match verdict with
  | Kept -> true
  | Not_measured -> Option.is_some bound.house
  | Broken (_ : Protocol.reading list) | Not_comparable -> false

let since ~before ~after ~edited (difference : Protocol.difference) =
  let broken drawn = List.filter_map (fun judged -> match broken_by judged with
      | [] -> None
      | by -> Some (judged, by)) (promises drawn) in
  let before = List.map (fun ({ bound; _ }, by) -> bound.promise, by) (broken before) in
  let newly, still = List.partition_map (fun (judged, by) ->
      match List.assoc_opt judged.bound.promise before with
      | None -> Either.Left judged
      | Some old -> Right ({ judged with verdict = Broken (new_ones_first old by) }, List.length old)) (broken after) in
  let mended = List.filter (fun judged ->
      nothing_breaks judged && List.mem_assoc judged.bound.promise before) (promises after) in
  let line (changed : Protocol.changed) =
    { Lines.key = changed.key; sort = (); needs = changed.because; text = changed } in
  let told = Lines.told String.equal edited (List.map line difference.changed) in
  let changes = List.map (fun (line : (string, unit, Protocol.changed) Lines.line) -> line.text) in
  { newly; still; mended; asked = changes told.asked; followed = changes told.followed;
    unasked = changes told.unasked; same = difference.same }
