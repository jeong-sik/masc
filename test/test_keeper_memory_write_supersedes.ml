(** keeper_memory_write with [supersedes]: one commit removes the named fact
    and writes the claim, and every refusal writes nothing. The tool writes
    through the Keeper's Memory writer, so what a write did is read from the
    receipt, the snapshot and the commit log. *)

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current
module Types = Masc.Keeper_memory_os_types
module Log = Masc.Librarian_log
module Log_store = Masc.Librarian_log_store
module Effects = Masc.Librarian_effects

let with_temp_dir f =
  let dir = Filename.temp_file "keeper-memory-supersedes-" ".tmp" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
  with
  | Error error -> Alcotest.fail ("meta fixture failed: " ^ error)
  | Ok meta -> meta
;;

let json_field key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some value -> value
     | None -> Alcotest.failf "missing JSON field: %s" key)
  | _ -> Alcotest.fail "expected JSON object"
;;

let string_field key json =
  match json_field key json with
  | `String value -> value
  | _ -> Alcotest.failf "expected string field: %s" key
;;

let snapshot ~keepers_dir ~keeper_id =
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
  | Ok snapshot -> snapshot
  | Error detail -> Alcotest.fail detail
;;

let current_ids ~keepers_dir ~keeper_id =
  match snapshot ~keepers_dir ~keeper_id with
  | None -> []
  | Some snapshot -> List.map Types.memory_id snapshot.facts
;;

let revision ~keepers_dir ~keeper_id =
  Option.map (fun (snapshot : Current.t) -> snapshot.revision) (snapshot ~keepers_dir ~keeper_id)
;;

type env =
  { config : Masc.Workspace.config
  ; keepers_dir : string
  }

let with_env f =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  f { config; keepers_dir }
;;

let log_path env ~keeper_id =
  Log_store.path_for_keepers_dir ~keepers_dir:env.keepers_dir ~keeper_id
;;

(* The commit lines of the Keeper's commit log, oldest first. *)
let commits env ~keeper_id =
  match
    Log_store.fold (log_path env ~keeper_id) ~init:[] ~f:(fun seen (scanned : Log_store.scanned) ->
      match scanned.line with
      | Ok (Committed commit) -> commit :: seen
      | Ok (Started _) -> seen
      | Error (_ : Log_store.undecodable) -> Alcotest.fail "a commit log line does not decode")
  with
  | Ok seen -> List.rev seen
  | Error error -> Alcotest.fail (Masc.Private_jsonl_scan.error_to_string error)
;;

let last_commit env ~keeper_id : Log.commit =
  match List.rev (commits env ~keeper_id) with
  | commit :: _ -> commit
  | [] -> Alcotest.fail "the commit log holds no commit"
;;

let removal_text : Effects.removal -> string = function
  | Dropped { reason } -> "dropped: " ^ reason
  | Merged_into successor -> "merged into " ^ successor
  | Revised_into successor -> "revised into " ^ successor
  | Superseded_by successor -> "superseded by " ^ successor
  | Retracted { by = Keeper; reason } -> "retracted by the keeper: " ^ reason
  | Retracted { by = Operator operator; reason } -> "retracted by " ^ operator ^ ": " ^ reason
  | Support_lost { missing } -> "support lost: " ^ String.concat "," missing
  | Molted { reason } -> "molted: " ^ reason
;;

let removed (commit : Log.commit) =
  List.map
    (fun ((fact : Types.fact), removal) -> Types.memory_id fact, removal_text removal)
    commit.effects.removed
;;

let write env (meta : Masc.Keeper_meta_contract.keeper_meta) ?supersedes ?derivation content =
  let args =
    `Assoc
      ([ "content", `String content ]
       @ Option.fold ~none:[] ~some:(fun id -> [ "supersedes", `String id ]) supersedes
       @ Option.fold
           ~none:[]
           ~some:(fun (rule_id, premise_ids) ->
             [ "rule_id", `String rule_id
             ; "premise_ids", `List (List.map (fun id -> `String id) premise_ids)
             ])
           derivation)
  in
  Masc_test_deps.Memory_tool_case.writer ~config:env.config meta.name;
  (Masc.Keeper_tool_memory_write.write ~config:env.config ~meta ~args)
    .Masc.Keeper_tool_execution.raw_output
  |> Yojson.Safe.from_string
;;

let check_ok label response =
  Alcotest.(check bool) label true (json_field "ok" response = `Bool true)
;;

let check_refused ~error_kind label response =
  Alcotest.(check bool) (label ^ ": refused") true (json_field "ok" response = `Bool false);
  Alcotest.(check string) (label ^ ": error_kind") error_kind (string_field "error_kind" response)
;;

let has_field key = function
  | `Assoc fields -> List.mem_assoc key fields
  | _ -> Alcotest.fail "expected JSON object"
;;

let string_list_field key json =
  match json_field key json with
  | `List values ->
    List.map
      (function
        | `String value -> value
        | _ -> Alcotest.failf "expected strings in %s" key)
      values
  | _ -> Alcotest.failf "expected list field: %s" key
;;

(* A claim the Keeper wrote itself, through the tool. *)
let seed env meta claim =
  let response = write env meta claim in
  check_ok ("seed: " ^ claim) response;
  string_field "memory_id" response
;;

(* What a write may not move when it writes nothing. *)
type before =
  { ids : string list
  ; revision : int option
  ; commits : int
  }

let before env ~keeper_id =
  { ids = current_ids ~keepers_dir:env.keepers_dir ~keeper_id
  ; revision = revision ~keepers_dir:env.keepers_dir ~keeper_id
  ; commits = List.length (commits env ~keeper_id)
  }
;;

let check_nothing_written env ~keeper_id (was : before) label =
  let keepers_dir = env.keepers_dir in
  Alcotest.(check (list string))
    (label ^ ": current facts unchanged")
    was.ids
    (current_ids ~keepers_dir ~keeper_id);
  Alcotest.(check (option int))
    (label ^ ": no new revision")
    was.revision
    (revision ~keepers_dir ~keeper_id);
  Alcotest.(check int)
    (label ^ ": no commit line")
    was.commits
    (List.length (commits env ~keeper_id))
;;

let test_supersede_replaces_the_earlier_claim () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-a" in
  let keeper_id = meta.name in
  let first_id = seed env meta "position: stage 1, checkpoint 3" in
  let first_seen_before =
    match snapshot ~keepers_dir:env.keepers_dir ~keeper_id with
    | Some { facts = [ first ]; _ } -> first.first_seen
    | Some _ | None -> Alcotest.fail "expected the seeded fact alone"
  in
  let lines_before = List.length (commits env ~keeper_id) in
  let second = write env meta ~supersedes:first_id "position: stage 2, checkpoint 1" in
  check_ok "superseding write" second;
  let second_id = string_field "memory_id" second in
  Alcotest.(check string)
    "receipt names the superseded fact"
    first_id
    (string_field "superseded_memory_id" second);
  Alcotest.(check string)
    "the successor is a new fact"
    "inserted"
    (string_field "identity_disposition" second);
  Alcotest.(check (list string))
    "the receipt names what left"
    [ first_id ]
    (string_list_field "removed_memory_ids" second);
  Alcotest.(check (list string))
    "only the successor is current"
    [ second_id ]
    (current_ids ~keepers_dir:env.keepers_dir ~keeper_id);
  (match snapshot ~keepers_dir:env.keepers_dir ~keeper_id with
   | Some { facts = [ successor ]; updated_at; _ } ->
     Alcotest.(check (float 0.))
       "the successor is first seen when the fact it replaces was"
       first_seen_before
       successor.first_seen;
     Alcotest.(check (float 0.))
       "its last_seen is the commit that wrote it"
       updated_at
       successor.last_seen
   | Some _ | None -> Alcotest.fail "expected exactly one current fact");
  Alcotest.(check int)
    "one commit line for the removal and the claim together"
    (lines_before + 1)
    (List.length (commits env ~keeper_id));
  let commit = last_commit env ~keeper_id in
  Alcotest.(check (list (pair string string)))
    "the line keeps the removed fact with what replaced it"
    [ first_id, "superseded by " ^ second_id ]
    (removed commit);
  Alcotest.(check (list string))
    "and the claim it added"
    [ second_id ]
    (List.map Types.memory_id commit.effects.added)
;;

(* A derived fact resting only on the superseded fact loses its support in
   the same commit, and the receipt names it the way a retraction does. *)
let test_supersede_reports_the_derived_facts_it_invalidates () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-cascade" in
  let keeper_id = meta.name in
  let premise_id = seed env meta "the build is green" in
  let derived = write env meta ~derivation:("green_means_ready", [ premise_id ]) "ready to release" in
  check_ok "derived write" derived;
  let derived_id = string_field "memory_id" derived in
  let response = write env meta ~supersedes:premise_id "the build is red" in
  check_ok "superseding the premise" response;
  let successor_id = string_field "memory_id" response in
  Alcotest.(check (list string))
    "the derived fact left with its premise"
    [ successor_id ]
    (current_ids ~keepers_dir:env.keepers_dir ~keeper_id);
  Alcotest.(check (list string))
    "removed_memory_ids names the superseded and the derived fact"
    (List.sort compare [ premise_id; derived_id ])
    (List.sort compare (string_list_field "removed_memory_ids" response));
  match json_field "support_invalidations" response with
  | `List [ invalidation ] ->
    Alcotest.(check string) "the invalidated fact" derived_id (string_field "memory_id" invalidation);
    Alcotest.(check (list string))
      "its missing premise"
      [ premise_id ]
      (string_list_field "missing_premise_ids" invalidation)
  | _ -> Alcotest.fail "expected exactly one support invalidation"
;;

(* A successor derived from the fact it replaces would lose its own support
   in the commit that writes it. That is told apart from a premise the store
   never had. *)
let test_successor_cannot_rest_on_the_fact_it_replaces () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-own-premise" in
  let keeper_id = meta.name in
  let premise_id = seed env meta "stage 1 cleared" in
  let was = before env ~keeper_id in
  let label = "successor rests on the target" in
  let response =
    write
      env
      meta
      ~supersedes:premise_id
      ~derivation:("next_stage", [ premise_id ])
      "stage 2 is open"
  in
  check_refused ~error_kind:"supersedes_premise_of_successor" label response;
  Alcotest.(check string) "rejected field" "premise_ids" (string_field "rejected_field" response);
  Alcotest.(check (list string))
    "missing premise is the superseded fact"
    [ premise_id ]
    (string_list_field "missing_premise_ids" response);
  check_nothing_written env ~keeper_id was label;
  let absent = "sha256:" ^ String.make 64 'c' in
  let label = "successor rests on an absent fact" in
  let response =
    write
      env
      meta
      ~supersedes:premise_id
      ~derivation:("next_stage", [ absent ])
      "stage 2 is open"
  in
  check_refused ~error_kind:"unsupported_derivation" label response;
  Alcotest.(check (list string))
    "missing premise is the absent fact"
    [ absent ]
    (string_list_field "missing_premise_ids" response);
  check_nothing_written env ~keeper_id was label
;;

(* Bytes already current under another identity are seen again, exactly as a
   plain write of them would be: first_seen and origin stay, only last_seen
   moves. The receipt carries no basis: the commit does not hold the one the
   fact has. *)
let test_supersede_into_an_existing_claim_reobserves_it () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-existing" in
  let keeper_id = meta.name in
  let old_id = seed env meta "status: blocked on review" in
  let kept_id = seed env meta "status: merged" in
  let kept_before =
    match snapshot ~keepers_dir:env.keepers_dir ~keeper_id with
    | Some { facts; _ } ->
      (match List.find_opt (fun fact -> String.equal (Types.memory_id fact) kept_id) facts with
       | Some fact -> fact
       | None -> Alcotest.fail "the kept claim is not current")
    | None -> Alcotest.fail "no snapshot after the seeds"
  in
  let response = write env meta ~supersedes:old_id "status: merged" in
  check_ok "superseding into an existing claim" response;
  Alcotest.(check string)
    "the existing claim is seen again, not copied"
    "reobserved"
    (string_field "identity_disposition" response);
  Alcotest.(check bool) "a claim seen again has no basis in the receipt" false
    (has_field "basis" response);
  (match snapshot ~keepers_dir:env.keepers_dir ~keeper_id with
   | Some { facts = [ kept ]; updated_at; _ } ->
     Alcotest.(check string) "the existing claim is the one left" kept_id (Types.memory_id kept);
     Alcotest.(check (float 0.)) "its first_seen is kept" kept_before.first_seen kept.first_seen;
     Alcotest.(check (float 0.)) "its last_seen is the commit's" updated_at kept.last_seen
   | Some _ | None -> Alcotest.fail "expected exactly one current fact");
  let commit = last_commit env ~keeper_id in
  Alcotest.(check (list (pair string string)))
    "the old claim left for the existing one"
    [ old_id, "superseded by " ^ kept_id ]
    (removed commit);
  Alcotest.(check (list string)) "which the line only touches" [ kept_id ] commit.effects.touched;
  Alcotest.(check int) "nothing is added" 0 (List.length commit.effects.added)
;;

let test_refusals_write_nothing () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-refusals" in
  let other = make_meta "supersede-other" in
  let keeper_id = meta.name in
  let own_id = seed env meta "position: stage 1" in
  let others_id = seed env other "someone else's claim" in
  let was = before env ~keeper_id in
  let refused ~error_kind label response =
    check_refused ~error_kind label response;
    check_nothing_written env ~keeper_id was label
  in
  let unknown = write env meta ~supersedes:("sha256:" ^ String.make 64 'a') "position: stage 2" in
  refused ~error_kind:"supersedes_not_current" "unknown id" unknown;
  Alcotest.(check string) "the refusal names the field" "supersedes"
    (string_field "rejected_field" unknown);
  refused
    ~error_kind:"supersedes_not_current"
    "another keeper's id"
    (write env meta ~supersedes:others_id "position: stage 2");
  refused
    ~error_kind:"supersedes_self"
    "the same bytes as the superseded claim"
    (write env meta ~supersedes:own_id "position: stage 1");
  refused
    ~error_kind:"supersedes_invalid"
    "an id that is not a memory identity"
    (write env meta ~supersedes:"mem_01K4Z5" "position: stage 2");
  refused
    ~error_kind:"supersedes_invalid"
    "a padded memory identity"
    (write env meta ~supersedes:(" " ^ own_id) "position: stage 2");
  Alcotest.(check (list string))
    "the other keeper's claim is untouched"
    [ others_id ]
    (current_ids ~keepers_dir:env.keepers_dir ~keeper_id:other.name)
;;

(* Whose fact it was does not matter: one the Librarian put in Memory is
   superseded like one the Keeper wrote. The snapshot is there before the
   Keeper's writer first opens its store, which takes it as Memory. *)
let test_a_librarian_fact_is_superseded_like_the_keepers_own () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-injected" in
  let keeper_id = meta.name in
  let injected : Types.fact =
    Types.observed
      ~claim:"librarian summary of the session"
      ~category:Types.Fact
      ~now:100.
      ~origin:{ kind = Types.Injected; trace_id = "pass" }
  in
  let snap : Current.t =
    { revision = 1
    ; updated_at = 100.
    ; source = { Current.kind = Current.Librarian; trace_id = "pass" }
    ; facts = [ injected ]
    ; change = { added = [ injected ]; removed = []; retained = 0; invalidated = [] }
    }
  in
  Fs_compat.mkdir_p env.keepers_dir;
  (match
     Fs_compat.save_file_atomic_strict
       (Current.path_for_keepers_dir ~keepers_dir:env.keepers_dir ~keeper_id)
       (Yojson.Safe.pretty_to_string (Current.to_json snap) ^ "\n")
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let injected_id = Types.memory_id injected in
  let response = write env meta ~supersedes:injected_id "my own summary of the session" in
  check_ok "superseding the Librarian's fact" response;
  Alcotest.(check string) "the receipt names it" injected_id
    (string_field "superseded_memory_id" response);
  Alcotest.(check (list string))
    "only the Keeper's claim is current"
    [ string_field "memory_id" response ]
    (current_ids ~keepers_dir:env.keepers_dir ~keeper_id);
  Alcotest.(check (list (pair string string)))
    "the line keeps the Librarian's fact with what replaced it"
    [ injected_id, "superseded by " ^ string_field "memory_id" response ]
    (removed (last_commit env ~keeper_id))
;;

(* A [supersedes] that names a fact already gone is answered from what is
   current now. The same call again finds its claim current and says so;
   another claim finds neither and is refused. Only the separate comparison
   can name the current replacement. *)
let test_a_target_that_already_left () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-twice" in
  let keeper_id = meta.name in
  let first_id = seed env meta "deploy window: tuesday" in
  let second = write env meta ~supersedes:first_id "deploy window: thursday" in
  check_ok "first supersession" second;
  let was = before env ~keeper_id in
  let again = write env meta ~supersedes:first_id "deploy window: thursday" in
  check_ok "the same call again" again;
  Alcotest.(check string) "says the claim is already current in its place"
    "already_superseded" (string_field "outcome" again);
  Alcotest.(check string) "with the claim's identity" (string_field "memory_id" second)
    (string_field "memory_id" again);
  Alcotest.(check bool) "and no rows written" true (json_field "rows_written" again = `Int 0);
  check_nothing_written env ~keeper_id was "the same call again";
  let stale = write env meta ~supersedes:first_id "deploy window: tuesday" in
  check_refused ~error_kind:"supersedes_not_current" "the original bytes have also left" stale;
  check_nothing_written env ~keeper_id was "the old bytes cannot restore the replaced fact";
  let other = write env meta ~supersedes:first_id "deploy window: friday" in
  check_refused ~error_kind:"supersedes_not_current" "another claim for the gone target" other;
  Alcotest.(check bool) "the refusal carries no removal record" false
    (has_field "supersedes_removed" other);
  Alcotest.(check bool) "a completed duplicate asks for no recheck" false
    (has_field "rechecked_replacement" again);
  let link = json_field "rechecked_replacement" other in
  Alcotest.(check string) "target stays the requested id" first_id
    (string_field "supersedes" other);
  Alcotest.(check string) "a separate read identifies the current claim"
    (string_field "memory_id" second) (string_field "into" link);
  Alcotest.(check bool) "the revision is the one that installed it" true
    (json_field "revision" link = json_field "revision" second);
  Alcotest.(check bool) "no text or success id in a refusal" false
    (has_field "text" link || has_field "memory_id" other || has_field "superseded_memory_id" other);
  check_nothing_written env ~keeper_id was "another claim for the gone target";
  ignore (seed env meta "unrelated entry");
  let now = before env ~keeper_id in
  let later = write env meta ~supersedes:first_id "deploy window: friday" in
  check_refused ~error_kind:"supersedes_not_current" "an older change" later;
  Alcotest.(check bool) "the older replacement cannot be inferred from current facts" false
    (has_field "rechecked_replacement" later);
  let answer receipt =
    Yojson.Safe.to_string receipt |> Masc.Keeper_tool_memory_write.answer_of_output
  in
  Alcotest.(check bool) "the additional evidence does not reset the repeat guard" true
    (Option.is_some (answer other) && answer other = answer later);
  check_nothing_written env ~keeper_id now "no retargeting even when the new claim survives"
;;

(* A search match says who put the fact there. *)
let test_search_names_each_current_match_origin () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-origin" in
  let keeper_id = meta.name in
  let authored_id = seed env meta "harbor status: authored note" in
  let injected : Types.fact =
    Types.observed
      ~claim:"harbor status: librarian summary"
      ~category:Types.Fact
      ~now:100.
      ~origin:{ kind = Types.Injected; trace_id = "pass" }
  in
  let current =
    match snapshot ~keepers_dir:env.keepers_dir ~keeper_id with
    | Some current -> current
    | None -> Alcotest.fail "expected the authored write to be current"
  in
  let next_snap : Current.t =
    { revision = current.revision + 1
    ; updated_at = Unix.gettimeofday ()
    ; source = { Current.kind = Current.Librarian; trace_id = "pass" }
    ; facts = current.facts @ [ injected ]
    ; change =
        { added = [ injected ]
        ; removed = []
        ; retained = List.length current.facts
        ; invalidated = []
        }
    }
  in
  (match
     Fs_compat.save_file_atomic_strict
       (Current.path_for_keepers_dir ~keepers_dir:env.keepers_dir ~keeper_id)
       (Yojson.Safe.pretty_to_string (Current.to_json next_snap) ^ "\n")
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let response =
    Runtime.keeper_memory_search_json
      ~config:env.config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "harbor status"; "source", `String "current"; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  let origin_of memory_id =
    match json_field "matches" response with
    | `List matches ->
      (match
         List.find_opt (fun m -> String.equal memory_id (string_field "memory_id" m)) matches
       with
       | Some matched -> string_field "origin" matched
       | None -> Alcotest.failf "no match with memory_id %s" memory_id)
    | _ -> Alcotest.fail "expected a matches list"
  in
  Alcotest.(check string) "the keeper's own write" "authored" (origin_of authored_id);
  Alcotest.(check string)
    "the Librarian's copy"
    "injected"
    (origin_of (Types.memory_id injected))
;;

let test_supersedes_cannot_ride_a_source_bound_claim () =
  match
    Masc.Keeper_tool_memory_validation.validate_memory_write_args
      (`Assoc
          [ "content", `String "config says eu-west-1"
          ; "source_path", `String "config/deploy.env"
          ; "supersedes", `String ("sha256:" ^ String.make 64 'b')
          ])
  with
  | Error error_kind ->
    Alcotest.(check string)
      "error kind"
      "supersedes_with_source_path_unsupported"
      (Masc.Keeper_tool_memory_validation.memory_write_error_kind_to_string error_kind)
  | Ok (_ : Masc.Keeper_tool_memory_validation.memory_write) ->
    Alcotest.fail "supersedes with source_path was accepted"
;;

let test_history_before_writer_start () =
  with_env @@ fun env ->
  let live = make_meta "before-restart" and offline = make_meta "after-restart" in
  let path keeper_id = Current.path_for_keepers_dir ~keepers_dir:env.keepers_dir ~keeper_id in
  let read file = In_channel.with_open_bin file In_channel.input_all in
  let save file bytes =
    match Fs_compat.save_file_atomic file bytes with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let id = seed env live "harbor window: monday" in
  let before = read (path live.name) in
  check_ok "supersede" (write env live ~supersedes:id "harbor window: tuesday");
  let after = read (path live.name) in
  (* Replay the files at a name with no running writer. A crash can leave
     the journal one commit ahead of the snapshot. *)
  save (log_path env ~keeper_id:offline.name) (read (log_path env ~keeper_id:live.name));
  let search bytes query =
    save (path offline.name) bytes;
    Runtime.keeper_memory_search_json ~config:env.config ~meta:offline
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String query; "source", `String "absorbed" ])
    |> Yojson.Safe.from_string
  in
  List.iter (fun (bytes, query) ->
    let answer = search bytes query in
    Alcotest.(check string) "read a different snapshot" "journal_mismatch"
      (string_field "state" (json_field "memory_writer" answer));
    Alcotest.(check bool) "absence is unproven" false (has_field "no_match" answer))
    [before, "monday"; after ^ " ", "saturday"];
  Alcotest.(check bool) "matching bytes restore the superseded fact" true
    (json_field "match_count" (search after "monday") = `Int 1);
  Alcotest.(check bool) "an unrelated query is conclusive again" true
    (json_field "no_match" (search after "saturday") = `Bool true);
  let journal = log_path env ~keeper_id:offline.name in
  Sys.remove journal;
  let incomplete () =
    let answer = search after "monday" in
    Alcotest.(check bool) "lost journal cannot prove no earlier supersession" false
      (has_field "no_match" answer);
    Alcotest.(check string) "the snapshot has an earlier revision" "journal_mismatch"
      (string_field "state" (json_field "memory_writer" answer))
  in
  incomplete ();
  save journal "";
  incomplete ();
  save journal "unterminated";
  incomplete ();
  Sys.remove journal;
  let standalone =
    Masc.Librarian_envelope.empty ~at:200. ~turn_log:(Masc.Keeper_turn_log.Log_id.fresh ()) in
  let bytes = Yojson.Safe.to_string (Current.to_json standalone) in
  Alcotest.(check bool) "a standalone initial snapshot remains a local answer" true
    (json_field "no_match" (search bytes "saturday") = `Bool true)
;;

(* Every commit of any Keeper collects the inventory of all of them. Files that
   stayed as they were are answered from the last read; the writer's word and
   any changed file are not. *)
let test_inventory_keeps_unchanged_files_only () =
  with_env
  @@ fun env ->
  let module Context = Masc.Workspace_memory_context in
  let meta = make_meta "kept-inventory" in
  let collected () =
    match Context.collect ~base_path:env.config.base_path with
    | Error detail -> Alcotest.fail detail
    | Ok observed ->
      (match Context.keepers observed with
       | [ row ] -> row
       | _ -> Alcotest.fail "expected one Keeper")
  in
  let snapshot_of (row : Context.keeper) =
    match row.ordinary, row.departures with
    | Available snapshot, Available _ -> snapshot
    | _ -> Alcotest.fail "the running writer vouches for both files"
  in
  let claims (snapshot : Current.t) =
    List.map (fun (fact : Types.fact) -> fact.claim) snapshot.facts
  in
  (* A file read right after a write is not kept: a second write in the same
     step of the file clock would look like the first. *)
  let read_settled () =
    Unix.sleepf 0.06;
    snapshot_of (collected ())
  in
  let monday = seed env meta "harbor window: monday" in
  let first = read_settled () in
  Alcotest.(check bool) "unchanged files are not decoded again" true
    (first == snapshot_of (collected ()));
  check_ok "supersede" (write env meta ~supersedes:monday "harbor window: tuesday");
  Alcotest.(check (list string)) "a commit is seen at once" [ "harbor window: tuesday" ]
    (claims (snapshot_of (collected ())));
  ignore (read_settled () : Current.t);
  let journal = log_path env ~keeper_id:meta.name in
  let original = In_channel.with_open_bin journal In_channel.input_all in
  let save bytes =
    match Fs_compat.save_file_atomic journal bytes with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  save (String.sub original 0 (String.index original '\n' + 1));
  (match (collected ()).departures with
   | Unavailable _ -> ()
   | Missing | Available _ -> Alcotest.fail "a journal that lost its tail was answered from the last read");
  save original;
  Alcotest.(check (list string)) "the restored journal is trusted again" [ "harbor window: tuesday" ]
    (claims (read_settled ()))
;;

(* What a supersede took out is found by source=absorbed, named with the
   claim that took its place. The combined search can explain both sides
   of a correction even if their wording overlaps. *)
let test_search_finds_what_a_supersede_took_out () =
  with_env
  @@ fun env ->
  let meta = make_meta "supersede-search" in
  let first_id = seed env meta "harbor window: monday" in
  let second = write env meta ~supersedes:first_id "harbor window: tuesday" in
  check_ok "superseding write" second;
  let second_id = string_field "memory_id" second in
  let search source query =
    Runtime.keeper_memory_search_json
      ~config:env.config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String query; "source", `String source; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  let matches response =
    match json_field "matches" response with
    | `List matches -> matches
    | _ -> Alcotest.fail "expected a matches list"
  in
  (match matches (search "absorbed" "harbor window") with
   | [ absorbed ] ->
     Alcotest.(check string) "the fact that left" first_id (string_field "memory_id" absorbed);
     Alcotest.(check string) "how it left" "superseded" (string_field "how" absorbed);
     Alcotest.(check string) "where it went" second_id (string_field "into" absorbed);
     Alcotest.(check bool) "which is current" true
       (json_field "into_current" absorbed = `Bool true)
   | _ -> Alcotest.fail "expected the superseded fact alone");
  let both = matches (search "all" "harbor window") in
  Alcotest.(check (list string)) "both versions remain reachable in combined search"
    (List.sort String.compare [first_id; second_id])
    (List.map (string_field "memory_id") both |> List.sort String.compare);
  let prior = List.find (fun row -> string_field "memory_id" row = first_id) both in
  Alcotest.(check bool) "the old result points to the actual current version" true
    (string_field "into" prior = second_id && json_field "into_current" prior = `Bool true);
  Alcotest.(check (list string)) "current still contains only the new version"
    [ second_id ] (List.map (string_field "memory_id") (matches (search "current" "harbor window")));
  Alcotest.(check (list string))
    "a query only the old claim answers keeps it"
    [ "harbor window: monday" ]
    (List.map (string_field "text") (matches (search "all" "monday")));
  let scopes = [ "current"; "all"; "absorbed"; "dropped" ] in
  List.iter (fun scope ->
    Alcotest.(check bool) "an open writer names the bytes used" false
      (has_field "memory_writer" (search scope "harbor window"))) scopes;
  let path = Current.path_for_keepers_dir ~keepers_dir:env.keepers_dir ~keeper_id:meta.name in
  let bytes = In_channel.with_open_bin path In_channel.input_all in
  let save content =
    match Fs_compat.save_file_atomic path content with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  (* File bytes can be intact while the log used to answer historical
     queries has lost the supersession. Exercise the real scan. *)
  let journal = log_path env ~keeper_id:meta.name in
  let original = In_channel.with_open_bin journal In_channel.input_all in
  let set_log bytes =
    match Fs_compat.save_file_atomic journal bytes with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let module Context = Masc.Workspace_memory_context in
  let collected () =
    match Context.collect ~base_path:env.config.base_path with
    | Error detail -> Alcotest.fail detail
    | Ok observed ->
      match Context.keepers observed with
      | [ row ] -> row
      | _ -> Alcotest.fail "expected one Keeper"
  in
  let inventory () = (collected ()).departures in
  let replacement () =
    let binding = Masc.Keeper_memory_writers.binding ~base_path:env.config.base_path in
    Masc.Keeper_memory_observation.latest_replacement
      ~binding ~keeper_id:meta.name ~memory_id:first_id
    |> Option.map (fun (row : Masc.Keeper_memory_observation.replacement) -> row.into)
  in
  Alcotest.(check (option string)) "the published change is still readable"
    (Some second_id) (replacement ());
  let expect_gap () =
    Alcotest.(check (option string)) "inconsistent journal offers no new target"
      None (replacement ());
    (match inventory () with
     | Masc.Workspace_memory_context.Unavailable { reason = Writer_history_mismatch; _ } -> ()
     | _ -> Alcotest.fail "an active writer must confirm the row before support can change");
    List.iter (fun scope ->
      let result = search scope "monday" in
      Alcotest.(check string) "incomplete history is explicit" "journal_mismatch"
        (string_field "state" (json_field "memory_writer" result));
      Alcotest.(check bool) "no conclusive negative" false (has_field "no_match" result))
      [ "absorbed"; "dropped"; "all" ];
    Alcotest.(check bool) "current does not consult the archive" false
      (has_field "memory_writer" (search "current" "harbor"))
  in
  let prefix, commit =
    match Log_store.read_tail journal with
    | Ok (Written { last_at; last = Committed line; _ }) -> String.sub original 0 last_at, line
    | _ -> Alcotest.fail "expected a supersession as the last line"
  in
  set_log prefix;
  expect_gap ();
  Sys.remove journal;
  expect_gap ();
  (* A different but decodable tail at the same sequence, revision,
     snapshot digest and byte position. *)
  let changed = Log.Committed { commit with effects = { commit.effects with removed = [] } } in
  let row = Masc.Librarian_log_codec.to_json changed |> Yojson.Safe.to_string in
  let padding = String.length original - String.length prefix - String.length row - 1 in
  set_log (prefix ^ row ^ String.make padding ' ' ^ "\n");
  (match Log_store.read_tail journal with
   | Ok (Written { rows_end; last = Committed { effects = { removed = []; _ }; _ }; _ }) ->
     Alcotest.(check int) "valid replacement has the same end" (String.length original) rows_end
   | _ -> Alcotest.fail "replacement must decode");
  expect_gap ();
  let start = String.index original '\n' + 1 in
  set_log (String.sub original start (String.length original - start));
  expect_gap ();
  set_log (original ^ "partial final record");
  Alcotest.(check bool) "an unfinished append is not a committed row" false
    (has_field "memory_writer" (search "absorbed" "monday"));
  set_log original;
  (match inventory () with
   | Masc.Workspace_memory_context.Available _ -> ()
   | _ -> Alcotest.fail "restored journal should match the active writer");
  Alcotest.(check bool) "restoring the journal restores a conclusive search" true
    (has_field "no_match" (search "dropped" "monday"));
  (* Same revision, facts and decoded snapshot. The line names other bytes. *)
  let archive = Log_store.archive_path_of_log_path journal in
  Unix.mkdir archive 0o700;
  (match collected () with
   | { ordinary = Available _; departures = Unavailable { reason = History_read_failed; _ }; _ } -> ()
   | _ -> Alcotest.fail "the active writer still names the file");
  save (bytes ^ " ");
  Alcotest.(check (option string)) "even a decodable snapshot with different bytes has no link"
    None (replacement ());
  (match collected () with
   | { ordinary = Unavailable { reason = Writer_snapshot_mismatch; _ }
     ; departures = Unavailable { reason = History_read_failed; _ }; _ } -> ()
   | _ -> Alcotest.fail "an unreadable archive cannot excuse a different snapshot");
  Unix.rmdir archive;
  List.iter (fun scope ->
    let result = search scope "absent-observation" in
    Alcotest.(check string) "a mismatched snapshot is explicitly unchecked"
      "snapshot_mismatch" (string_field "state" (json_field "memory_writer" result));
    Alcotest.(check bool) "absence is not established" false (has_field "no_match" result)) scopes;
  Sys.remove path;
  Alcotest.(check string) "the named snapshot went missing"
    "snapshot_mismatch" (string_field "state" (json_field "memory_writer" (search "current" "harbor")));
  save bytes;
  Alcotest.(check (option string)) "the exact snapshot restores the comparison"
    (Some second_id) (replacement ());
  Alcotest.(check bool) "the original bytes are trusted again" false
    (has_field "memory_writer" (search "current" "harbor window"));
  (* A change made outside the writer stops the store at the next write.
     The snapshot is still read, and the answer says why writes are refused. *)
  let held =
    match snapshot ~keepers_dir:env.keepers_dir ~keeper_id:meta.name with
    | Some held -> held
    | None -> Alcotest.fail "expected a current snapshot"
  in
  let outside : Current.t =
    { held with
      revision = held.revision + 1
    ; updated_at = Unix.gettimeofday ()
    ; source = { Current.kind = Current.Librarian; trace_id = "outside" }
    }
  in
  (match
     Fs_compat.save_file_atomic
       (Current.path_for_keepers_dir ~keepers_dir:env.keepers_dir ~keeper_id:meta.name)
       (Yojson.Safe.to_string (Current.to_json outside))
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check bool)
    "the next write is refused"
    true
    (json_field "ok" (write env meta "harbor window: thursday") = `Bool false);
  let stopped = search "current" "harbor window" in
  Alcotest.(check (list string))
    "the snapshot is still read"
    [ "harbor window: tuesday" ]
    (List.map (string_field "text") (matches stopped));
  match json_field "memory_writer" stopped with
  | `Assoc _ as writer ->
    Alcotest.(check string) "the writer is stopped" "stopped" (string_field "state" writer);
    Alcotest.(check string) "and says why" "store_stopped_log_diverged" (string_field "stop" writer)
  | _ -> Alcotest.fail "expected the writer's state"
;;

let test_rechecking_an_interrupted_read () =
  with_env @@ fun env ->
  let meta = make_meta "supersede-between-reads" in
  let keeper_id = meta.name in
  let old = seed env meta "prior deadline" in
  let replace () = write env meta ~supersedes:old "new deadline" in
  let receipt = replace () in
  check_ok "initial change" receipt;
  let next = string_field "memory_id" receipt in
  let stable = before env ~keeper_id in
  let binding = Masc.Keeper_memory_writers.binding ~base_path:env.config.base_path in
  let recheck after_read =
    Masc.Keeper_memory_observation.For_testing.latest_replacement
      ~after_read ~binding ~keeper_id ~memory_id:old
    |> Option.map (fun (row : Masc.Keeper_memory_observation.replacement) -> row.into)
  in
  let reached = ref false in
  Alcotest.(check (option string)) "a failed read never suggests a new target" None
    (recheck (fun () -> reached := true; raise Exit));
  Alcotest.(check bool) "the failure occurred during the comparison" true !reached;
  (match recheck (fun () -> raise (Eio.Cancel.Cancelled Exit)) with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | _ -> Alcotest.fail "a cancelled comparison must not return a refusal");
  (* Identical snapshot and tail afterwards. Only a second sample can tell
     that the writer has already served another request. Assert its outcome
     outside [recheck] so a caught exception cannot pass this test. *)
  let between = ref None in
  let observed = recheck (fun () -> between := Some (replace ())) in
  let duplicate = Option.get !between in
  Alcotest.(check string) "an intervening duplicate changed no files"
    "already_superseded" (string_field "outcome" duplicate);
  check_nothing_written env ~keeper_id stable "the comparison and duplicate wrote nothing";
  Alcotest.(check (option string)) "another interval invalidates identical bytes" None observed;
  Alcotest.(check (option string)) "a fresh comparison succeeds in one interval"
    (Some next) (recheck (Fun.const ()))
;;

let test_only_a_single_new_successor_is_comparable () =
  let make claim =
    Types.observed ~claim ~category:Fact ~now:1.
      ~origin:{ kind = Injected; trace_id = "revision" }
  in
  let old = make "old" and peer = make "other" and next = make "changed" in
  let memory_id = Types.memory_id old and into = Types.memory_id next in
  let revised = old, Effects.Revised_into into in
  let check label ?(added = [ next ]) ?(touched = []) removed expected =
    let effects = { Effects.empty with removed; added; touched } in
    Alcotest.(check (option string)) label expected
      (Masc.Keeper_memory_left.single_replacement effects ~memory_id)
  in
  check "a Librarian revision can be rechecked" [ revised ] (Some into);
  check "an unrelated support loss is separate"
    [ revised; peer, Support_lost { missing = [memory_id] } ] (Some into);
  check "a merge is not a one-to-one correction" [ old, Merged_into into ] None;
  check "two revisions coalesced on one successor"
    [ revised; peer, Revised_into into ] None;
  check "the original target was used twice"
    [ revised; old, Dropped { reason = "conflicting" } ] None;
  check "a pre-existing claim is not new" ~added:[] ~touched:[into] [ revised ] None;
  check "the successor also left"
    [ revised; next, Dropped { reason = "gone" } ] None;
  check "the old claim returned" ~added:[old;next] [ revised ] None;
  let scope =
    Masc.Connector_memory_scope.of_json
      (`Assoc
        [ "account", `Assoc
            [ "kind", `String "discord_user"; "version", `Int 1
            ; "user_id", `String "900000000000000001" ]
        ; "destination", `Assoc
            [ "kind", `String "discord"; "channel_id", `String "900000000000000002"
            ; "guild_id", `String "900000000000000003" ] ])
    |> Result.get_ok
  in
  let personal = Types.personal_observation ~scope ~message_ids:[ "900000000000000004" ]
    |> Option.get in
  let private_fact = { next with basis = Observed (Personal personal) } in
  check "a new private fact with the same claim text is not a comparison target"
    ~added:[private_fact] [ old, Revised_into (Types.memory_id private_fact) ] None
;;

let () =
  let case name body =
    Alcotest.test_case name `Quick (Masc_test_deps.Memory_tool_case.run body)
  in
  Alcotest.run
    "keeper_memory_write_supersedes"
    [ ( "supersedes"
      , [ case "replaces the earlier claim in one commit" test_supersede_replaces_the_earlier_claim
        ; case
            "into an existing claim re-observes it"
            test_supersede_into_an_existing_claim_reobserves_it
        ; case
            "reports the derived facts it invalidates"
            test_supersede_reports_the_derived_facts_it_invalidates
        ; case
            "a successor cannot rest on the fact it replaces"
            test_successor_cannot_rest_on_the_fact_it_replaces
        ; case "refusals write nothing" test_refusals_write_nothing
        ; case
            "a fact the Librarian put there is superseded like the Keeper's own"
            test_a_librarian_fact_is_superseded_like_the_keepers_own
        ; case "a target that already left" test_a_target_that_already_left
        ; case "another interval, a failed read and cancellation" test_rechecking_an_interrupted_read
        ; case "one current successor for comparison" test_only_a_single_new_successor_is_comparable
        ; case "search names each current match's origin" test_search_names_each_current_match_origin
        ; case "history before writer start" test_history_before_writer_start
        ; case "inventory keeps unchanged files only" test_inventory_keeps_unchanged_files_only
        ; case "search finds what a supersede took out" test_search_finds_what_a_supersede_took_out
        ; case "cannot ride a source-bound claim" test_supersedes_cannot_ride_a_source_bound_claim
        ] )
    ]
;;
