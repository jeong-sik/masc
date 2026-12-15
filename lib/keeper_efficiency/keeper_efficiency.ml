(** See [.mli]. *)

type keeper_month = {
  keeper : string;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_read_tokens : int option;
  cache_creation_tokens : int option;
  cache_paired_read_tokens : int;
  cache_paired_input_tokens : int;
  cache_hit_pct : float option;
  cost_usd : float;
  cost_complete : bool;
  calls : int;
  failed : int;
  deferred : int;
  tool_ms : float;
}

type fleet = {
  turns_total : int;
  calls_per_turn : float;
  tool_s_per_turn : float;
  output_tokens_per_turn : float;
  input_tokens_per_turn : float;
  cost_usd_per_turn : float;
  cost_complete : bool;
  cache_hit_pct : float option;
}

type month_view = {
  month : string;
  generated_at : float;
  days_covered : int;
  keepers : keeper_month list;
  fleet : fleet;
}

let cache_schema = "masc.keeper-efficiency-cache/v6"
let view_schema = "masc.keeper-efficiency/v1"
let cache_dirname = "keeper-efficiency"

let valid_month month =
  match String.split_on_char '-' month with
  | [ year; mon ] ->
    let digits s = String.for_all (fun c -> c >= '0' && c <= '9') s in
    let two_digits s = String.length s = 2 && digits s in
    let four_digits s = String.length s = 4 && digits s in
    if not (four_digits year && two_digits mon) then false
    else
      let n = int_of_string mon in
      n >= 1 && n <= 12
  | _ -> false
;;

let month_of_unix_time time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1)
;;

let days_in_month month =
  let year = int_of_string (String.sub month 0 4) in
  let mon = int_of_string (String.sub month 5 2) in
  let leap = (year mod 4 = 0 && year mod 100 <> 0) || year mod 400 = 0 in
  match mon with
  | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> 31
  | 4 | 6 | 9 | 11 -> 30
  | 2 -> if leap then 29 else 28
  | _ -> 0
  (* [valid_month] rejected other months before the caller got here. *)
;;

let day_string month day = Printf.sprintf "%s-%02d" month day

(* ------------------------------------------------------------------ *)
(* Wire classification for tool-call rows.

   [record_kind] mirrors {!Keeper_tool_call_log.record_kind}'s wire strings.
   This module reads the ledger without depending on the whole [masc]
   library, so the three strings live here and a test pins them against
   {!Keeper_tool_call_log.record_kind_of_string}. *)

module Tool_row_kind = struct
  type t =
    | Tool_call
    | Composition_run
    | Lifecycle_event

  let of_string = function
    | "tool_call" -> Some Tool_call
    | "composition_run" -> Some Composition_run
    | "lifecycle_event" -> Some Lifecycle_event
    | _ -> None
end

(* ------------------------------------------------------------------ *)
(* Gateway-reported spend *)

(* What a gateway said its requests spent, per Keeper and billing label. The
   label is the gateway's own text, so this module groups by it and never
   decides which labels ought to report an allowance: [requests] counts the
   per-request rows that carry any gateway spend, and
   [requests_with_allowance] the ones among them that carry an allowance. *)
module Gateway_spend = struct
  type row =
    { keeper : string
    ; billing_source : string option
    ; requests : int
    ; requests_with_allowance : int
    ; allowance_usd : float
    }

  type window =
    { first_day : string
    ; last_day : string
    ; days_with_rows : int
    ; rows : row list
    }
end

(* ------------------------------------------------------------------ *)
(* Day accumulation *)

type day_acc = {
  keepers : (string, keeper_month) Hashtbl.t;
  turn_ids : (string * int, unit) Hashtbl.t;
  gateway : (string * string option, Gateway_spend.row) Hashtbl.t;
}

let empty_day_acc () =
  { keepers = Hashtbl.create 16
  ; turn_ids = Hashtbl.create 16
  ; gateway = Hashtbl.create 4
  }

let zero_keeper name =
  { keeper = name
  ; turns = 0
  ; input_tokens = 0
  ; output_tokens = 0
  ; cache_read_tokens = None
  ; cache_creation_tokens = None
  ; cache_paired_read_tokens = 0
  ; cache_paired_input_tokens = 0
  ; cache_hit_pct = None
  ; cost_usd = 0.0
  ; cost_complete = true
  ; calls = 0
  ; failed = 0
  ; deferred = 0
  ; tool_ms = 0.0
  }

let update_keeper acc name f =
  let current =
    match Hashtbl.find_opt acc.keepers name with
    | Some row -> row
    | None -> zero_keeper name
  in
  Hashtbl.replace acc.keepers name (f current)
;;

(* ---- cost-ledger rows ---- *)

let non_negative_int n = if n < 0 then 0 else n

let saturating_add_int a b =
  let a = non_negative_int a in
  let b = non_negative_int b in
  if a > max_int - b then max_int else a + b
;;

let non_negative_finite_float v =
  if Float.is_nan v || not (Float.is_finite v) || v < 0.0 then 0.0
  else v
;;

let saturating_add_float a b =
  let sum = non_negative_finite_float a +. non_negative_finite_float b in
  if Float.is_nan sum || sum < 0.0 then 0.0
  else if not (Float.is_finite sum) then Float.max_float
  else sum
;;

let add_opt_int a b =
  match a, b with
  | None, None -> None
  | Some x, None | None, Some x -> Some (non_negative_int x)
  | Some x, Some y -> Some (saturating_add_int x y)
;;

let compute_cache_hit_pct ~paired_read_tokens ~paired_input_tokens =
  if paired_input_tokens <= 0
  then None
  else (
    let pct =
      100.0
      *. float_of_int (non_negative_int paired_read_tokens)
      /. float_of_int paired_input_tokens
    in
    if Float.is_nan pct || not (Float.is_finite pct) then None
    else Some (Float.min 100.0 (Float.max 0.0 pct)))
;;

