open Wire_models
open Wire_models_reader
module G = Model_settings_graphql_t
module Standing = Wire_runtime_standing

open Result.Syntax

let standing_states =
  [
    (Standing.Blocked_account, "BLOCKED_ACCOUNT");
    (Standing.Deferred, "DEFERRED");
    (Standing.Blocked, "BLOCKED");
    (Standing.Verified, "VERIFIED");
    (Standing.Unverified, "UNVERIFIED");
  ]

let standing_causes =
  [
    (Standing.Cause_rate, "RATE");
    (Standing.Cause_window, "WINDOW");
    (Standing.Cause_payment, "PAYMENT");
    (Standing.Cause_credential, "CREDENTIAL");
    (Standing.Cause_provider, "PROVIDER");
    (Standing.Cause_connection, "CONNECTION");
    (Standing.Cause_request, "REQUEST");
    (Standing.Cause_key_missing, "KEY_MISSING");
    (Standing.Cause_program_missing, "PROGRAM_MISSING");
  ]

let until_authors =
  [ (Standing.Until_by_provider, "PROVIDER"); (Standing.Until_by_masc, "MASC") ]

let standing path (s : G.standing) =
  let* state = closed standing_states (path ^ ".state") s.state in
  let* cause = optional (closed standing_causes (path ^ ".cause")) s.cause in
  let* until =
    optional
      (fun (u : G.standing_until) ->
        let* by = closed until_authors (path ^ ".until.by") u.by in
        Ok (u.at, by))
      s.until
  in
  Ok { Standing.state; cause; until }

let call path (c : G.call) : (call, string) result =
  let* standing = optional (standing (path ^ ".standing")) c.standing in
  Ok { account = c.account; runtime_id = c.runtime_id; enabled = c.enabled; standing }

let request_value path (r : G.request_value) =
  match Yojson.Safe.from_string r.value_json with
  | value -> Ok (r.key, value)
  | exception Yojson.Json_error message ->
      Error (Printf.sprintf "%s.valueJson: %s" path message)

let step path (s : G.step) =
  let* effort = optional (effort (path ^ ".effort")) s.effort in
  let* request = each (path ^ ".request") request_value s.request in
  let* calls = each (path ^ ".calls") call s.calls in
  Ok
    {
      spec =
        {
          service = s.service;
          model = s.model;
          effort;
          thinking = s.thinking;
          accounts = s.own_accounts;
          request;
        };
      window = s.window;
      calls;
      refusal = s.refusal;
    }

let position (p : G.position) : position =
  { step = p.step; account = p.account; runtime_id = p.runtime_id }

let order path (o : G.order) : (order, string) result =
  let* steps = each (path ^ ".steps") step o.steps in
  Ok
    {
      name = o.name;
      context_limit = o.context_limit;
      window = o.window;
      steps;
      answers_now = Option.map position o.answers_now;
      resumes_at = o.resumes_at;
      fusion_seats = o.fusion_seats;
      goes_on_to_spare = o.goes_on_to_spare;
      spare_unreached = o.spare_unreached;
    }

(* The union the wire spells as an enum and an optional number. *)
let usage_window path (u : G.usage) =
  let* kind =
    closed
      [
        (`Five_hour, "FIVE_HOUR");
        (`Seven_day, "SEVEN_DAY");
        (`Minutes, "MINUTES");
        (`Own Five_hour_extra, "FIVE_HOUR_EXTRA");
        (`Own Seven_day_extra, "SEVEN_DAY_EXTRA");
        (`Own Month, "MONTH");
        (`Own Whole_plan, "WHOLE_PLAN");
        (`Own Current, "CURRENT");
        (`Own Key_credit, "KEY_CREDIT");
        (`Own Key_spend, "KEY_SPEND");
        (`Own Session, "SESSION");
        (`Own Included_credit, "INCLUDED_CREDIT");
        (`Own Purchased_credit, "PURCHASED_CREDIT");
        (`Own Balance, "BALANCE");
        (`Own Extra_credit, "EXTRA_CREDIT");
        (`Own Free_requests, "FREE_REQUESTS");
        (`Own Tool_calls, "TOOL_CALLS");
        (`Other, "OTHER");
      ]
      (path ^ ".window") u.window
  in
  match kind, u.minutes with
  | `Five_hour, _ -> Ok Five_hour
  | `Seven_day, _ -> Ok Seven_day
  | `Own window, _ -> Ok window
  | `Other, _ -> Ok Other_window
  | `Minutes, Some minutes -> Ok (Minutes minutes)
  | `Minutes, None -> Error (path ^ ".minutes: missing for MINUTES")

let usage path (u : G.usage) : (usage, string) result =
  let* window = usage_window path u in
  Ok
    {
      window;
      label = u.label;
      used_fraction = u.used_fraction;
      remaining = u.remaining;
      currency = u.currency;
      resets_at = u.resets_at;
      observed_at = u.observed_at;
    }

