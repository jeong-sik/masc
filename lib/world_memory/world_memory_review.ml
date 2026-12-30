open Result.Syntax
module History = Memory_diff_projection
module World = World_memory_types
module Versions = Map.Make (String)

type reader =
  { config : Workspace.config
  ; owner : string
  }

let digest (json : Yojson.Safe.t) = Agent_core_sha256.hex (Yojson.Safe.to_string json)

let reader ~(config : Workspace.config) (caller : Auth_gate.authenticated) =
  match caller.principal, caller.binding with
  | Authz_types.Principal.Human user, Auth_gate.Session _
    when Auth_gate.is_human_member caller
         && Result.is_ok (Auth_gate.holds caller Masc_domain.CanReadState) ->
    let owner = digest (`List [ `String "world-review-owner-v1"; `String config.base_path
                             ; `String (Authz_types.User_id.to_string user) ]) in
    Some { config; owner }
  | (Human _ | Service _), (Session _ | Pat _ | Service_credential _ | Player_credential _) -> None
;;

type scope = Current | History
type decision = Unreviewed | Later | Checked
type mark =
  { seq : int
  ; version : string
  ; decision : decision
  ; generation : int
  ; change_id : string option
  }

type failure = Stale | Conflict | Unavailable | Uncertain

type request =
  { scope : scope
  ; seq : int
  ; version : string
  ; decision : decision
  ; expected_change_id : string option
  }

(* A generation belongs to this version alone. It never tells a client
   the number of actions or the existence of another record. *)
type saved = { choice : decision; number : int; token : string }

let version reader seq body =
  seq, digest (`List [ `String reader.owner; `Int seq; body ])
;;

let claim reader ~seq ~fact_id ~revision ~text =
  version reader seq (`List [ `String "claim"; `String fact_id; `Int revision; `String text ])
;;

let from_fact reader (fact : World.world_fact) =
  claim reader ~seq:fact.updated_seq ~fact_id:fact.fact_id ~revision:fact.revision ~text:fact.claim
;;