let raw_non_neg_int_opt json name =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`Int value) when value >= 0 -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

type cost_reporting =
  | Cost_complete
  | Cost_incomplete

let cost_reporting_of_json json =
  let field name =
    match json with
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> None
  in
  match field "cost_usd_source" with
  | Some (`String "computed") -> Cost_complete
  | Some _ | None ->
    (match field "cost_status_reason" with
     | Some (`String ( "agent_core_reported_cost" | "no_billable_tokens" )) ->
       Cost_complete
     | Some _ -> Cost_incomplete
     | None ->
       (match field "cost_usd" with
        | Some (`Float amount) when amount <> 0.0 -> Cost_complete
        | Some (`Int amount) when amount <> 0 -> Cost_complete
        | Some _ | None -> Cost_incomplete))
;;

(* A per-request row's gateway spend joins the day's total for its Keeper and
   billing label. A damaged value skips the row, as a malformed row is skipped
   everywhere in this fold. *)
let fold_gateway_spend acc agent json =
  match Gateway_spend_fields.of_json json with
  | Error _ -> acc
  | Ok None -> acc
  | Ok (Some reported) ->
    let open Gateway_spend in
    let billing_source = reported.Gateway_spend_fields.billing_source in
    let key = (agent, billing_source) in
    let current =
      match Hashtbl.find_opt acc.gateway key with
      | Some row -> row
      | None ->
        { keeper = agent
        ; billing_source
        ; requests = 0
        ; requests_with_allowance = 0
        ; allowance_usd = 0.0
        }
    in
    let with_allowance, allowance =
      match reported.Gateway_spend_fields.allowance_usd with
      | Some amount -> 1, amount
      | None -> 0, 0.0
    in
    Hashtbl.replace acc.gateway key
      { current with
        requests = saturating_add_int current.requests 1
      ; requests_with_allowance =
          saturating_add_int current.requests_with_allowance with_allowance
      ; allowance_usd = saturating_add_float current.allowance_usd allowance
      };
    acc
;;

let fold_cost_row acc json =
  match Cost_ledger.of_json json with
  | Error _ -> acc  (* malformed rows are skipped, as ledger reads skip them *)
  | Ok row ->
    let agent = row.Cost_ledger.agent in
    let mark_turn id acc =
      let key = (agent, id.Cost_ledger.keeper_turn_id) in
      if Hashtbl.mem acc.turn_ids key then acc
      else begin
        Hashtbl.add acc.turn_ids key ();
        update_keeper acc agent (fun k ->
            { k with turns = saturating_add_int k.turns 1 });
        acc
      end
    in
    let acc =
      match Cost_ledger.inference_key row with
      | Some (Cost_ledger.Turn_inference id) -> mark_turn id acc
      | Some (Cost_ledger.Attempt_inference { turn = id; attempt = _ }) -> mark_turn id acc
      | None -> acc
    in
    match row.Cost_ledger.usage_projection with
    | Cost_ledger.Raw_observation Runtime_usage_scope.Per_request ->
      fold_gateway_spend acc agent json
    | Cost_ledger.Raw_observation
        ( Runtime_usage_scope.Turn_total
        | Runtime_usage_scope.Conversation_cumulative
        | Runtime_usage_scope.Usage_scope_unavailable ) -> acc
    | Cost_ledger.Resolved_delta
    | Cost_ledger.Resolved_attempt_delta _ ->
      (match row.Cost_ledger.usage with
       | Cost_ledger.Usage_missing ->
         (match cost_reporting_of_json json with
          | Cost_complete -> acc
          | Cost_incomplete ->
            update_keeper acc agent (fun k -> { k with cost_complete = false });
            acc)
       | Cost_ledger.Usage_reported reported ->
         let input_tokens = non_negative_int reported.input_tokens in
         let output_tokens = non_negative_int reported.output_tokens in
         let cost_usd = non_negative_finite_float reported.cost_usd in
         let row_cost_complete =
           match cost_reporting_of_json json with
           | Cost_complete -> true
           | Cost_incomplete -> false
         in
         let row_cache_read = raw_non_neg_int_opt json "cache_read_tokens" in
         let row_cache_creation = raw_non_neg_int_opt json "cache_creation_tokens" in
         let row_paired_read, row_paired_input =
           match row_cache_read with
           | Some read when input_tokens > 0 && read <= input_tokens -> read, input_tokens
           | Some _ | None -> 0, 0
         in
         update_keeper acc agent (fun k ->
             let cache_read_tokens = add_opt_int k.cache_read_tokens row_cache_read in
             let cache_creation_tokens =
               add_opt_int k.cache_creation_tokens row_cache_creation
             in
             let cache_paired_read_tokens =
               saturating_add_int k.cache_paired_read_tokens row_paired_read
             in
             let cache_paired_input_tokens =
               saturating_add_int k.cache_paired_input_tokens row_paired_input
             in
             { k with
               input_tokens = saturating_add_int k.input_tokens input_tokens
             ; output_tokens = saturating_add_int k.output_tokens output_tokens
             ; cache_read_tokens
             ; cache_creation_tokens
             ; cache_paired_read_tokens
             ; cache_paired_input_tokens
             ; cache_hit_pct =
                 compute_cache_hit_pct
                   ~paired_read_tokens:cache_paired_read_tokens
                   ~paired_input_tokens:cache_paired_input_tokens
             ; cost_usd = saturating_add_float k.cost_usd cost_usd
             ; cost_complete = k.cost_complete && row_cost_complete
             });
         acc)
;;

(* ---- tool-call rows ---- *)

let assoc_fields (json : Yojson.Safe.t) : (string * Yojson.Safe.t) list option =
  match json with `Assoc fields -> Some fields | _ -> None
;;

let string_member fields name =
  match List.assoc_opt name fields with Some (`String value) -> Some value | _ -> None
;;

let int_member fields name =
  match List.assoc_opt name fields with Some (`Int value) -> Some value | _ -> None
;;

let non_neg_int_member fields name =
  match int_member fields name with
  | Some value when value >= 0 -> Some value
  | _ -> None
;;

let bool_member fields name =
  match List.assoc_opt name fields with
  | Some (`Bool value) -> Some value
  | Some _ | None -> None
;;

let float_member fields name =
  match List.assoc_opt name fields with
  | Some (`Float value) -> Some value
  | Some (`Int value) -> Some (float_of_int value)
  | _ -> None
;;

let non_neg_finite_float_member fields name =
  match float_member fields name with
  | Some value
    when not (Float.is_nan value)
         && Float.is_finite value
         && value >= 0.0 ->
    Some value
  | _ -> None
;;

let fold_tool_row (acc : day_acc) (json : Yojson.Safe.t) : day_acc =
  match assoc_fields json with
  | None -> acc
  | Some fields ->
    let kind_ok =
      match string_member fields "record_kind" with
      | Some kind ->
        (match Tool_row_kind.of_string kind with
         | Some Tool_row_kind.Tool_call -> true
         | Some (Tool_row_kind.Composition_run | Tool_row_kind.Lifecycle_event) -> false
         | None -> false)
      | None -> false
    in
    if not kind_ok then acc
    else
      let name =
        match (string_member fields "keeper", string_member fields "agent_name") with
        | Some keeper, _ -> Some keeper
        | None, Some agent -> Some agent
        | None, None -> None
      in
      match name with
      | None -> acc
      | Some keeper ->
        let duration =
          match float_member fields "duration_ms" with
          | Some ms -> non_negative_finite_float ms
          | None -> 0.0
        in
        update_keeper acc keeper (fun k ->
            let k =
              { k with
                calls = saturating_add_int k.calls 1
              ; tool_ms = saturating_add_float k.tool_ms duration
              }
            in
            match string_member fields "disposition" with
            | Some disposition ->
              (match Tool_result.unit_disposition_of_string disposition with
               | Ok (Tool_result.Completed ()) -> k
               | Ok (Tool_result.Deferred ()) ->
                 { k with deferred = saturating_add_int k.deferred 1 }
               | Ok (Tool_result.Failed ()) ->
                 { k with failed = saturating_add_int k.failed 1 }
               | Error _ -> k)
            | None -> k);
        acc
;;

(* A day file that shrank below its cached boundary was re-read from zero,
   a previously cached day file that was confirmed removed ([ENOENT]) is
   absent from [returned], or an enumerated day file lacks a cursor while the
   cached section already holds state for that ledger (rotation or partial
   cursor loss). In any of these cases this day's cached accumulator is
   stale and the caller folds the day again from an empty accumulator.
   Storage inspection failures on a missing path propagate as [Error] so an
   unreadable ledger never rebuilds and overwrites cached totals. *)
let check_shrank ~label ~has_cached_state ~passed ~returned =
  let untracked_file_with_cached_state =
    (has_cached_state || passed <> [])
    && List.exists
         (fun (path, _boundary) -> not (List.mem_assoc path passed))
         returned
  in
  let rec loop shrank_any = function
    | [] -> Ok (shrank_any || untracked_file_with_cached_state)
    | (path, prior) :: rest ->
      (match List.assoc_opt path returned with
       | Some boundary -> loop (shrank_any || boundary < prior) rest
       | None ->
         (match Unix.lstat path with
          | stats when stats.Unix.st_kind <> Unix.S_REG ->
            Error (Printf.sprintf "%snot a regular file: %s" label path)
          | _stats -> loop true rest
          | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
            loop true rest
          | exception Unix.Unix_error (err, op, arg) ->
            Error
              (Printf.sprintf "%s%s(%s): %s" label op arg
                 (Unix.error_message err))))
  in
  loop false passed
;;

(* ------------------------------------------------------------------ *)
(* Per-day cache sections *)

type day_section = {
  day : int;
  mutable costs_cursors : (string * int) list;
  mutable tool_cursors : (string * int) list;
  mutable turn_ids : (string * int) list;
  mutable keepers : keeper_month list;
  mutable gateway : Gateway_spend.row list;
}

let empty_section day =
  { day; costs_cursors = []; tool_cursors = []; turn_ids = []; keepers = []; gateway = [] }

let rec all_some acc = function
  | [] -> Some (List.rev acc)
  | Some v :: rest -> all_some (v :: acc) rest
  | None :: _ -> None
;;

let cursor_pair_of_json = function
  | `Assoc fields ->
    (match (string_member fields "path", non_neg_int_member fields "boundary") with
     | Some path, Some boundary when path <> "" -> Some (path, boundary)
     | _ -> None)
  | _ -> None
;;

let cursors_of_json fields name =
  match List.assoc_opt name fields with
  | Some (`List pairs) ->
    (match all_some [] (List.map cursor_pair_of_json pairs) with
     | Some decoded ->
       let seen = Hashtbl.create (List.length decoded) in
       let unique =
         List.for_all
           (fun (path, _boundary) ->
              if Hashtbl.mem seen path then false
              else (
                Hashtbl.add seen path ();
                true))
           decoded
       in
       if unique then Some decoded else None
     | None -> None)
  | _ -> None
;;

let turn_id_of_json = function
  | `Assoc fields ->
    (match (string_member fields "agent", int_member fields "turn") with
     | Some agent, Some turn when agent <> "" -> Some (agent, turn)
     | _ -> None)
  | _ -> None
;;

let turn_ids_of_json fields =
  match List.assoc_opt "turn_ids" fields with
  | Some (`List ids) -> all_some [] (List.map turn_id_of_json ids)
  | _ -> None
;;

let nullable_non_neg_int_member fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Some None
  | Some (`Int value) when value >= 0 -> Some (Some value)
  | Some _ -> None
;;

let keeper_of_json = function
  | `Assoc fields ->
    (match
       ( string_member fields "keeper"
       , non_neg_int_member fields "turns"
       , non_neg_int_member fields "input_tokens"
       , non_neg_int_member fields "output_tokens"
       , nullable_non_neg_int_member fields "cache_read_tokens"
       , nullable_non_neg_int_member fields "cache_creation_tokens"
       , (match List.assoc_opt "cache_paired_read_tokens" fields with
          | None -> Some 0
          | Some (`Int v) when v >= 0 -> Some v
          | Some _ -> None)
       , (match List.assoc_opt "cache_paired_input_tokens" fields with
          | None -> Some 0
          | Some (`Int v) when v >= 0 -> Some v
          | Some _ -> None)
       , non_neg_finite_float_member fields "cost_usd"
       , bool_member fields "cost_complete"
       , non_neg_int_member fields "calls"
       , non_neg_int_member fields "failed"
       , non_neg_int_member fields "deferred"
       , non_neg_finite_float_member fields "tool_ms" )
     with
     | ( Some keeper
       , Some turns
       , Some input_tokens
       , Some output_tokens
       , Some cache_read_tokens
       , Some cache_creation_tokens
       , Some cache_paired_read_tokens
       , Some cache_paired_input_tokens
       , Some cost_usd
       , Some cost_complete
       , Some calls
       , Some failed
       , Some deferred
       , Some tool_ms )
       when keeper <> "" && cache_paired_read_tokens <= cache_paired_input_tokens ->
       Some
         { keeper
         ; turns
         ; input_tokens
         ; output_tokens
         ; cache_read_tokens
         ; cache_creation_tokens
         ; cache_paired_read_tokens
         ; cache_paired_input_tokens
         ; cache_hit_pct =
             compute_cache_hit_pct
               ~paired_read_tokens:cache_paired_read_tokens
               ~paired_input_tokens:cache_paired_input_tokens
         ; cost_usd
         ; cost_complete
         ; calls
         ; failed
         ; deferred
         ; tool_ms
         }
     | _ -> None)
  | _ -> None
;;

let has_positive_cursor cursors =
  List.exists (fun (_path, boundary) -> boundary > 0) cursors
;;

let keeper_has_cost_state (k : keeper_month) =
  k.turns > 0
  || k.input_tokens > 0
  || k.output_tokens > 0
  || Option.is_some k.cache_read_tokens
  || Option.is_some k.cache_creation_tokens
  || k.cache_paired_read_tokens > 0
  || k.cache_paired_input_tokens > 0
  || k.cost_usd > 0.0
  || not k.cost_complete
  || (k.calls = 0 && k.failed = 0 && k.deferred = 0 && k.tool_ms = 0.0)
;;

let keeper_has_tool_state (k : keeper_month) =
  k.calls > 0 || k.failed > 0 || k.deferred > 0 || k.tool_ms > 0.0
;;

let turn_ids_consistent_with_keepers ~turn_ids ~(keepers : keeper_month list) =
  let seen_keepers = Hashtbl.create (List.length keepers) in
  let keepers_unique =
    List.for_all
      (fun (k : keeper_month) ->
         if Hashtbl.mem seen_keepers k.keeper then false
         else (
           Hashtbl.add seen_keepers k.keeper ();
           true))
      keepers
  in
  if not keepers_unique then false
  else
    let seen_turns = Hashtbl.create (List.length turn_ids) in
    let counts_by_agent = Hashtbl.create (List.length keepers) in
    let turns_valid =
      List.for_all
        (fun ((agent, _turn) as key) ->
           if not (Hashtbl.mem seen_keepers agent) || Hashtbl.mem seen_turns key
           then false
           else (
             Hashtbl.add seen_turns key ();
             let prev =
               Option.value ~default:0 (Hashtbl.find_opt counts_by_agent agent)
             in
             Hashtbl.replace counts_by_agent agent (saturating_add_int prev 1);
             true))
        turn_ids
    in
    turns_valid
    && List.for_all
         (fun (k : keeper_month) ->
            let expected =
              Option.value ~default:0 (Hashtbl.find_opt counts_by_agent k.keeper)
            in
            Int.equal k.turns expected)
         keepers
;;

let gateway_row_of_json = function
  | `Assoc fields ->
    (match
       ( string_member fields "keeper"
       , (match List.assoc_opt "billing_source" fields with
          | Some `Null -> Some None
          | Some (`String label) when label <> "" -> Some (Some label)
          | Some _ | None -> None)
       , non_neg_int_member fields "requests"
       , non_neg_int_member fields "requests_with_allowance"
       , non_neg_finite_float_member fields "allowance_usd" )
     with
     | ( Some keeper
       , Some billing_source
       , Some requests
       , Some requests_with_allowance
       , Some allowance_usd )
       when keeper <> "" && requests_with_allowance <= requests ->
       Some
         { Gateway_spend.keeper
         ; billing_source
         ; requests
         ; requests_with_allowance
         ; allowance_usd
         }
     | _ -> None)
  | _ -> None
;;

(* A section names each (Keeper, billing label) once; a repeat is a damaged
   cache, which is recomputed from the ledger. *)
let gateway_rows_of_json fields =
  match List.assoc_opt "gateway" fields with
  | Some (`List rows) ->
    (match all_some [] (List.map gateway_row_of_json rows) with
     | Some parsed ->
       let seen = Hashtbl.create 8 in
       let unique =
         List.for_all
           (fun (row : Gateway_spend.row) ->
              let key = (row.keeper, row.billing_source) in
              if Hashtbl.mem seen key then false
              else (
                Hashtbl.add seen key ();
                true))
           parsed
       in
       if unique then Some parsed else None
     | None -> None)
  | Some _ | None -> None
;;

let section_of_json day json =
  match json with
  | `Assoc fields ->
    let day_ok =
      match int_member fields "day" with
      | Some d -> Int.equal d day
      | None -> true
    in
    if not day_ok then None
    else
      (match
         ( cursors_of_json fields "costs_cursors"
         , cursors_of_json fields "tool_cursors"
         , turn_ids_of_json fields
         , List.assoc_opt "keepers" fields
         , gateway_rows_of_json fields )
       with
       | ( Some costs_cursors
         , Some tool_cursors
         , Some turn_ids
         , Some (`List rows)
         , Some gateway ) ->
         (match all_some [] (List.map keeper_of_json rows) with
          | Some keepers ->
            let has_cost_state =
              turn_ids <> [] || List.exists keeper_has_cost_state keepers || gateway <> []
            in
            let has_tool_state = List.exists keeper_has_tool_state keepers in
            if not (turn_ids_consistent_with_keepers ~turn_ids ~keepers)
               || (has_cost_state && not (has_positive_cursor costs_cursors))
               || (has_tool_state && not (has_positive_cursor tool_cursors))
            then None
            else
              Some
                { day
                ; costs_cursors
                ; tool_cursors
                ; turn_ids
                ; keepers
                ; gateway
                }
          | None -> None)
       | _ -> None)
  | _ -> None
;;

let cursors_to_json name pairs =
  ( name
  , `List
      (List.map
         (fun (path, boundary) -> `Assoc [ ("path", `String path); ("boundary", `Int boundary) ])
         pairs) )
;;

let int_opt_to_json = function
  | Some v -> `Int v
  | None -> `Null
;;

let float_opt_to_json = function
  | Some v -> `Float v
  | None -> `Null
;;

let gateway_row_to_json (row : Gateway_spend.row) =
  let open Gateway_spend in
  `Assoc
    [ ("keeper", `String row.keeper)
    ; ( "billing_source"
      , (match row.billing_source with
         | Some label -> `String label
         | None -> `Null) )
    ; ("requests", `Int row.requests)
    ; ("requests_with_allowance", `Int row.requests_with_allowance)
    ; ("allowance_usd", `Float row.allowance_usd)
    ]
;;

let section_to_json section =
  `Assoc
    [ ("day", `Int section.day)
    ; cursors_to_json "costs_cursors" section.costs_cursors
    ; cursors_to_json "tool_cursors" section.tool_cursors
    ; ( "turn_ids"
      , `List
          (List.map
             (fun (agent, turn) -> `Assoc [ ("agent", `String agent); ("turn", `Int turn) ])
             section.turn_ids) )
    ; ( "keepers"
      , `List
          (List.map
             (fun k ->
                `Assoc
                  [ ("keeper", `String k.keeper)
                  ; ("turns", `Int k.turns)
                  ; ("input_tokens", `Int k.input_tokens)
                  ; ("output_tokens", `Int k.output_tokens)
                  ; ("cache_read_tokens", int_opt_to_json k.cache_read_tokens)
                  ; ("cache_creation_tokens", int_opt_to_json k.cache_creation_tokens)
                  ; ("cache_paired_read_tokens", `Int k.cache_paired_read_tokens)
                  ; ("cache_paired_input_tokens", `Int k.cache_paired_input_tokens)
                  ; ("cost_usd", `Float k.cost_usd)
                  ; ("cost_complete", `Bool k.cost_complete)
                  ; ("calls", `Int k.calls)
                  ; ("failed", `Int k.failed)
                  ; ("deferred", `Int k.deferred)
                  ; ("tool_ms", `Float k.tool_ms)
                  ])
             section.keepers) )
    ; ("gateway", `List (List.map gateway_row_to_json section.gateway))
    ]
;;

type month_cache = { sections : day_section list }

let day_entry_of_json = function
  | `Assoc fields ->
    (match (int_member fields "day", List.assoc_opt "section" fields) with
     | Some day, Some section_json when day >= 1 && day <= 31 ->
       section_of_json day section_json
     | _ -> None)
  | _ -> None
;;

let cache_of_json ~month json =
  match json with
  | `Assoc fields ->
    (match
       ( List.assoc_opt "schema" fields
       , List.assoc_opt "month" fields
       , List.assoc_opt "days" fields )
     with
     | Some (`String schema), Some (`String m), Some (`List days)
       when String.equal schema cache_schema && String.equal m month ->
       (match all_some [] (List.map day_entry_of_json days) with
        | Some sections ->
          let seen_days = Hashtbl.create (List.length sections) in
          let unique_days =
            List.for_all
              (fun (s : day_section) ->
                 if Hashtbl.mem seen_days s.day then false
                 else (
                   Hashtbl.add seen_days s.day ();
                   true))
              sections
          in
          if unique_days then Some { sections } else None
        | None -> None)
     | _ -> None)
  | _ -> None
;;

let cache_to_json ~month cache =
  `Assoc
    [ ("schema", `String cache_schema)
    ; ("month", `String month)
    ; ( "days"
      , `List
          (List.map
             (fun section ->
                `Assoc [ ("day", `Int section.day); ("section", section_to_json section) ])
             cache.sections) )
    ]
