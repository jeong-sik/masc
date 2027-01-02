module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Foundation = Design_studio_foundation
module In_common = Design_studio_in_common
module Kit = Design_studio_kit
module Projects = Design_studio_projects
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

(* -- What this Keeper may read of each design. -- *)

type open_to_it =
  | Its_drafts of { stands : In_common.stands; newest : int }
  | A_release of Releases.t * Drafts.t  (* With the draft that went out. *)
  | Nothing

let of_its_drafts db (design : Designs.t) =
  let* stands = In_common.stands db design in
  let+ newest = Drafts.newest_of db design.name in
  match stands, newest with
  | Some stands, Some newest -> Its_drafts { stands; newest }
  | (Some _ | None), (Some _ | None) -> Nothing

(* A release is open to everybody. *)
let of_its_releases db (design : Designs.t) =
  let* releases = Releases.of_design db design.name in
  match releases with
  | [] -> Ok Nothing
  | newest :: _ ->
    let+ draft = Drafts.find db ~design:design.name newest.draft in
    Option.fold draft ~none:Nothing ~some:(fun draft -> A_release (newest, draft))

let in_the_records db ~keeper name =
  let* door = Designs.door db ~keeper name in
  match door with
  | Designs.Open design -> Result.map (fun there -> design, there) (of_its_drafts db design)
  | Closed design -> Result.map (fun there -> design, there) (of_its_releases db design)
  | Nothing_there -> Error (name ^ " belongs to a project and is not written down")

type member = {
  design : Designs.t;
  there : open_to_it;
  says : (In_common.one, Reply.refusal) result option;  (* None when there is nothing to read. *)
}

let member kit ((design : Designs.t), there) =
  let read draft address =
    Result.map (fun words -> { In_common.design; draft; address; words }) (Kit.words kit draft) in
  let says = match there with
    | Its_drafts { stands = { draft; _ }; _ } -> Some (read draft (Kit.address draft))
    | A_release (release, draft) -> Some (read draft (Releases.address release))
    | Nothing -> None in
  { design; there; says }

(* -- In words. -- *)

(* So few that these lines leave room for the designs, however long they are. *)
let most_told = 8

(* Of a long list the first ones, and how many there are after them. *)
let some_of line rest all = match List.drop most_told all with
  | [] -> List.map line all
  | next :: _ as more -> List.map line (List.take most_told all) @ [ rest (List.length more) next ]

let designs_of shared =
  Reply.some (List.map (fun (one : In_common.one) -> one.design.name) (In_common.all_of shared))

(* A design that this Keeper may not enter can have one all the same. What went
   out of it may be older than that. *)
let without_a_foundation members ~unread =
  let owner_of_a_closed_one { design; there; _ } = match there with
    | Nothing | A_release _ -> Some design.Designs.owner
    | Its_drafts _ -> None in
  match List.filter_map owner_of_a_closed_one members, unread with
  | [], [] -> [ "None of its designs has a foundation." ]
  | [], _ :: _ -> []
  | (_ :: _ as owners), _ ->
    [ Printf.sprintf "You cannot see yet whether its designs wear a foundation: some of them are closed to you. Ask %s \
                      with masc_keeper_delegate to let you in with %s."
        (Reply.some (List.sort_uniq String.compare owners)) Tools.invite_name ]

(* The others are told by what is not as in the first one. *)
let foundations members ~unread = function
  | [] -> without_a_foundation members ~unread
  | (most : Foundation.t In_common.shared) :: others ->
    let line (shared : Foundation.t In_common.shared) more =
      Reply.clipped (Printf.sprintf "  %s, worn by %s%s" shared.first.address (designs_of shared) more) in
    let otherwise (shared : Foundation.t In_common.shared) =
      line shared (match Foundation.changed (Some most.what) (Some shared.what) with
          | [] -> ". It has the same lines"
          | names -> ". Otherwise than in the first: " ^ Reply.some names) in
    let rest more (next : Foundation.t In_common.shared) =
      Printf.sprintf "  %d more. The next one: %s" more
        (Tools.to_read next.first.address ~what:Tools.Foundation_text) in
    (match others with
     | [] -> "Its foundation:"
     | _ :: _ -> "Its foundations, the one that most designs wear first:")
    :: line most "" :: some_of otherwise rest others
    @ [ Printf.sprintf "A new design that %s is given with \"foundation\":\"%s\" comes into the project."
          Tools.draw_name most.first.address ]

let is_in_several (shared : string In_common.shared) = match shared.others with
  | [] -> false
  | _ :: _ -> true

