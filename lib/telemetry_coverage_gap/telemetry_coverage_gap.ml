(** Durable telemetry coverage gaps.

    This store records write-path failures that leave one telemetry lane behind
    another.  Unified telemetry can then surface the gap even when the primary
    lane itself has no fresh rows to read. *)

(* [masc_root] is [<base>/.masc]. *)
let location masc_root =
  Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Telemetry_coverage_gaps)

let string_opt_json = function
  | Some value when String.trim value <> "" -> `String value
  | _ -> `Null

(* Derive (raw_error, error_class) from the optional [exn] /
   [error] inputs.  When both are present, [error] wins for the wire
   value (caller's explicit string is authoritative) while [exn] is
   still used for the typed errno match. A text-only error has class [Other]. *)
let derive_error_and_class ~error ~exn =
  match exn, error with
  | Some e, Some explicit ->
      let cls = System_error_class.classify_exn e in
      (Some explicit, Some cls)
  | Some e, None ->
      let cls = System_error_class.classify_exn e in
      (Some (Printexc.to_string e), Some cls)
  | None, Some s -> (Some s, Some (System_error_class.Other s))
  | None, None -> (None, None)

let class_json = function
  | None -> `Null
  | Some cls -> `String (System_error_class.to_short_tag cls)

let subscribers : (canonical_masc_root:string -> unit) Subscriber_list.t =
  Subscriber_list.create ()

let subscribe_changed callback = Subscriber_list.add subscribers callback

let notify_changed ~canonical_masc_root =
  Subscriber_list.notify subscribers ~name:"telemetry coverage gap writes" (fun callback ->
    callback ~canonical_masc_root)
;;

let record ~masc_root ~source ~producer ~durable_store ~dashboard_surface
    ~stale_reason ?keeper_name ?trace_id ?execution_id ?row_ts ?error ?exn () =
  let canonical_masc_root = Fs_compat.realpath_lenient masc_root in
  let raw_error, error_class = derive_error_and_class ~error ~exn in
  (* The OTel counter was severed in #20189 (retired scrape-backend
     purge) without an Otel_metric_store replacement; every coverage-gap
     record must also bump the counter so dashboards see gaps without
     reading the JSONL store. *)
  Otel_metric_store_core.inc_counter
    Otel_builtin_metric_names.metric_telemetry_coverage_gap
    ~labels:
      [
        ("source", source);
        ("producer", producer);
        ("dashboard_surface", dashboard_surface);
        ("stale_reason", stale_reason);
      ]
    ();
  let store = Dated_jsonl.open_store (location masc_root) in
  let now = Time_compat.now () in
  let json =
    `Assoc
      [
        ("schema", `String "masc.telemetry_coverage_gap.v1");
        ("ts", `Float now);
        ("ts_iso", `String (Masc_domain.iso8601_of_unix_seconds now));
        ("source", `String source);
        ("producer", `String producer);
        ("durable_store", `String durable_store);
        ("dashboard_surface", `String dashboard_surface);
        ("stale_reason", `String stale_reason);
        ("keeper_name", string_opt_json keeper_name);
        ("trace_id", string_opt_json trace_id);
        ("execution_id", string_opt_json execution_id);
        ("row_ts", match row_ts with
          | Some ts when Float.is_finite ts -> `Float ts
          | Some _ | None -> `Null);
        ("error", string_opt_json raw_error);
        ("error_class", class_json error_class);
      ]
  in
  Fun.protect
    ~finally:(fun () -> notify_changed ~canonical_masc_root)
    (fun () ->
      match Dated_jsonl.append_notifying_commit store json ~on_committed:ignore with
      | () -> ()
      | exception Dated_jsonl.Append_guard_skipped -> ())

type tool_source = Tool_calls | Trajectory
type proof = { execution_id : string; trace_id : string; recorded_at : float }
type tool_gaps = {
  visible : Yojson.Safe.t list;
  unresolved : int;
  confirmed : int;
  incomplete : bool;
}

let source_name = function
  | Tool_calls -> "tool_call_io"
  | Trajectory -> "trajectory_tool_call"

module Scope = Map.Make (struct
  type t = string * string option
  let compare = Stdlib.compare
end)

(* Build one shared index of retained failures, never one global tail.
   The presentation bound has no bearing on the selection or the verdict. *)
let retained : (string, Yojson.Safe.t list Scope.t * bool) File_version_cache.Strict.Paths.t =
  File_version_cache.Strict.Paths.create ~max_entries:32 ()

let read_retained store =
  File_version_cache.Strict.Paths.load retained (Dated_jsonl.base_dir store)
    ~paths:(fun () -> Dated_jsonl.paths store) ~decode:(fun () ->
      let rows = ref Scope.empty and incomplete = ref false in
      let step = function
        | Dated_jsonl.Malformed_json _ -> incomplete := true
        | Dated_jsonl.Parsed row ->
          match Json_util.get_string_nonempty row "source" with
          | None -> incomplete := true
          | Some source ->
            let key = source, Json_util.get_string_nonempty row "keeper_name" in
            rows := Scope.update key (fun prior -> Some (row :: Option.value prior ~default:[])) !rows in
      Dated_jsonl.iter_all_entries_result store step
      |> Result.map (fun () -> !rows, !incomplete))

let finite row key = match Json_util.get_float row key with
  | Some t when Float.is_finite t -> Some t
  | None | Some _ -> None

let proof_of_row row =
  match Json_util.get_string_nonempty row "keeper_name",
        Json_util.get_string_nonempty row "trace_id",
        Json_util.get_string_nonempty row "execution_id", finite row "row_ts" with
  | Some _, Some trace_id, Some execution_id, Some recorded_at ->
    Some {execution_id; trace_id; recorded_at}
  | _ -> None

let display_limit = 32

let read_tools ~masc_root ~keeper_name ~source ~period ~verify =
  let store = Dated_jsonl.open_store (location masc_root) in
  match read_retained store with
  | Error _ -> {visible=[];unresolved=0;confirmed=0;incomplete=true}
  | Ok (rows,incomplete) ->
    let selected owner =
      Option.value ~default:[] (Scope.find_opt (source_name source,owner) rows) in
    let at row = match finite row "row_ts" with
      | Some _ as at -> at
      | None -> finite row "ts" in
    let in_period row = match period, at row with
      | Some (from,until), Some ts -> ts >= from && ts < until
      | None, _ | Some _, None -> true in
    let selected = List.filter in_period (selected (Some keeper_name) @ selected None) in
    let confirmed = match List.filter_map proof_of_row selected with
      | [] -> Fun.const false
      | requests -> verify requests in
    let open_rows = List.filter (fun row -> not (Option.exists confirmed (proof_of_row row))) selected in
    let newest a b = Option.compare Float.compare (at b) (at a) in
    let unresolved = List.length open_rows in
    { visible=List.take display_limit (List.stable_sort newest open_rows)
    ; unresolved; confirmed=List.length selected - unresolved; incomplete }

let reason gaps =
  if gaps.incomplete then Some "coverage_gap_store_unreadable"
  else match gaps.visible with
    | row :: _ -> Some (Option.value ~default:"coverage_gap" (Json_util.get_string_nonempty row "stale_reason"))
    | [] -> None

let summary gaps =
  `Assoc ["unresolved", `Int gaps.unresolved; "confirmed", `Int gaps.confirmed;
          "truncated", `Bool (List.length gaps.visible < gaps.unresolved);
          "incomplete", `Bool gaps.incomplete]

let recent_rows
  : (string * int, Yojson.Safe.t list) File_version_cache.Strict.Paths.t =
  File_version_cache.Strict.Paths.create ~max_entries:32 ()

type never = |

let read_recent ~masc_root ~n =
  if n <= 0 then []
  else
    let store = Dated_jsonl.open_store (location masc_root) in
    let kept : (Yojson.Safe.t list, never) result =
      File_version_cache.Strict.Paths.load
        recent_rows
        (Dated_jsonl.base_dir store, n)
        ~paths:(fun () -> Dated_jsonl.paths store)
        ~decode:(fun () -> Ok (Dated_jsonl.read_recent store n))
    in
    match kept with
    | Ok rows -> rows
    | Error (_ : never) -> .