let account path (a : G.account) : (account, string) result =
  let* billing = billing (path ^ ".billing") a.billing in
  let* standing = optional (standing (path ^ ".standing")) a.standing in
  let* usage = each (path ^ ".usage") usage a.usage in
  Ok
    {
      name = a.name;
      label = a.label;
      place = a.place;
      enabled = a.enabled;
      billing;
      login = a.login;
      login_command = a.login_command;
      same_login_as = a.same_login_as;
      scope_id = a.scope_id;
      standing;
      refused_at = a.account_fact_noted_at;
      usage;
      max_concurrent = a.max_concurrent;
      lists_models = a.lists_models;
    }

let service path (s : G.service) : (service, string) result =
  let* kind = closed [ (Client, "CLIENT"); (Api, "API") ] (path ^ ".kind") s.kind in
  let* start =
    closed [ (First, "FIRST"); (By_keeper, "BY_KEEPER") ] (path ^ ".start") s.start
  in
  let* accounts = each (path ^ ".accounts") account s.accounts in
  let* offers = each (path ^ ".offers") offer s.offers in
  let* unknown_model_efforts =
    optional (each (path ^ ".unknownModelEfforts") effort) s.unknown_model_efforts
  in
  Ok
    {
      name = s.name;
      label = s.label;
      kind;
      start;
      accounts;
      undecided = s.undecided;
      offers;
      unknown_model_efforts;
    }

let skip path (s : G.skip) : (skip, string) result =
  let* standing = standing (path ^ ".standing") s.standing in
  Ok { order = s.order; step = s.step; account = s.account; standing }

let keeper_position (p : G.keeper_position) : keeper_position =
  { order = p.order; step = p.step; account = p.account; runtime_id = p.runtime_id }

let keeper path (k : G.keeper) : (keeper, string) result =
  let* skipped = each (path ^ ".skipped") skip k.skipped in
  Ok
    {
      name = k.name;
      order = k.order;
      follows_default = k.follows_default;
      next = Option.map keeper_position k.next;
      next_after = List.map keeper_position k.next_after;
      resumes_at = k.resumes_at;
      skipped;
      last_answered =
        Option.map
          (fun (a : G.last_answer) : last_answer ->
            { runtime_id = a.runtime_id; model = a.model; effort = a.effort; at = a.at })
          k.last_answered;
    }

let file (s : G.model_settings) =
  match s.running, s.changed_revision, s.refusal with
  | true, None, None -> Ok Running
  | is_running, Some revision, None -> Ok (Unread { revision; is_running })
  | false, None, Some why -> Ok (Rejected why)
  | false, None, None -> Error "running: nothing runs, and nothing says why"
  | true, None, Some _ | (true | false), Some _, Some _ ->
      Error "refusal: only a file that nothing runs is refused"

let job_lacks =
  [
    (Output_limit, "OUTPUT_LIMIT");
    (Model, "MODEL");
    (Able_account, "ABLE_ACCOUNT");
    (Table, "TABLE");
  ]

let job path (j : G.job) : (job, string) result =
  let* steps = each (path ^ ".steps") step j.steps in
  let* lacks = optional (closed job_lacks (path ^ ".lacks")) j.lacks in
  Ok
    {
      name = j.name;
      description = j.description;
      required = j.required;
      enabled = j.enabled;
      max_output_tokens = j.max_output_tokens;
      steps =
        (match j.follows_default, steps with
         | true, _ -> Followed steps
         | false, [] -> No_steps
         | false, _ :: _ -> Own steps);
      lacks;
      answers_now = Option.map position j.answers_now;
      resumes_at = j.resumes_at;
    }

let pick path (p : G.pick) : (pick, string) result =
  let* effort = optional (effort (path ^ ".effort")) p.effort in
  Ok { model = p.model; effort; account = p.account }

let media path (m : G.media_seat) : (media, string) result =
  let* seat =
    closed
      [ (Reads_images, "READS_IMAGES"); (Makes_images, "MAKES_IMAGES") ]
      (path ^ ".seat") m.seat
  in
  let* step = optional (step (path ^ ".step")) m.step in
  let* picked = optional (pick (path ^ ".picked")) m.picked in
  Ok { seat; step; answers_now = Option.map position m.answers_now; picked }

let settings (s : G.model_settings) =
  let* file = file s in
  let* orders = each "orders" order s.orders in
  let* services = each "services" service s.services in
  let* keepers = each "keepers" keeper s.keepers in
  let* jobs = each "jobs" job s.jobs in
  let* media = each "media" media s.media in
  Ok
    {
      revision = s.revision;
      file;
      context_cap = s.context_cap;
      default_order = s.default_order;
      spare_order = s.spare_order;
      orders;
      services;
      keepers;
      jobs;
      media;
    }

let path = Model_settings_graphql_query.get_path

let decode json =
  let* data = Planning_graphql_normalize.extract_data json in
  match Model_settings_graphql_j.query_root_of_string (Yojson.Safe.to_string data) with
  | (root : G.query_root) -> settings root.model_settings
  | exception Atdgen_runtime.Oj_run.Error message ->
      Error ("modelSettings: " ^ message)
  | exception Yojson.Json_error message -> Error ("modelSettings: " ^ message)