;;

let cache_path ~masc_root ~month =
  if valid_month month then
    Ok (Filename.concat masc_root (Filename.concat cache_dirname (month ^ ".json")))
  else Error ("invalid month: " ^ month)
;;

(* The cache is a rebuildable projection when missing or malformed, while an
   unreadable cache file surfaces a storage error so the caller does not
   silently discard or overwrite an existing cache on I/O failure. *)
let read_cache_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok None
  | exception Unix.Unix_error (err, op, arg) ->
    Error
      (Printf.sprintf "efficiency cache: %s(%s): %s" op arg
         (Unix.error_message err))
  | stats when stats.Unix.st_kind <> Unix.S_REG ->
    Error ("efficiency cache: not a regular file: " ^ path)
  | _stats ->
    (try
       let ic = open_in_bin path in
       Fun.protect
         ~finally:(fun () -> close_in_noerr ic)
         (fun () ->
            try Ok (Some (really_input_string ic (in_channel_length ic))) with
            | End_of_file -> Ok None)
     with
     | Sys_error detail -> Error ("efficiency cache: " ^ detail)
     | Unix.Unix_error (err, op, arg) ->
       Error
         (Printf.sprintf "efficiency cache: %s(%s): %s" op arg
            (Unix.error_message err)))
;;

