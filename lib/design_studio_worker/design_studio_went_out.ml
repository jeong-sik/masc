module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Kit = Design_studio_kit
module Loss = Design_studio_loss
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Tools = Design_studio_tools

open Result.Syntax

(* -- Lists. -- *)

let line (release : Releases.t) =
  let chosen = match release.chosen with
    | Some { who; _ } -> Option.value who ~default:"somebody"
    | None -> "nobody" in
  let note = if String.equal release.note "" then "" else ": " ^ Address.quoted release.note in
  Printf.sprintf "%s, made of %s by %s, chosen by %s%s" (Releases.address release)
    (Address.draft release.design release.draft) release.who chosen note

let most_listed = 5

let listed title releases ~call = match releases with
  | [] -> []
  | _ :: _ ->
    let more = List.length releases - most_listed in
    (title :: List.map (fun release -> "  " ^ line release) (List.take most_listed releases))
    @ if more > 0 then [ Printf.sprintf "%d older ones, too: %s" more (call 0) ] else []

let all title releases ~none ~from ~call = match releases with
  | [] -> Ok (Reply.lines [ none ])
  | _ :: _ -> Reply.one_text title (String.concat "\n" (List.map line releases)) ~from ~call

let of_each from = Tools.to_read_on ~what:Tools.Releases ~from ()
let of_one name from = Tools.to_read name ~what:Tools.Releases ~from

let newest kit =
  Result.map (listed "What went out, open to everybody:" ~call:of_each) (Kit.records kit Releases.newest_of_each)

let everywhere kit ~from =
  let* releases = Kit.records kit Releases.newest_of_each in
  all "The newest release of each design" releases ~none:"Nothing went out yet." ~from ~call:of_each

let of_design kit (design : Designs.t) ~from =
  let* releases = Kit.records kit (fun db -> Releases.of_design db design.name) in
  all ("What went out of " ^ design.name) releases ~from ~call:(of_one design.name)
    ~none:(Printf.sprintf "Nothing of %s went out yet." design.name)

let of_a_design (design : Designs.t) releases = listed "What went out:" releases ~call:(of_one design.name)

(* -- One release. -- *)

let whole_file (release : Releases.t) =
  Printf.sprintf "%s-%s.tar" release.design (Address.version release.version)

let unreadable release why =
  Reply.only_the_operator (Printf.sprintf "The files of %s cannot be read: %s." (Releases.address release) why)

let tar (kit : Kit.t) (release : Releases.t) =
  Result.map_error (fun why -> unreadable release ("the tar " ^ why)) (Bytes.get kit.kept release.tar)

let carried kit (release : Releases.t) =
  let* tar = tar kit release in
  let+ carried = Result.map_error (unreadable release) (Carried.read ~design:release.design tar) in
  tar, carried

let how_to_use_it = "DESIGN.md"
let what_is_in_it = "release.json"

(* Nobody should take it for a defect. A person can have such a file: the
   dashboard reads a release in pieces. *)
let no_room called bytes =
  if bytes <= Reply.most_in_a_file then called ^ " finds no room in an answer here."
  else
    Printf.sprintf "%s has %d bytes, and a Keeper receives files of up to %d. The operator can download the whole \
                    release in the dashboard." called bytes Reply.most_in_a_file

let is_handed_over (release : Releases.t) = release.bytes <= Reply.most_in_a_file

let not_as_one_file (release : Releases.t) =
  Printf.sprintf "%s Its files come one by one, such as %s" (no_room (whole_file release) release.bytes)
    (Tools.to_read (Releases.address release) ~file:how_to_use_it)

let told (release : Releases.t) { Carried.story; print; lost; files } =
  let read file = Tools.to_read (Releases.address release) ~file in
  let long title lines =
    Reply.Long { title = Some title; text = String.concat "\n" lines; from = 0; call = Fun.const (read what_is_in_it) } in
  let print = match print with
    | [] -> []
    | lines -> [ Reply.Lines ("For print:" :: List.map (fun line -> "  " ^ line) lines) ] in
  let lost = match Loss.lines lost with
    | [] -> []
    | lines -> [ long "What did not come along:" lines ] in
  Reply.Lines (
    (if String.equal release.note "" then [] else [ "Its note: " ^ Address.one_line release.note ])
    @ story
    @ [ "How to build with it: " ^ read how_to_use_it;
        if is_handed_over release then
          Printf.sprintf "All of it as one file, %d bytes: %s" release.bytes (read (whole_file release))
        else not_as_one_file release ])
  :: print @ lost
  @ [ long "Its files, with their bytes:"
        (List.map (fun (path, bytes) -> Printf.sprintf "  %s %d" path (String.length bytes)) files) ]

let of_release kit release =
  let+ (_ : string), carried = carried kit release in
  Reply.only (Lines [ Printf.sprintf "%s went out by %s." (Releases.address release) release.who ]
              :: told release carried)

(* -- One file of it. -- *)

let is_text bytes = Option.is_none (Text_format.body_fault bytes)

let media bytes = match Image_format.of_bytes bytes with
  | Some format -> Image_format.wire_mime format
  | None -> if is_text bytes then Text_format.wire_mime Plain else "application/octet-stream"

let whole release bytes =
  { Reply.called = whole_file release; media = Carried.media; bytes; instead = not_as_one_file release }

let handed_over release (tar, carried) lines =
  let files = if is_handed_over release then [ whole release tar ] else [] in
  { (Reply.only (Lines lines :: told release carried)) with files }

let file kit release called ~from =
  let address = Releases.address release in
  let title = Printf.sprintf "%s of %s" called address in
  if String.equal called (whole_file release) then
    let+ tar = tar kit release in
    { (Reply.lines [ title ^ ":" ]) with files = [ whole release tar ] }
  else
    let* (_ : string), { files; _ } = carried kit release in
    match List.assoc_opt called files with
    | None ->
      Error (Reply.Wrong (Printf.sprintf "There is no %s in %s. It has %s." (Address.quoted called) address
          (String.concat ", " (List.map fst files))))
    | Some bytes ->
      let attached = { Reply.called = Printf.sprintf "%s/%s" address called; media = media bytes; bytes;
                       instead = no_room called (String.length bytes) } in
      if not (is_text bytes) then Ok { (Reply.lines [ title ^ ":" ]) with files = [ attached ] }
      else
        let+ answer = Reply.one_text title bytes ~from ~call:(fun from -> Tools.to_read address ~file:called ~from) in
        (* Nobody wants to read that to its end. *)
        if from = 0 && String.length bytes > Reply.most then { answer with files = [ attached ] } else answer
