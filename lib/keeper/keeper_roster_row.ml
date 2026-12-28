type path_rest =
  | Path_serving of { runtime_id : string }
  | Path_resting of {
      runtime_id : string;
      release_at : Finite_float.t option;
      release_basis : Keeper_walk_rest.release_basis;
    }
  | Path_missing of Keeper_meta_contract.missing_runtime_route

let path_rest_of_walk = function
  | Keeper_walk_rest.Walk_head_serving { runtime_id } -> Path_serving { runtime_id }
  | Keeper_walk_rest.Walk_waits_until { release_at; release_basis; resting_runtime_id } ->
    Path_resting
      { runtime_id = resting_runtime_id
      ; release_at = Finite_float.of_float release_at
      ; release_basis
      }

type turn_pulse = {
  known_since : Finite_float.t;
  slots : Keeper_turn_pulse.slot list;
}

let turn_pulse_of_pulse (pulse : Keeper_turn_pulse.pulse) =
  Option.map
    (fun known_since -> { known_since; slots = pulse.slots })
    (Finite_float.of_float pulse.known_since)

type short = {
  name : Keeper_id.Keeper_name.t;
  status : string;
  phase : string;
  health : string;
  paused : bool;
  path_rest : path_rest;
}

type last_failure = {
  cause : string;
  at_unix : Finite_float.t option;
}

type failure_streak = {
  count : int;
  since : Finite_float.t option;
}

type runtime_blocker = {
  headline : string;
  summary : string;
  signature : string option;
}

type ready = {
  runtime_class : string;
  name : Keeper_id.Keeper_name.t;
  meta : Keeper_meta_contract.keeper_meta;
  runtime_id : string option;
  group : string option;
  status : string;
  phase : string;
  health : string;
  next_action : string option;
  last_failure : last_failure option;
  runtime_blocker : runtime_blocker option;
  attention : Keeper_status_bridge_blocker.attention;
  runtime_lane : Keeper_execution_receipt.runtime_lane_observation option;
  path_rest : path_rest;
  actions : Keeper_execution_receipt.operator_actions;
  failing_since : Finite_float.t option;
  turn_failure_streak : failure_streak option;
  recent_turns : turn_pulse option;
  keepalive_running : bool;
  context : Keeper_context_observation_projection.reading;
}

type unreadable_cause =
  | Meta_unreadable of string
  | Stored_name_differs of string
  | Trace_changed
  | Cause_withheld

(* A decoded snapshot has placeholders for TOML fields. Do not retain
   those placeholders in an error row, even when its identity is readable. *)
type persisted = {
  stored_name : string;
  stored_trace_id : Keeper_id.Trace_id.t;
  stored_created_at : string;
  stored_updated_at : string;
  declared_sandbox : Keeper_types_profile.sandbox_profile option;
  declared_activation : Keeper_activation_mode.t option;
}

let persisted_of_snapshot ?declaration (meta : Keeper_meta_contract.keeper_meta) =
  let declared_sandbox, declared_activation =
    match declaration with
    | None -> None, None
    | Some (profile : Keeper_types_profile.keeper_profile_defaults) ->
      profile.sandbox_profile, profile.activation_mode
  in
  { stored_name = meta.name
  ; stored_trace_id = meta.runtime.trace_id
  ; stored_created_at = meta.created_at
  ; stored_updated_at = meta.updated_at
  ; declared_sandbox
  ; declared_activation
  }

let persisted_sandbox_profile meta =
  Option.map Keeper_types_profile_sandbox.sandbox_profile_to_string meta.declared_sandbox

let persisted_activation_mode meta =
  Option.map Keeper_activation_mode.to_string meta.declared_activation

type unreadable = {
  runtime_class : string;
  name : Keeper_id.Keeper_name.t;
  keepalive_running : bool;
  cause : unreadable_cause;
  group : Keeper_declared_roster.group;
  persisted : persisted option;
}

type row =
  | Ready of ready
  | Declared of Keeper_declared_roster.t
  | Unreadable of unreadable

type short_row =
  | Short_ready of short
  | Short_unreadable of unreadable

type short_body = {
  names : Keeper_id.Keeper_name.t list;
  short_rows : short_row list;
}

type named_body = {
  name : Keeper_id.Keeper_name.t;
  listed : Keeper_id.Keeper_name.t list;
  rows : row list;
}

type detailed_scope =
  | Detailed_named of Keeper_id.Keeper_name.t
  | Detailed_listed of Keeper_roster_page.window option

type detailed_body = {
  scope : detailed_scope;
  listed_rows : row list;
}

type 'body page = {
  body : 'body;
  total : int;
  limit : int;
  truncated : bool;
}

let unreadable_terminal_reason = "effective_meta_read_failed"
let unreadable_severity = "error"
let unreadable_next_action = "fix_keeper_toml_or_keeper_instructions"