let load_cache ~masc_root ~month =
  match cache_path ~masc_root ~month with
  | Error detail -> Error detail
  | Ok path ->
    (match read_cache_file path with
     | Error detail -> Error detail
     | Ok None -> Ok { sections = [] }
     | Ok (Some content) ->
       (match Yojson.Safe.from_string content with
        | exception _ -> Ok { sections = [] }
        | json ->
          (match cache_of_json ~month json with
           | Some cache -> Ok cache
           | None -> Ok { sections = [] })))
;;

let save_cache ~masc_root ~month cache =
  match cache_path ~masc_root ~month with
  | Error _ -> ()  (* read_month validated the month before folding *)
  | Ok path ->
    (try
       Fs_compat.mkdir_p (Filename.dirname path);
       let json = Yojson.Safe.to_string (cache_to_json ~month cache) in
       match Fs_compat.save_file_atomic path json with
       | Ok () | Error _ -> ()
     with
     | Sys_error _ | Unix.Unix_error _ ->
       (* A failed cache write only costs a later re-read of bytes this call
          already folded; the ledgers are the authority. *)
       ())
;;

(* ------------------------------------------------------------------ *)
(* Month fold *)

let fold_day_store ?tracked_files ~label ~store ~day ~cursors ~fold_row acc =
  match Dated_jsonl.range_day_file_paths_result store ~since:day ~until:day with
  | Error err -> Error (label ^ Dated_jsonl.read_error_to_string err)
  | Ok paths ->
    let rec loop acc next_cursors = function
      | [] -> Ok (acc, List.rev next_cursors)
      | path :: rest ->
        (match Unix.lstat path with
         | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
           loop acc next_cursors rest
         | exception Unix.Unix_error (err, op, arg) ->
           Error
             (Printf.sprintf "%s%s(%s): %s" label op arg
                (Unix.error_message err))
         | stats when stats.Unix.st_kind <> Unix.S_REG ->
           Error (Printf.sprintf "%snot a regular file: %s" label path)
         | stats ->
           Option.iter
             (fun tbl ->
               Hashtbl.replace tbl path (File_version_cache.Strict.version_of_stats stats))
             tracked_files;
           let from =
             match List.assoc_opt path cursors with Some n -> n | None -> 0
           in
           (match
              Fs_compat.fold_appended_lines ~path ~from ~init:acc
                ~f:(fun acc line ->
                  match Yojson.Safe.from_string line with
                  | json -> fold_row acc json
                  | exception Yojson.Json_error _ -> acc)
            with
            | acc, boundary -> loop acc ((path, boundary) :: next_cursors) rest
            | exception Sys_error detail -> Error (label ^ detail)
            | exception Unix.Unix_error (err, op, arg) ->
              Error
                (Printf.sprintf "%s%s(%s): %s" label op arg
                   (Unix.error_message err))))
    in
    loop acc [] paths