(* The line of a design names all parts that it has. *)
let parts shared = match List.filter is_in_several shared with
  | [] -> []
  | _ :: _ as in_several ->
    let line (shared : string In_common.shared) =
      let addresses = List.map (fun (one : In_common.one) -> one.address) (In_common.all_of shared) in
      Reply.clipped (Printf.sprintf "  %s: %s%s" shared.what (Reply.some addresses)
                       (if In_common.is_written_alike shared then "" else ", and not written alike")) in
    "Parts that several of its designs have:"
    :: some_of line (fun more (_ : string In_common.shared) ->
        Printf.sprintf "  %d more, each named with the designs that have it." more) in_several

let how_parts_are_written = function
  | [] -> []
  | ({ first = { address; _ }; _ } : string In_common.shared) :: _ ->
    [ Printf.sprintf "How the parts of a design are written: %s" (Tools.to_read address ~what:Tools.Parts) ]

let line { design; there; says } =
  let parts = match says with
    | Some (Ok { words = { parts = (_ :: _ as parts); _ }; _ }) ->
      [ "with " ^ Reply.some (List.map (fun (part : Words.part) -> part.part) parts) ]
    | Some (Ok { words = { parts = []; _ }; _ } | Error (_ : Reply.refusal)) | None -> [] in
  let not_to_enter = Printf.sprintf "of a design of %s that you may not enter" design.owner in
  let about, brief = match there with
    | Its_drafts { stands = { draft; chosen }; newest } ->
      let of_it = Address.draft design.name in
      let chosen = match chosen with
        | None -> []
        | Some n when n = draft.n -> [ "chosen by a person" ]
        | Some n -> [ Printf.sprintf "goes on from %s, which a person chose" (of_it n) ] in
      let newest = if newest = draft.n then [] else [ "newest " ^ of_it newest ] in
      (Kit.address draft :: chosen) @ newest, ": " ^ Address.quoted design.brief
    | A_release (release, (_ : Drafts.t)) -> [ Releases.address release; not_to_enter ], ""
    | Nothing -> [ design.name; not_to_enter; "and nothing of it went out" ], "" in
  Reply.clipped (Printf.sprintf "  %s%s" (String.concat ", " (about @ parts)) brief)

let at_once = 20

let designs name members ~from =
  let call from = Tools.to_read_project name ~from in
  let further = List.drop from members in
  let more = List.length further - at_once in
  match List.take at_once further with
  | [] -> [ Reply.Lines [ "It has no other designs." ] ]
  | here ->
    Reply.items "Its designs, the last one drawn first:" (List.map line here) ~from ~call
    @ [ Reply.Lines (if more > 0 then [ Printf.sprintf "%d older ones: %s" more (call (from + at_once)) ] else []) ]

let the_whole_foundation = function
  | [] -> []
  | ({ what; first = { address; _ }; others = _ } : Foundation.t In_common.shared) :: _ ->
    [ Reply.Long { title = Some (Printf.sprintf "The foundation of %s:" address); text = Foundation.text what; from = 0;
                   call = (fun from -> Tools.to_read address ~what:Tools.Foundation_text ~from) } ]

let no_such_project name placed =
  Reply.Wrong (Printf.sprintf "There is no project %s. %s." (Address.quoted name)
      (match Projects.each placed with
       | [] -> "No design belongs to one yet; " ^ Tools.project_name ^ " begins one"
       | projects -> "There are " ^ Reply.some (List.map fst projects)))

let answer (kit : Kit.t) ~keeper name ~from =
  let* placed, its_own = Kit.records kit (fun db ->
      let* placed = Projects.placed db in
      let its_own = List.filter (fun (_, project) -> String.equal project name) placed in
      let+ its_own = Masc_result_list.map (fun (design, _) -> in_the_records db ~keeper design) its_own in
      placed, its_own) in
  match List.map (member kit) its_own, from with
  | [], (Some _ | None) -> Error (no_such_project name placed)
  | (_ :: _ as members), Some from -> Ok (Reply.only (designs name members ~from))
  | (_ :: _ as members), None ->
    let ones, unread = List.partition_map (function
        | Ok one -> Either.Left one
        | Error (Reply.Wrong why | Down why) -> Right why) (List.filter_map (fun member -> member.says) members) in
    let worn = In_common.foundations ones and shared_parts = In_common.parts ones in
    let owners = List.sort_uniq String.compare (List.map (fun { design; _ } -> design.owner) members) in
    let first = Printf.sprintf "The project %s, with designs of %s." name (Reply.some owners) in
    Ok (Reply.only (
        Reply.Lines ((first :: foundations members ~unread worn) @ parts shared_parts @ unread)
        :: designs name members ~from:0
        @ Reply.Lines (how_parts_are_written shared_parts) :: the_whole_foundation worn))