let from_change reader = function
  | History.World_claim c ->
    Some (claim reader ~seq:c.seq ~fact_id:c.fact_id ~revision:c.revision ~text:c.claim)
  | World_edge { relation = None; _ } -> None
  | World_edge { seq; relation = Some relation; _ } ->
    Some (version reader seq (`List [ `String "relation"; World.world_edge_to_json relation.edge
                                   ; `String relation.from_claim; `String relation.to_claim ]))
  | World_index change -> Some (version reader change.seq (`List [ `String "index"; `String change.target_id ]))
;;

let find saved (seq, version) =
  match Versions.find_opt version saved with
  | None -> { seq; version; decision = Unreviewed; generation = 0; change_id = None }
  | Some row ->
    { seq; version; decision = row.choice; generation = row.number; change_id = Some row.token }
;;

let dirname = Masc_entry.(name World_memory_reviews)
let root reader = Filename.concat (Workspace.masc_dir reader.config) dirname
let filename reader = reader.owner ^ ".json"
let path reader = Filename.concat (root reader) (filename reader)
let valid_digest raw = Result.is_ok (Agent_core_sha256.of_hex raw)
let max_generation = 2_147_483_647

let choice_name = function Unreviewed -> "clear" | Later -> "later" | Checked -> "checked"
let read_choice = function
  | "clear" -> Ok Unreviewed
  | "later" -> Ok Later
  | "checked" -> Ok Checked
  | _ -> Error Unavailable
;;

(* A file is one complete snapshot. A bad row is not an unchecked row.
   Clear decisions leave a change id so another tab cannot replay a first write. *)
let encode reader saved =
  let rows = Versions.bindings saved |> List.map (fun (key, row) ->
    key, `List [ `String (choice_name row.choice); `Int row.number; `String row.token ])
  in
  Yojson.Safe.to_string (`List [ `String "v1"; `String reader.owner; `Assoc rows ]) ^ "\n"
;;

let decode reader (snapshot : Fs_compat.private_jsonl_read) =
  let rec read acc = function
    | [] -> Ok acc
    | (key, `List [ `String name; `Int number; `String token ]) :: rest
      when number > 0 && number <= max_generation && valid_digest key && valid_digest token
           && not (Versions.mem key acc) ->
      let* choice = read_choice name in
      read (Versions.add key { choice; number; token } acc) rest
    | _ :: _ -> Error Unavailable
  in
  if Fs_compat.Private_jsonl_cursor.is_missing snapshot.cursor then Ok Versions.empty
  else match Yojson.Safe.from_string snapshot.bytes with
    | `List [ `String "v1"; `String owner; `Assoc rows ] when String.equal reader.owner owner ->
      read Versions.empty rows
    | _ -> Error Unavailable
    | exception Yojson.Json_error _ -> Error Unavailable
;;

let protect f =
  try f () with Sys_error _ | Unix.Unix_error _ -> Error Unavailable
;;

let read_files reader =
  Fs_compat.read_owned_directory_if_present ~owner_uid:(Unix.geteuid ())
    ~ownership_root:reader.config.base_path (root reader)
  |> Result.map_error (fun _ -> Unavailable)
;;

let snapshot reader =
  let* bytes =
    Fs_compat.read_owned_private_jsonl_durable_locked_result
      ~owner_uid:(Unix.geteuid ()) ~ownership_root:reader.config.base_path
      ~permissions:Fs_compat.Private_0600 (path reader) ~after:None
    |> Result.map_error (fun _ -> Unavailable)
  in
  let+ saved = decode reader bytes in
  Fs_compat.snapshot_of_read bytes, saved
;;

let project reader targets =
  protect (fun () ->
    let* files = read_files reader in
    let+ saved =
      match files with
      | Some files when List.mem (filename reader) files -> Result.map snd (snapshot reader)
      | Some _ | None -> Ok Versions.empty
    in
    List.map (find saved) targets)
;;

let current reader = function
  | World_memory_view.Missing -> Ok []
  | Available view -> project reader (List.map (from_fact reader) view.facts)
;;

let history reader (diff : History.world_diff) =
  project reader (List.filter_map (from_change reader) diff.changes)
;;

let validate reader ~reads_keeper (request : request) =
  let seq = request.seq in
  let matches (n, key) = n = seq && String.equal key request.version in
  let config = reader.config in
  if seq < 1 || seq > max_generation || not (valid_digest request.version) then Error Stale
  else match request.scope with
    | Current ->
      (match World_memory_view.read ~reads_keeper ~base_path:config.base_path with
       | Error _ -> Error Unavailable
       | Ok Missing -> Error Stale
       | Ok (Available view) ->
         if List.exists (fun (fact : World.world_fact) ->
           fact.updated_seq = seq && matches (from_fact reader fact)) view.facts
         then Ok () else Error Stale)
    | History ->
      let range = History.Range_revs { from_rev = seq; to_rev = Some seq } in
      (match History.read_world ~config ~reads_keeper ~range () with
       | Error _ -> Error Unavailable
       | Ok { changes = [ change ]; _ } when Option.exists matches (from_change reader change) -> Ok ()
       | Ok _ -> Error Stale)
;;

let rec rewrite_failure = function
  | Fs_compat.Cursor_mismatch _ | Transaction_content_changed _ -> Conflict
  | Rewrite_published_durability_unknown _
  | Transaction_settlement_failed { primary = Transaction_succeeded _; _ } -> Uncertain
  | Transaction_settlement_failed { primary = Transaction_failed cause; _ } -> rewrite_failure cause
  | Stable_lock_contended _ | Unexpected_stable_lock_permissions _ | Invalid_stable_lock_state _
  | Unexpected_transaction_file_kind _ | Ambiguous_transaction_file_identity _
  | Transaction_path_binding_changed _ | Incomplete_transaction_tail _
  | Invalid_transaction_suffix | Private_jsonl_operation_failed _
  | Rewrite_stage_failed _ | Transaction_append_failed _ -> Unavailable
;;

let set_with_rewrite ~rewrite reader ~reads_keeper (request : request) =
  protect (fun () ->
    let* () = validate reader ~reads_keeper request in
    let* _ = read_files reader in
    let* _ =
      Keeper_fs_durable_directory.ensure ~before_prepare:(fun () -> ())
        ~before_directory_fsync:(fun _ -> ()) ~ownership_root:reader.config.base_path (root reader)
      |> Result.map_error (fun _ -> Unavailable)
    in
    let* expected, saved = snapshot reader in
    let target = request.seq, request.version in
    let previous = find saved target in
    if previous.change_id <> request.expected_change_id then Error Conflict
    else if previous.generation >= max_generation then Error Unavailable
    else
      let token = Random_id.hex ~bytes:32 in
      if Some token = previous.change_id then Error Unavailable
      else
        let row = { choice = request.decision; number = previous.generation + 1; token } in
        let next = Versions.add request.version row saved in
        let+ _ = rewrite (path reader) ~expected (encode reader next) |> Result.map_error rewrite_failure in
        find next target)
;;

let set reader ~reads_keeper request =
  set_with_rewrite ~rewrite:Fs_compat.rewrite_private_jsonl_durable_locked_at_snapshot_result
    reader ~reads_keeper request
;;

module For_testing = struct
  let set_with_rewrite_io ~before_sync_rewrite_parent ~io reader ~reads_keeper request =
    let rewrite = Fs_compat.rewrite_private_jsonl_durable_locked_at_snapshot_with_io_for_testing
        ~before_sync_rewrite_parent ~io in
    set_with_rewrite ~rewrite reader ~reads_keeper request
  ;;
end