;;

let compare_gateway_row (a : Gateway_spend.row) (b : Gateway_spend.row) =
  match String.compare a.keeper b.keeper with
  | 0 -> Option.compare String.compare a.billing_source b.billing_source
  | order -> order
;;

let compute_month ?tracked_files ~costs_store ~tool_store ~month ~cache () =
  let open Result.Syntax in
  let sections = List.init (days_in_month month) (fun i -> empty_section (i + 1)) in
  let equal_cursor (path, boundary) (other_path, other_boundary) =
    String.equal path other_path && Int.equal boundary other_boundary in
  let rec loop ~changed = function
    | [] -> Ok ({ sections }, changed)
    | (section : day_section) :: rest ->
      let day = day_string month section.day in
      let cached =
        List.find_opt (fun (s : day_section) -> Int.equal s.day section.day) cache.sections
      in
      let costs_cursors =
        Option.map (fun (s : day_section) -> s.costs_cursors) cached |> Option.value ~default:[]
      in
      let tool_cursors =
        Option.map (fun (s : day_section) -> s.tool_cursors) cached |> Option.value ~default:[]
      in
      let has_cached_cost_state =
        match cached with
        | None -> false
        | Some s ->
          s.turn_ids <> [] || List.exists keeper_has_cost_state s.keepers || s.gateway <> []
      in
      let has_cached_tool_state =
        match cached with
        | None -> false
        | Some s -> List.exists keeper_has_tool_state s.keepers
      in
      let acc =
        let acc = empty_day_acc () in
        List.iter
          (fun (agent, turn) -> Hashtbl.add acc.turn_ids (agent, turn) ())
          (Option.map (fun (s : day_section) -> s.turn_ids) cached
           |> Option.value ~default:[]);
        List.iter
          (fun k -> Hashtbl.replace acc.keepers k.keeper k)
          (Option.map (fun (s : day_section) -> s.keepers) cached
           |> Option.value ~default:[]);
        List.iter
          (fun (row : Gateway_spend.row) ->
             Hashtbl.replace acc.gateway (row.keeper, row.billing_source) row)
          (Option.map (fun (s : day_section) -> s.gateway) cached
           |> Option.value ~default:[]);
        acc
      in
      let* acc, returned_costs =
        fold_day_store ?tracked_files ~label:"costs store: " ~store:costs_store ~day
          ~cursors:costs_cursors ~fold_row:fold_cost_row acc
      in
      let* acc, returned_tools =
        fold_day_store ?tracked_files ~label:"tool_calls store: " ~store:tool_store ~day
          ~cursors:tool_cursors ~fold_row:fold_tool_row acc
      in
      let* costs_shrank =
        check_shrank ~label:"costs store: "
          ~has_cached_state:has_cached_cost_state ~passed:costs_cursors
          ~returned:returned_costs
      in
      let* tools_shrank =
        check_shrank ~label:"tool_calls store: "
          ~has_cached_state:has_cached_tool_state ~passed:tool_cursors
          ~returned:returned_tools
      in
      let* acc, returned_costs, returned_tools =
        if costs_shrank || tools_shrank then
          let fresh = empty_day_acc () in
          let* fresh, returned_costs =
            fold_day_store ?tracked_files ~label:"costs store: " ~store:costs_store ~day
              ~cursors:[] ~fold_row:fold_cost_row fresh
          in
          let* fresh, returned_tools =
            fold_day_store ?tracked_files ~label:"tool_calls store: " ~store:tool_store ~day
              ~cursors:[] ~fold_row:fold_tool_row fresh
          in
          Ok (fresh, returned_costs, returned_tools)
        else Ok (acc, returned_costs, returned_tools)
      in
      section.costs_cursors <- returned_costs;
      section.tool_cursors <- returned_tools;
      section.turn_ids <- Hashtbl.fold (fun key () list -> key :: list) acc.turn_ids [];
      section.keepers <-
        Hashtbl.fold (fun _ k list -> k :: list) acc.keepers []
        |> List.sort (fun a b -> String.compare a.keeper b.keeper);
      section.gateway <-
        Hashtbl.fold (fun _ row list -> row :: list) acc.gateway []
        |> List.sort compare_gateway_row;
      let changed =
        changed || Option.is_none cached || costs_shrank || tools_shrank
        || not (List.equal equal_cursor costs_cursors returned_costs)
        || not (List.equal equal_cursor tool_cursors returned_tools) in
      loop ~changed rest
  in
  loop ~changed:(List.length cache.sections <> List.length sections) sections