(* JSON quoting, so an empty name reads as [""] and a control character as
   its escape. *)
let quoted name = Yojson.Safe.to_string (`String name)

let unreadable_message (unreadable : unreadable) =
  match unreadable.cause with
  | Meta_unreadable detail -> detail
  | Stored_name_differs stored ->
    Printf.sprintf "stored meta names %s, listed as %s" (quoted stored)
      (quoted (Keeper_id.Keeper_name.to_string unreadable.name))
  | Trace_changed -> Keeper_status_bridge.trace_changed_reason
  | Cause_withheld -> "the settings of this Keeper could not be read"

let row_name = function
  | Ready (ready : ready) -> ready.name
  | Declared (declared : Keeper_declared_roster.t) -> declared.name
  | Unreadable (unreadable : unreadable) -> unreadable.name

(* What the rest of a row says is status, and every reader gets it: [cause] of
   [last_failure], [next_action], both dispositions and the reasons of a
   context reading are labels of closed types; [status], [phase] and [health]
   are their display words; [path_rest], [recent_turns] and the streak are
   runtime ids, counts and times; [group] is a name a person gave. [meta] is
   never written whole: {!brief_meta_to_json} takes its name, ids, times and
   sandbox profile, and the row [paused] and [activation_mode]. *)
let ready_without_words (ready : ready) =
  let headline_alone (blocker : runtime_blocker) =
    { blocker with summary = blocker.headline; signature = None }
  in
  { ready with
    runtime_blocker = Option.map headline_alone ready.runtime_blocker
  ; attention = Keeper_status_bridge_blocker.attention_without_words ready.attention
  ; (* Each candidate of the lane carries what its provider answered. *)
    runtime_lane = None
  }

(* A reader's or a decoder's own message quotes the file, and so does a stored
   name. That the trace changed quotes nothing. *)
let unreadable_without_words (unreadable : unreadable) =
  match unreadable.cause with
  | Meta_unreadable (_ : string) | Stored_name_differs (_ : string) | Cause_withheld ->
    { unreadable with cause = Cause_withheld }
  | Trace_changed -> unreadable

let may_read ~reads name = reads (Keeper_id.Keeper_name.to_string name)

(* [None] when this reader gets the row as it is. A declaration is read from a
   settings file, but carries only its name, its group and closed
   requirements. *)
let row_without_words ~reads = function
  | Declared (_ : Keeper_declared_roster.t) -> None
  | Ready (ready : ready) ->
    if may_read ~reads ready.name then None else Some (Ready (ready_without_words ready))
  | Unreadable (unreadable : unreadable) ->
    if may_read ~reads unreadable.name
    then None
    else Some (Unreadable (unreadable_without_words unreadable))

let row_for_reader ~reads row = Option.value ~default:row (row_without_words ~reads row)

(* A short row that reads is status alone. *)
let short_row_for_reader ~reads row =
  match row with
  | Short_ready (_ : short) -> row
  | Short_unreadable (unreadable : unreadable) ->
    if may_read ~reads unreadable.name
    then row
    else Short_unreadable (unreadable_without_words unreadable)

let short_page_for_reader ~reads (page : short_body page) =
  let short_rows = List.map (short_row_for_reader ~reads) page.body.short_rows in
  { page with body = { page.body with short_rows } }

let named_page_for_reader ~reads (page : named_body page) =
  let rows = List.map (row_for_reader ~reads) page.body.rows in
  { page with body = { page.body with rows } }

let brief_meta_to_json ~name ~trace_id ~created_at ~updated_at ~sandbox_profile =
  `Assoc
    [ "name", `String name
    ; "trace_id", `String (Keeper_id.Trace_id.to_string trace_id)
    ; "created_at", `String created_at
    ; "updated_at", `String updated_at
      (* The sandbox the keeper is declared to run in. On the roster because
         that is where an operator compares keepers: reading it one keeper at
         a time means opening a detail pane per row, and the question is
         almost always about the fleet rather than about one of them. *)
    ; "sandbox_profile", Json_encode.string_opt sandbox_profile
    ]

(* [release_at] is when the walk releases. It can differ from a time a
   provider stated: a later path the walk promotes can release first, and a
   path holding a rate limit and a quota window releases at the later of the
   two. [release_basis] is who set that time on the path that owns it. *)
let float_opt_json = function
  | Some (value : Finite_float.t) -> `Float (value :> float)
  | None -> `Null

let path_rest_to_json = function
  | Path_serving { runtime_id } ->
    `Assoc
      [ "status", `String Keeper_walk_rest.walk_rest_serving_wire
      ; "runtime_id", `String runtime_id
      ]
  | Path_resting { runtime_id; release_at; release_basis } ->
    (* Native clients read [release_at] as an optional field: an unknown
       release time is left out, not written as null. *)
    let release =
      match release_at with
      | Some (at : Finite_float.t) -> [ "release_at", `Float (at :> float) ]
      | None -> []
    in
    `Assoc
      ([ "status", `String Keeper_walk_rest.walk_rest_resting_wire
       ; "runtime_id", `String runtime_id
       ]
       @ release
       @ [ "release_basis", `String (Keeper_walk_rest.release_basis_to_wire release_basis) ])
  | Path_missing missing ->
    let status =
      match missing with
      | Keeper_meta_contract.Runtime_unassigned -> "unassigned"
      | Keeper_meta_contract.Runtime_not_loaded -> "not_loaded"
    in
    (* Native clients require [runtime_id] to be a string, so a missing path
       writes it empty. *)
    `Assoc [ "status", `String status; "runtime_id", `String "" ]

let walk_rest_to_json walk = path_rest_to_json (path_rest_of_walk walk)

let short_to_json (short : short) =
  `Assoc
    [ "name", `String (Keeper_id.Keeper_name.to_string short.name)
    ; "status", `String short.status
    ; "phase", `String short.phase
    ; "health", `String short.health
    ; "paused", `Bool short.paused
    ; "runtime_path_rest", path_rest_to_json short.path_rest
    ]

let ready_fields (ready : ready) =
  let meta = ready.meta in
  let wire (kind, reason) =
    ( `String (Keeper_execution_receipt.operator_disposition_kind_to_string kind)
    , `String (Keeper_execution_receipt.operator_disposition_reason_to_string reason) )
  in
  let operator_disposition, operator_disposition_reason =
    Option.fold ~none:(`Null, `Null) ~some:wire ready.actions.effective
  in
  let receipt_disposition =
    match ready.actions.recorded with
    | None -> `Null
    | Some pair ->
      let kind, reason = wire pair in
      `Assoc [ "kind", kind; "reason", reason ]
  in
  [ "runtime_class", `String ready.runtime_class
  ; "name", `String (Keeper_id.Keeper_name.to_string ready.name)
  ; "group", Json_encode.string_opt ready.group
  ; ( "meta"
    , brief_meta_to_json ~name:meta.name ~trace_id:meta.runtime.trace_id
        ~created_at:meta.created_at ~updated_at:meta.updated_at
        ~sandbox_profile:(Some (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile)) )
  ; "status", `String ready.status
  ; "phase", `String ready.phase
  ; "health", `String ready.health
  ; "paused", `Bool meta.paused
  ; "next_action", Json_encode.string_opt ready.next_action
  ; ( "last_failure"
    , match ready.last_failure with
      | Some { cause; at_unix } ->
        `Assoc [ "cause", `String cause; "at_unix", float_opt_json at_unix ]
      | None -> `Null )
  ; ( "runtime_blocker_summary"
    , Json_encode.string_opt
        (Option.map (fun (blocker : runtime_blocker) -> blocker.summary) ready.runtime_blocker) )
  ; ( "runtime_blocker_signature"
    , Json_encode.string_opt
        (Option.bind ready.runtime_blocker (fun (blocker : runtime_blocker) -> blocker.signature)) )
  ; "attention", Keeper_status_bridge_blocker.attention_to_yojson ready.attention
  ; ( "runtime_lane_observation"
    , match ready.runtime_lane with
      | Some observation ->
        Keeper_execution_receipt.runtime_lane_observation_to_yojson observation
      | None -> `Null )
  ; "runtime_path_rest", path_rest_to_json ready.path_rest
  ; "operator_disposition", operator_disposition
  ; "operator_disposition_reason", operator_disposition_reason
  ; "receipt_disposition", receipt_disposition
  ; "failing_since", float_opt_json ready.failing_since
  ; ( "turn_failure_streak"
    , match ready.turn_failure_streak with
      | Some { count; since } ->
        `Assoc [ "count", `Int count; "since", float_opt_json since ]
      | None -> `Null )
  ; ( "recent_turns"
    , match ready.recent_turns with
      | Some { known_since; slots } ->
        Keeper_turn_pulse.pulse_to_json ~known_since:(known_since :> float) slots
      | None -> `Null )
  ; "keepalive_running", `Bool ready.keepalive_running
  ; "activation_mode", Keeper_activation_mode.to_yojson meta.activation_mode
  ; "runtime_id", Json_encode.string_opt ready.runtime_id
  ; "created_at", `String meta.created_at
  ; "updated_at", `String meta.updated_at
  ]
  @ Keeper_context_observation_projection.fields_of_reading ready.context

(* The row an unreadable metadata file publishes carries the error status of
   a tool error envelope ({!Tool_args.error_assoc}). *)
let unreadable_fields (unreadable : unreadable) =
  let persisted_fields =
    match unreadable.persisted with
    | Some meta ->
      [ ( "meta"
        , brief_meta_to_json ~name:meta.stored_name ~trace_id:meta.stored_trace_id
            ~created_at:meta.stored_created_at ~updated_at:meta.stored_updated_at
            ~sandbox_profile:(persisted_sandbox_profile meta) )
      ; "created_at", `String meta.stored_created_at
      ; "updated_at", `String meta.stored_updated_at
      ; "activation_mode", Json_encode.string_opt (persisted_activation_mode meta)
      ]
    | None -> [ "meta", `Null; "created_at", `Null; "updated_at", `Null ]
  in
  [ "status", `String "error"
  ; "runtime_class", `String unreadable.runtime_class
  ; "name", `String (Keeper_id.Keeper_name.to_string unreadable.name)
  ; "keepalive_running", `Bool unreadable.keepalive_running
  ; ( "effective_meta_error"
    , `Assoc
        [ "keeper", `String (Keeper_id.Keeper_name.to_string unreadable.name)
        ; "message", `String (unreadable_message unreadable)
        ; "terminal_reason", `String unreadable_terminal_reason
        ; "severity", `String unreadable_severity
        ; "operator_action_required", `Bool true
        ; "next_action", `String unreadable_next_action
        ] )
  ]
  @ Keeper_declared_roster.group_fields unreadable.group
  @ persisted_fields

let row_fields = function
  | Ready ready -> ready_fields ready
  | Declared declared -> Keeper_declared_roster.fields declared
  | Unreadable unreadable -> unreadable_fields unreadable

let row_to_json row = `Assoc (row_fields row)

let short_row_to_json = function
  | Short_ready short -> short_to_json short
  | Short_unreadable unreadable -> `Assoc (unreadable_fields unreadable)

(* A whole row leads with the Keeper's portrait; a short roster row carries
   none, so a short answer never reads equipment. *)
let with_portrait ~portrait row =
  `Assoc
    (("portrait"
     , Keeper_portrait_equipment.reading_to_json
         (portrait (Keeper_id.Keeper_name.to_string (row_name row))))
     :: row_fields row)

(* [scope] is the window fields of a listed page, or the name of a named one. *)
let page_json ?(scope = []) ~cache_bypassed page body =
  let fields =
    body
    @ [ "total", `Int page.total; "limit", `Int page.limit; "truncated", `Bool page.truncated ]
    @ scope
  in
  `Assoc (if cache_bypassed then ("projection_cache_bypassed", `Bool true) :: fields else fields)

