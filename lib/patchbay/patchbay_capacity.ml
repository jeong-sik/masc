(* One pending route can ask about several groups before it reaches a
   receiver. Branches of a Switch share the prefix, never each other's
   obligations. All observations are from the current routing pass. *)
module FC = Patchbay_first_class
module Signal = Patchbay_signal
module Joint = Patchbay_loop_laws.Joint
module Roles = Patchbay_loop_laws.Roles
module Names = Set.Make (String)

(* Every occurrence uses the same snapshot. In particular, a second
   question about an unread approval cannot choose a different answer. *)
type fact =
  | Idle of FC.slug
  | Phase of string * Signal.goal_phase
  | Approvals_clear

let same a b =
  match a, b with
  | Idle x, Idle y -> FC.equal_slug x y
  | Phase (x,p), Phase (y,q) -> String.equal x y && Signal.equal_goal_phase p q
  | Approvals_clear, Approvals_clear -> true
  | Idle _, (Phase _ | Approvals_clear)
  | Phase _, (Idle _ | Approvals_clear)
  | Approvals_clear, (Idle _ | Phase _) -> false

let together a b =
  match a, b with
  | Phase (x,p), Phase (y,q) when String.equal x y -> Signal.equal_goal_phase p q
  | (Idle _ | Approvals_clear | Phase _), (Idle _ | Approvals_clear | Phase _) -> true

type t = {
  source : (FC.slug * string) option;
  condition : fact Joint.test option;
  read : Signal.gate_condition -> Patchbay_loop_laws.Cable.gate;
  pool : Names.t Lazy.t;
  needs_file : fact -> bool;
}

let start ~scan ~read ~unread ~source =
  let pool = lazy (
    let files = Names.of_list unread in
    match source with
    | None -> files
    | Some (_, sender) -> Names.remove sender files)
  in
  let needs_member gid =
    (* The sender can also be the idle member of its own group. An
       unlisted directory supplies no upper bound. A pending definition
       may already have members naming it in readable declarations. *)
    match source with
    | Some (group, _) when FC.equal_slug gid group -> false
    | None | Some _ ->
        match scan gid with
        | Roles.Listed | Roles.Pending [] -> true
        | Roles.Pending (_ :: _) | Roles.Unlisted | Roles.Absent -> false
  in
  let needs_file = function
    | Idle gid -> needs_member gid
    | Approvals_clear | Phase _ -> false in
  { source; condition = None; read; pool; needs_file }

let source t = t.source

(* Only uncertain idle tests require files. A known reading of a
   different predicate still matters under a negated conjunction. *)
let observed read atom unknown =
  match read atom with
  | Patchbay_loop_laws.Cable.Gate_opens -> Joint.Fixed true
  | Gate_shuts -> Joint.Fixed false
  | Gate_unread -> Joint.Atom unknown

let rec test read = function
  | Signal.Gate_const value -> Joint.Fixed value
  | Signal.Gate_not part -> Joint.Invert (test read part)
  | Signal.Gate_all [] -> Joint.Fixed true
  | Signal.Gate_all (first :: rest) ->
      List.fold_left (fun right left -> Joint.Both (test read left, right))
        (test read first) rest
  | Signal.Gate_group_has_idle gid as atom -> observed read atom (Idle gid)
  | Signal.Gate_goal_phase_is {goal_id;phase} as atom ->
      observed read atom (Phase (goal_id,phase))
  | Signal.Gate_approval_clear as atom -> observed read atom Approvals_clear

let require t gate =
  let next = test t.read gate in
  let condition = match t.condition with
    | None -> next
    | Some prior -> Joint.Both (next, prior) in
  {t with condition = Some condition}

let direct t =
  match t.condition with
  | None -> true
  | Some condition ->
      let size = lazy (Names.cardinal (Lazy.force t.pool)) in
      Joint.permits same (fun claims ->
        Joint.coherent together claims
        && Joint.fits same t.needs_file claims (Lazy.force size) None 0)
        condition

let group ?(accept = fun _ -> true) t ~scan ~gid ~required ~eligible ~possible =
  let reserved = Roles.reserve FC.equal_slug gid t.source in
  let enough () = Roles.capacity String.equal reserved required eligible possible in
  Roles.possible scan enough &&
  match t.condition with
  | None -> accept None
  | Some condition ->
      let files = Lazy.force t.pool in
      let names = Names.elements files in
      let size = List.length names in
      (* A member with uncertain access but a fixed group, including the
         required sender, does not consume a second file from the pool. *)
      let flexible name = Names.mem name files in
      let usable = List.filter (Roles.free String.equal reserved) possible in
      let missing = match scan with
        | Roles.Unlisted -> 0
        | Roles.Absent | Roles.Listed | Roles.Pending _ ->
            Joint.deficit flexible required eligible usable in
      let target = Idle gid in
      Joint.permits same (fun claims ->
        Joint.coherent together claims
        && Joint.fits same t.needs_file claims size (Some target) missing
        && accept (Joint.essential same t.needs_file claims target names))
        condition
