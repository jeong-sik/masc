(* One pending route can ask about several groups before it reaches a
   receiver. Branches of a Switch share the prefix, never each other's
   obligations. All observations are from the current routing pass. *)
module FC = Patchbay_first_class
module Signal = Patchbay_signal
module Joint = Patchbay_loop_laws.Joint
module Roles = Patchbay_loop_laws.Roles
module Names = Set.Make (String)

type t = {
  source : (FC.slug * string) option;
  claims : FC.slug Joint.claims;
  pool : Names.t Lazy.t;
  needs_file : FC.slug -> bool;
}

let start ~scan ~idle ~unread ~source =
  let pool = lazy (
    let files = Names.of_list unread in
    match source with
    | None -> files
    | Some (_, sender) -> Names.remove sender files)
  in
  let needs_file gid =
    (* The sender can also be the idle member of its own group. An
       unlisted directory supplies no upper bound. A pending definition
       may already have members naming it in readable declarations. *)
    match source with
    | Some (group, _) when FC.equal_slug gid group -> false
    | None | Some _ ->
        match scan gid with
        | Roles.Listed -> not (idle gid)
        | Roles.Pending [] -> true
        | Roles.Pending (_ :: _) | Roles.Unlisted | Roles.Absent -> false
  in
  { source; claims = Joint.empty; pool; needs_file }

let source t = t.source

let rec test = function
  | Signal.Gate_group_has_idle gid -> Joint.Idle gid
  | Signal.Gate_not part -> Joint.Invert (test part)
  | Signal.Gate_all (first :: rest) ->
      List.fold_left (fun right left -> Joint.Both (test left, right))
        (test first) rest
  | Signal.Gate_all [] | Signal.Gate_const _ | Signal.Gate_goal_phase_is _
  | Signal.Gate_approval_clear -> Joint.Other

let require t gate =
  {t with claims = Joint.require FC.equal_slug (test gate) true t.claims}

let fits t files target missing =
  Joint.fits FC.equal_slug t.needs_file t.claims (Names.cardinal files) target missing

let direct t =
  match t.claims.yes with
  | [] -> true
  | _ :: _ -> fits t (Lazy.force t.pool) None 0

let group t ~scan ~gid ~required ~eligible ~possible =
  let reserved = Roles.reserve FC.equal_slug gid t.source in
  let enough () = Roles.capacity String.equal reserved required eligible possible in
  Roles.possible scan enough &&
  match t.claims.yes, scan with
  | [], _ -> true
  | _ :: _, Roles.Unlisted -> direct t
  | _ :: _, (Roles.Absent | Roles.Listed | Roles.Pending _) ->
      let files = Lazy.force t.pool in
      (* A member with uncertain access but a fixed group, including the
         required sender, does not consume a second file from the pool. *)
      let flexible name = Names.mem name files in
      let usable = List.filter (Roles.free String.equal reserved) possible in
      let missing = Joint.deficit flexible required eligible usable in
      fits t files (Some gid) missing