;;

(* ------------------------------------------------------------------ *)
(* Month view *)

let add_keeper_months (a : keeper_month) (b : keeper_month) : keeper_month =
  let cache_read_tokens = add_opt_int a.cache_read_tokens b.cache_read_tokens in
  let cache_creation_tokens =
    add_opt_int a.cache_creation_tokens b.cache_creation_tokens
  in
  let cache_paired_read_tokens =
    saturating_add_int a.cache_paired_read_tokens b.cache_paired_read_tokens
  in
  let cache_paired_input_tokens =
    saturating_add_int a.cache_paired_input_tokens b.cache_paired_input_tokens
  in
  { keeper = b.keeper
  ; turns = saturating_add_int a.turns b.turns
  ; input_tokens = saturating_add_int a.input_tokens b.input_tokens
  ; output_tokens = saturating_add_int a.output_tokens b.output_tokens
  ; cache_read_tokens
  ; cache_creation_tokens
  ; cache_paired_read_tokens
  ; cache_paired_input_tokens
  ; cache_hit_pct =
      compute_cache_hit_pct
        ~paired_read_tokens:cache_paired_read_tokens
        ~paired_input_tokens:cache_paired_input_tokens
  ; cost_usd = saturating_add_float a.cost_usd b.cost_usd
  ; cost_complete = a.cost_complete && b.cost_complete
  ; calls = saturating_add_int a.calls b.calls
  ; failed = saturating_add_int a.failed b.failed
  ; deferred = saturating_add_int a.deferred b.deferred
  ; tool_ms = saturating_add_float a.tool_ms b.tool_ms
  }

let fleet_of keepers =
  let totals =
    List.fold_left add_keeper_months (zero_keeper "") keepers
  in
  let turns = totals.turns in
  let per_turn total =
    if turns <= 0 then 0.0
    else
      let q = non_negative_finite_float total /. float_of_int turns in
      if Float.is_nan q || q < 0.0 then 0.0
      else if not (Float.is_finite q) then Float.max_float
      else q
  in
  { turns_total = turns
  ; calls_per_turn = per_turn (float_of_int totals.calls)
  ; tool_s_per_turn = per_turn (totals.tool_ms /. 1000.0)
  ; output_tokens_per_turn = per_turn (float_of_int totals.output_tokens)
  ; input_tokens_per_turn = per_turn (float_of_int totals.input_tokens)
  ; cost_usd_per_turn = per_turn totals.cost_usd
  ; cost_complete = totals.cost_complete
  ; cache_hit_pct =
      compute_cache_hit_pct
        ~paired_read_tokens:totals.cache_paired_read_tokens
        ~paired_input_tokens:totals.cache_paired_input_tokens
  }
;;

module Keeper_map = Map.Make (String)
module String_set = Set.Make (String)

let month_view_of_cache ~month ~generated_at (cache : month_cache) =
  let days_covered, merged =
    List.fold_left
      (fun (covered, merged) (section : day_section) ->
         if section.keepers = [] && section.turn_ids = [] then covered, merged
         else
           let merged =
             List.fold_left
               (fun acc k ->
                  match Keeper_map.find_opt k.keeper acc with
                  | Some prev -> Keeper_map.add k.keeper (add_keeper_months prev k) acc
                  | None -> Keeper_map.add k.keeper k acc)
               merged
               section.keepers
           in
           covered + 1, merged)
      (0, Keeper_map.empty)
      cache.sections
  in
  let keepers = Keeper_map.bindings merged |> List.map snd in
  { month; generated_at; days_covered; keepers; fleet = fleet_of keepers }
;;

(* The days of a month that carry gateway spend, as ["YYYY-MM-DD"]. *)
let gateway_days_of_cache ~month (cache : month_cache) =
  List.filter_map
    (fun (section : day_section) ->
       match section.gateway with
       | [] -> None
       | rows -> Some (day_string month section.day, rows))
    cache.sections
;;

let iso8601_of_unix_utc time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
    (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1)
    tm.Unix.tm_mday
    tm.Unix.tm_hour
    tm.Unix.tm_min
    tm.Unix.tm_sec
;;

type window_kind =
  | Month_mtd
  | Month_complete
[@@deriving enumerate]

