(** Durable source evidence for a source fact whose code output could not yet be
    decided. No credentials, executable callbacks or provider poll cache live
    here. The engine persists this alongside the immutable pending source fact. *)
type scope = Host | Native_clients | Endpoint of string [@@deriving yojson]
type checkout = {
  path : string; common_dir : string; branch : string; head : string; tree : string;
  origin : string option; remotes : string list; known_heads : string list;
} [@@deriving yojson]
type work_ref = {
  repository_id : string; repository_url : string; head_repository_url : string;
  branch : string; head : string;
} [@@deriving yojson]
type pull_state = Open | Closed | Merged [@@deriving yojson]
type pull = {
  canonical_id : string; repository_url : string; head_repository_url : string option;
  head_branch : string; head : string; head_tree : string option;
  title : string; body : string; draft : bool;
  created_at : float; updated_at : float; state : pull_state;
} [@@deriving yojson]
type end_ref = { path : string; head : string; branch : string; origin : string option } [@@deriving yojson]
type git_baseline = { scope : scope; checkouts : checkout list; ending : end_ref list } [@@deriving yojson]
type pull_baseline = { work : work_ref; end_work : work_ref; pulls : pull list } [@@deriving yojson]
type unresolved =
  | Source_unreadable of string
  | Baseline_unattestable of string
[@@deriving yojson]
type descriptor = {
  keeper_name : string;
  turn_ref : string;
  began_at : float;
  ended_at : float;
  baseline_unknown : unresolved list;
  git : git_baseline list;
  pulls : pull_baseline list;
} [@@deriving yojson]
type status =
  | Waiting_on_source of unresolved list
  | Unattestable of unresolved list
[@@deriving yojson]
type t = { descriptor : descriptor; status : status } [@@deriving yojson]

let validate value =
  let ( let* ) = Result.bind in
  let check condition reason = if condition then Ok () else Error reason in
  (* Git's two object formats: complete SHA-1 and SHA-256 object names. *)
  let oid value =
    (String.length value = 40 || String.length value = 64)
    && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) value in
  let all f rows = List.fold_left (fun result row -> let* () = result in f row) (Ok ()) rows in
  let unique values = List.length values = List.length (List.sort_uniq String.compare values) in
  let d = value.descriptor in
  let* () = check (d.keeper_name<>"" && d.turn_ref<>"") "code source identity is blank" in
  let* () = check (Float.is_finite d.began_at && Float.is_finite d.ended_at) "code source time is not finite" in
  let* () = all (fun (baseline:git_baseline) ->
    let* () = check (unique (List.map (fun (row:checkout) -> row.path) baseline.checkouts))
        "code source repeats a checkout" in
    let* () = all (fun (row:checkout) ->
      let* () = check (not (Filename.is_relative row.path) && not (Filename.is_relative row.common_dir))
          "code source checkout is not absolute" in
      check (oid row.head && oid row.tree && List.for_all oid row.known_heads)
        "code source has a malformed Git object name") baseline.checkouts in
    let* () = check (unique (List.map (fun (row:end_ref) -> row.path) baseline.ending))
        "code source repeats a closing ref" in
    all (fun (row:end_ref) ->
      check (oid row.head && List.exists (fun (old:checkout) -> old.path=row.path) baseline.checkouts)
        "closing ref has no admitted checkout or valid Git object") baseline.ending) d.git in
  let* () = all (fun (baseline:pull_baseline) ->
    let* () = check (oid baseline.work.head && oid baseline.end_work.head) "PR work has a malformed head" in
    all (fun (row:pull) ->
      check (oid row.head && Option.fold ~none:true ~some:oid row.head_tree
             && Float.is_finite row.created_at && Float.is_finite row.updated_at)
        "PR evidence has a malformed head or time") baseline.pulls) d.pulls in
  match value.status with
  | Waiting_on_source reasons ->
    check (List.exists (function Source_unreadable _ -> true | Baseline_unattestable _ -> false) reasons)
      "waiting code source has no transient read failure"
  | Unattestable reasons ->
    check (reasons<>[] && List.for_all (function Baseline_unattestable _ -> true | Source_unreadable _ -> false) reasons)
      "unattestable code source has no permanent evidence gap"
let decode = of_yojson
let of_yojson json =
  let ( let* ) = Result.bind in
  let* value = decode json in
  let* () = validate value in
  Ok value
