type builds =
  { cleaned : int
  ; failed : int
  }

type workspace =
  { removed : int
  ; skipped : int
  ; failed : int
  ; freed_kib : int
  ; available_kib : int
  }

type 'report outcome =
  | Reclaimed of 'report
  | Deferred of string
  | Not_running
  | Failed of string

type attempt =
  | Guest_builds of builds outcome
  | Remote_workspace of workspace outcome

let step = function
  | Guest_builds _ -> Keeper_cleanup_step.Guest_builds
  | Remote_workspace _ -> Keeper_cleanup_step.Remote_workspace
;;

type row =
  { keeper : string
  ; attempt : attempt
  ; finished_at : float
  ; reclaimed_at : float option
  }

type exclusion =
  | Not_the_operators
  | Without_meta
  | Unreadable of string
  | No_step
  | Switched_off

type disposition =
  | Excluded of exclusion
  | Scheduled of Keeper_cleanup_step.t list
  | Still_running of Keeper_cleanup_step.t list

type owner =
  | Unnamed
  | Named of string * disposition

type step_pass =
  { step : Keeper_cleanup_step.t
  ; enabled : bool
  ; selected : int
  }

type unreadable =
  { keeper : string
  ; reason : string
  }

type pass =
  { started_at : float
  ; owners : int
  ; not_the_operators : int
  ; without_meta : int
  ; unreadable : unreadable list
  ; no_step : int
  ; switched_off : int
  ; scheduled : int
  ; still_running : string list
  ; steps : step_pass list
  }

type t =
  { pass : pass option
  ; rows : row list
  }

let empty = { pass = None; rows = [] }

let same_row ~keeper ~step:wanted (row : row) =
  String.equal row.keeper keeper && Keeper_cleanup_step.equal (step row.attempt) wanted
;;

let chosen_steps = function
  | Named (keeper, (Scheduled steps | Still_running steps)) ->
    List.map (fun chosen -> keeper, chosen) steps
  | Unnamed
  | Named
      (_, Excluded (Not_the_operators | Without_meta | Unreadable _ | No_step | Switched_off)) ->
    []
;;

(* Every count comes from the one list of Owners, so an Owner the pass looked
   at is in exactly one of them. *)
let conclude_pass ~started_at ~enabled owners =
  let selected = List.concat_map chosen_steps owners in
  let steps =
    List.map
      (fun candidate ->
        { step = candidate
        ; enabled = enabled candidate
        ; selected =
            List.length
              (List.filter
                 (fun (_, chosen) -> Keeper_cleanup_step.equal chosen candidate)
                 selected)
        })
      Keeper_cleanup_step.all
  in
  let count (pass : pass) = function
    | Named (_, Excluded Not_the_operators) ->
      { pass with not_the_operators = pass.not_the_operators + 1 }
    | Unnamed | Named (_, Excluded Without_meta) ->
      { pass with without_meta = pass.without_meta + 1 }
    | Named (keeper, Excluded (Unreadable reason)) ->
      { pass with unreadable = ({ keeper; reason } : unreadable) :: pass.unreadable }
    | Named (_, Excluded No_step) -> { pass with no_step = pass.no_step + 1 }
    | Named (_, Excluded Switched_off) -> { pass with switched_off = pass.switched_off + 1 }
    | Named (_, Scheduled _) -> { pass with scheduled = pass.scheduled + 1 }
    | Named (keeper, Still_running _) ->
      { pass with still_running = keeper :: pass.still_running }
  in
  (* Folded from the right, so the two lists keep the order of [owners]. *)
  let pass =
    List.fold_right
      (fun owner pass -> count pass owner)
      owners
      { started_at
      ; owners = List.length owners
      ; not_the_operators = 0
      ; without_meta = 0
      ; unreadable = []
      ; no_step = 0
      ; switched_off = 0
      ; scheduled = 0
      ; still_running = []
      ; steps
      }
  in
  let chosen (row : row) =
    List.exists (fun (keeper, chosen) -> same_row ~keeper ~step:chosen row) selected
  in
  ( pass
  , fun ~is_running t ->
      { pass = Some { pass with still_running = List.filter is_running pass.still_running }
      ; rows = List.filter chosen t.rows
      } )
;;

let record_attempt ~keeper ~finished_at attempt t =
  let previous, others = List.partition (same_row ~keeper ~step:(step attempt)) t.rows in
  let reclaimed_at =
    match attempt with
    | Guest_builds (Reclaimed _) | Remote_workspace (Reclaimed _) -> Some finished_at
    | Guest_builds (Deferred _ | Not_running | Failed _)
    | Remote_workspace (Deferred _ | Not_running | Failed _) ->
      List.find_map (fun (row : row) -> row.reclaimed_at) previous
  in
  { t with rows = ({ keeper; attempt; finished_at; reclaimed_at } : row) :: others }
;;

let attempt_ended ~keeper t =
  let still_waiting name = not (String.equal name keeper) in
  let left (pass : pass) =
    { pass with still_running = List.filter still_waiting pass.still_running }
  in
  { t with pass = Option.map left t.pass }
;;

let needs_look = function
  | Guest_builds (Failed (_ : string)) | Remote_workspace (Failed (_ : string)) -> true
  | Guest_builds (Reclaimed ({ failed; cleaned = _ } : builds)) -> failed > 0
  | Remote_workspace
      (Reclaimed
        ({ failed; removed = _; skipped = _; freed_kib = _; available_kib = _ } : workspace))
    -> failed > 0
  | Guest_builds (Deferred _ | Not_running) | Remote_workspace (Deferred _ | Not_running) ->
    false
;;

module Published = struct
  let status = Atomic.make empty
  let current () = Atomic.get status

  let rec change f =
    let before = Atomic.get status in
    if not (Atomic.compare_and_set status before (f before)) then change f
  ;;
end