let names_json names =
  `List (List.map (fun name -> `String (Keeper_id.Keeper_name.to_string name)) names)

let short_page_to_json ~cache_bypassed (page : short_body page) =
  page_json ~cache_bypassed page
    [ "count", `Int (List.length page.body.names)
    ; "keepers", names_json page.body.names
    ; "items", `List (List.map short_row_to_json page.body.short_rows)
    ]

let name_field name = [ "name", `String (Keeper_id.Keeper_name.to_string name) ]

let named_page_to_json ~portrait ~cache_bypassed (page : named_body page) =
  page_json ~scope:(name_field page.body.name) ~cache_bypassed page
    [ "count", `Int (List.length page.body.listed)
    ; "keepers", names_json page.body.listed
    ; "items", `List (List.map (with_portrait ~portrait) page.body.rows)
    ]

(* A detailed page is cached, and writing its rows costs more than the rest
   of a cache hit (a full turn pulse is 48 slots per row). The rows are
   written once, beside the page they come from; a response only puts the
   portrait in front of each, and writes again the rows its reader does not
   get whole. *)
type detailed = {
  page : detailed_body page;
  written : (row * (string * Yojson.Safe.t) list) list;
}

let detailed page =
  { page; written = List.map (fun row -> row, row_fields row) page.body.listed_rows }

let page_of_detailed detailed = detailed.page

let detailed_for_reader ~reads { page; written } =
  let written =
    List.map
      (fun (row, fields) ->
         match row_without_words ~reads row with
         | None -> row, fields
         | Some cut -> cut, row_fields cut)
      written
  in
  { page = { page with body = { page.body with listed_rows = List.map fst written } }; written }

let detailed_page_to_json ~portrait ~cache_bypassed { page; written } =
  let scope =
    match page.body.scope with
    | Detailed_named name -> name_field name
    | Detailed_listed window -> Option.fold ~none:[] ~some:Keeper_roster_page.window_fields window
  in
  page_json ~scope ~cache_bypassed page
    [ "count", `Int (List.length written)
    ; ( "keepers"
      , `List
          (List.map
             (fun (row, fields) ->
                `Assoc
                  (( "portrait"
                   , Keeper_portrait_equipment.reading_to_json
                       (portrait (Keeper_id.Keeper_name.to_string (row_name row))) )
                   :: fields))
             written) )
    ]