let window_kind_to_string = function
  | Month_mtd -> "month_mtd"
  | Month_complete -> "month_complete"
;;

let window_bounds ~month ~generated_at =
  let start_iso = Printf.sprintf "%s-01T00:00:00Z" month in
  if String.equal month (month_of_unix_time generated_at)
  then Month_mtd, start_iso, iso8601_of_unix_utc generated_at
  else
    Month_complete, start_iso, Printf.sprintf "%s-%02dT23:59:59Z" month (days_in_month month)
;;

let window_kind_of_view (view : month_view) =
  let kind, _start, _end =
    window_bounds ~month:view.month ~generated_at:view.generated_at
  in
  kind
;;

let month_view_to_json ?registered_keepers ?(active_only = false) (view : month_view) =
  let registered_set_opt = Option.map String_set.of_list registered_keepers in
  let is_registered name =
    match registered_set_opt with
    | None -> None
    | Some set -> Some (String_set.mem name set)
  in
  let keepers, fleet =
    match active_only, registered_set_opt with
    | true, Some set ->
      let filtered =
        List.filter (fun (k : keeper_month) -> String_set.mem k.keeper set) view.keepers
      in
      filtered, fleet_of filtered
    | false, _ | true, None -> view.keepers, view.fleet
  in
  let window_kind, window_start, window_end =
    window_bounds ~month:view.month ~generated_at:view.generated_at
  in
  let keeper_json (k : keeper_month) =
    let registered_json =
      match is_registered k.keeper with
      | Some b -> `Bool b
      | None -> `Null
    in
    `Assoc
      [ ("keeper", `String k.keeper)
      ; ("registered", registered_json)
      ; ("turns", `Int k.turns)
      ; ("input_tokens", `Int k.input_tokens)
      ; ("output_tokens", `Int k.output_tokens)
      ; ("cache_read_tokens", int_opt_to_json k.cache_read_tokens)
      ; ("cache_paired_read_tokens", `Int k.cache_paired_read_tokens)
      ; ("cache_paired_input_tokens", `Int k.cache_paired_input_tokens)
      ; ("cache_creation_tokens", int_opt_to_json k.cache_creation_tokens)
      ; ("cache_hit_pct", float_opt_to_json k.cache_hit_pct)
      ; ("cost_usd", `Float k.cost_usd)
      ; ("cost_complete", `Bool k.cost_complete)
      ; ("calls", `Int k.calls)
      ; ("failed", `Int k.failed)
      ; ("deferred", `Int k.deferred)
      ; ("tool_ms", `Float k.tool_ms)
      ]
  in
  `Assoc
    [ ("schema", `String view_schema)
    ; ("month", `String view.month)
    ; ("window_kind", `String (window_kind_to_string window_kind))
    ; ("window_start", `String window_start)
    ; ("window_end", `String window_end)
    ; ("active_only", `Bool active_only)
    ; ("generated_at", `Float view.generated_at)
    ; ("days_covered", `Int view.days_covered)
    ; ( "fleet"
      , `Assoc
          [ ("turns_total", `Int fleet.turns_total)
          ; ("calls_per_turn", `Float fleet.calls_per_turn)
          ; ("tool_s_per_turn", `Float fleet.tool_s_per_turn)
          ; ("output_tokens_per_turn", `Float fleet.output_tokens_per_turn)
          ; ("input_tokens_per_turn", `Float fleet.input_tokens_per_turn)
          ; ("cost_usd_per_turn", `Float fleet.cost_usd_per_turn)
          ; ("cost_complete", `Bool fleet.cost_complete)
          ; ("cache_hit_pct", float_opt_to_json fleet.cache_hit_pct)
          ] )
    ; ("keepers", `List (List.map keeper_json keepers))
    ]
;;

(* One aggregation runs at a time, whatever the month. It suspends while it
   holds this lock: called from an Eio fiber, the cache write runs as a
   system-thread job ([Fs_compat.save_file_atomic]), and once an Eio
   filesystem is installed [Fs_compat] also asks Eio about each day file and
   makes the cache directory through it. The dashboard route runs
   [read_month] as a job of a pool worker, where several jobs are fibers of
   one domain, so the next read has to wait as a fiber. An OS mutex is locked
   again by the thread that already holds it, which [Stdlib.Mutex] refuses
   with [Sys_error] (#52360). *)
let compute_mutex = Cross_context_mutex.create ()

let open_tool_store ~masc_root =
  let location =
    Dated_jsonl.Store.at
      (Dated_jsonl.Store.root_of_masc_dir masc_root)
      Dated_jsonl.Store.Root.Tool_calls
  in
  try Ok (Dated_jsonl.open_store location) with
  | Sys_error detail -> Error ("tool_calls store: " ^ detail)
;;

type dir_version =
  | Dir_absent
  | Dir_present of File_version_cache.Strict.version

type cached_month = {
  cache_file_path : string;
  cache_file_version : File_version_cache.Strict.version option;
  tracked_dirs : (string * dir_version) list;
  tracked_files : (string * File_version_cache.Strict.version) list;
  days_covered : int;
  keepers : keeper_month list;
  fleet : fleet;
  gateway_days : (string * Gateway_spend.row list) list;
}

let memory_cache_max_entries = 8
let memory_cache : (string * string, cached_month) Hashtbl.t = Hashtbl.create 4

let inspect_tracked_dir path =
  match Unix.lstat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Some Dir_absent
  | exception Unix.Unix_error _ -> None
  | { Unix.st_kind = Unix.S_DIR; _ } as stats ->
    Some (Dir_present (File_version_cache.Strict.version_of_stats stats))
  | { Unix.st_kind = Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } -> None
;;

let same_dir_version left right =
  match left, right with
  | Dir_absent, Dir_absent -> true
  | Dir_present a, Dir_present b -> File_version_cache.Strict.same_version a b
  | Dir_absent, Dir_present _ | Dir_present _, Dir_absent -> false
;;

let inspect_cache_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Some None
  | exception Unix.Unix_error _ -> None
  | { Unix.st_kind = Unix.S_REG; _ } as stats ->
    Some (Some (File_version_cache.Strict.version_of_stats stats))
  | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } -> None
;;

let inspect_month_dirs ~masc_root ~month =
  let costs_root = Filename.concat masc_root "costs" in
  let tool_root = Filename.concat masc_root "tool_calls" in
  let paths =
    [ costs_root
    ; Filename.concat costs_root month
    ; tool_root
    ; Filename.concat tool_root month
    ]
  in
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | path :: rest ->
      (match inspect_tracked_dir path with
       | Some v -> loop ((path, v) :: acc) rest
       | None -> None)
  in
  loop [] paths
;;

let tracked_dirs_match tracked_dirs =
  List.for_all
    (fun (path, expected) ->
       match inspect_tracked_dir path with
       | Some current -> same_dir_version expected current
       | None -> false)
    tracked_dirs
;;

let tracked_files_match tracked_files =
  List.for_all
    (fun (path, expected) ->
       match File_version_cache.Strict.lstat_regular path with
       | Some current -> File_version_cache.Strict.same_version expected current
       | None -> false)
    tracked_files
;;

let cached_month_valid (entry : cached_month) =
  (match inspect_cache_file entry.cache_file_path with
   | Some current ->
     Option.equal File_version_cache.Strict.same_version entry.cache_file_version current
   | None -> false)
  && tracked_dirs_match entry.tracked_dirs
  && tracked_files_match entry.tracked_files
;;

let read_month_with_gateway ~masc_root ~month =
  if not (valid_month month) then Error ("invalid month: " ^ month)
  else begin
    Cross_context_mutex.with_lock compute_mutex
      (fun () ->
         let key = masc_root, month in
         match Hashtbl.find_opt memory_cache key with
         | Some entry when cached_month_valid entry ->
           Ok
             ( { month
               ; generated_at = Unix.time ()
               ; days_covered = entry.days_covered
               ; keepers = entry.keepers
               ; fleet = entry.fleet
               }
             , entry.gateway_days )
         | Some _ | None ->
           Hashtbl.remove memory_cache key;
           let dirs_before = inspect_month_dirs ~masc_root ~month in
           let open_store label open_ =
             try Ok (open_ ()) with
             | Sys_error detail -> Error (label ^ detail)
             | Unix.Unix_error (err, op, arg) ->
               Error
                 (Printf.sprintf "%s%s(%s): %s" label op arg
                    (Unix.error_message err))
           in
           match
             ( open_store "costs store: " (fun () -> Cost_ledger.store_of_masc_root masc_root)
             , open_tool_store ~masc_root )
           with
           | Error detail, (Ok _ | Error _) | Ok _, Error detail -> Error detail
           | Ok costs_store, Ok tool_store ->
             let open Result.Syntax in
             let* cache_file_path = cache_path ~masc_root ~month in
             let cache_before = inspect_cache_file cache_file_path in
             let* cache = load_cache ~masc_root ~month in
             let tracked_files_tbl : (string, File_version_cache.Strict.version) Hashtbl.t =
               Hashtbl.create 32
             in
             let* computed, changed =
               compute_month ~tracked_files:tracked_files_tbl
                 ~costs_store ~tool_store ~month ~cache ()
             in
             if changed then save_cache ~masc_root ~month computed;
             let view = month_view_of_cache ~month ~generated_at:(Unix.time ()) computed in
             let gateway_days = gateway_days_of_cache ~month computed in
             let tracked_files =
               Hashtbl.fold (fun path v acc -> (path, v) :: acc) tracked_files_tbl []
             in
             let cache_after = inspect_cache_file cache_file_path in
             let cache_version_ok =
               match changed, cache_before, cache_after with
               | true, (Some _ | None), Some v -> Some v
               | false, Some before, Some after
                 when Option.equal File_version_cache.Strict.same_version before after ->
                 Some after
               | true, (Some _ | None), None
               | false, (Some _ | None), (Some _ | None) -> None
             in
             (match dirs_before, cache_version_ok with
              | Some tracked_dirs, Some cache_file_version
                when tracked_dirs_match tracked_dirs
                     && tracked_files_match tracked_files ->
                if not (Hashtbl.mem memory_cache key)
                   && Hashtbl.length memory_cache >= memory_cache_max_entries
                then Hashtbl.clear memory_cache;
                Hashtbl.replace memory_cache key
                  { cache_file_path
                  ; cache_file_version
                  ; tracked_dirs
                  ; tracked_files
                  ; days_covered = view.days_covered
                  ; keepers = view.keepers
                  ; fleet = view.fleet
                  ; gateway_days
                  }
              | Some _, (Some _ | None) | None, (Some _ | None) -> ());
             Ok (view, gateway_days))
  end
;;

let read_month ~masc_root ~month =
  Result.map fst (read_month_with_gateway ~masc_root ~month)
;;

(* ------------------------------------------------------------------ *)
(* Gateway spend over the last [days] UTC days *)

let seconds_per_day = 86_400.0

let utc_day_of_unix_time time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02d"
    (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1)
    tm.Unix.tm_mday
;;

(* Adds up the day entries that fall inside the window. The days are summed
   oldest first so the float total does not depend on the order the months
   were read in. *)
let gateway_window_of_days ~first_day ~last_day ~days gateway_days =
  let in_window = Hashtbl.create (List.length days) in
  List.iter (fun day -> Hashtbl.replace in_window day ()) days;
  let selected =
    List.filter (fun (day, _rows) -> Hashtbl.mem in_window day) gateway_days
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  let totals : (string * string option, Gateway_spend.row) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (_day, rows) ->
       List.iter
         (fun (row : Gateway_spend.row) ->
            let key = (row.keeper, row.billing_source) in
            let merged =
              match Hashtbl.find_opt totals key with
              | None -> row
              | Some total ->
                { total with
                  Gateway_spend.requests = saturating_add_int total.requests row.requests
                ; requests_with_allowance =
                    saturating_add_int
                      total.requests_with_allowance
                      row.requests_with_allowance
                ; allowance_usd = saturating_add_float total.allowance_usd row.allowance_usd
                }
            in
            Hashtbl.replace totals key merged)
         rows)
    selected;
  { Gateway_spend.first_day
  ; last_day
  ; days_with_rows = List.length selected
  ; rows =
      Hashtbl.fold (fun _ row list -> row :: list) totals []
      |> List.sort compare_gateway_row
  }
;;

let read_gateway_spend_window ~masc_root ~now ~days =
  if days < 1 then Error (Printf.sprintf "invalid days: %d" days)
  else if not (Float.is_finite now) then Error "invalid now: not a finite time"
  else begin
    let day_at ~back =
      utc_day_of_unix_time (now -. (float_of_int back *. seconds_per_day))
    in
    (* A time far outside the calendar makes [Unix.gmtime] raise. *)
    match List.init days (fun back -> day_at ~back) with
    | exception Unix.Unix_error (err, _, _) ->
      Error ("invalid now: " ^ Unix.error_message err)
    | window_days ->
      let months =
        List.sort_uniq String.compare (List.map (fun day -> String.sub day 0 7) window_days)
      in
      let rec read_months collected = function
        | [] -> Ok collected
        | month :: rest ->
          (match read_month_with_gateway ~masc_root ~month with
           | Ok (_view, gateway_days) -> read_months (gateway_days @ collected) rest
           | Error detail -> Error detail)
      in
      (match read_months [] months with
       | Ok gateway_days ->
         Ok
           (gateway_window_of_days
              ~first_day:(day_at ~back:(days - 1))
              ~last_day:(day_at ~back:0)
              ~days:window_days
              gateway_days)
       | Error detail -> Error detail)
  end
;;
