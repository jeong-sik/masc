open Masc_tui_protocol
open Wire_models
module Standing = Wire_runtime_standing

let now = 1_797_912_600.0
let minute = 60.0
let hour = 60.0 *. minute
let at_1340 = now +. (30.0 *. minute)
let at_1420 = now +. (70.0 *. minute)
let at_1505 = now +. (115.0 *. minute)
let at_1630 = now +. (200.0 *. minute)
let next_week = now +. (43.0 *. hour)

(* {1 Standings} *)

let ready : Standing.t = { state = Verified; cause = None; until = None }

let rests until : Standing.t =
  { state = Deferred; cause = Some Cause_window; until = Some (until, By_provider) }

let failed : Standing.t =
  { state = Blocked; cause = Some Cause_connection; until = None }

let signed_out : Standing.t =
  { state = Blocked_account; cause = Some Cause_credential; until = None }

(* {1 Services and accounts} *)

let window ?resets_at window used_fraction : usage =
  {
    window;
    label = None;
    used_fraction = Some used_fraction;
    remaining = None;
    currency = None;
    resets_at;
    observed_at = now;
  }

let balance remaining : usage =
  {
    window = Other_window;
    label = Some "Credits";
    used_fraction = None;
    remaining = Some remaining;
    currency = Some "USD";
    resets_at = None;
    observed_at = now;
  }

let used ?(resets_at = at_1505) five_hour week =
  [
    window ~resets_at Five_hour five_hour; window ~resets_at:next_week Seven_day week;
  ]

let account ?place ?(enabled = true) ?(billing = Subscription) ?login_command ?refused_at
    ?(usage = []) ?max_concurrent ?(lists_models = false) name label standing : account =
  {
    name;
    label;
    place;
    enabled;
    billing;
    login = None;
    login_command;
    same_login_as = [];
    scope_id = Some ("scope-of-" ^ name);
    standing = (if enabled then Some standing else None);
    refused_at;
    usage;
    max_concurrent;
    lists_models;
  }

let offer ?window ?efforts ?(thinking_switch = false) ?(takes_tools = true) ?takes_images
    ?makes_images ?(described = false) model : offer =
  {
    model;
    window;
    efforts;
    unverified_efforts = None;
    thinking_switch;
    takes_tools;
    takes_images;
    makes_images;
    described;
  }

let to_max = [ Effort_low; Effort_medium; Effort_high; Effort_xhigh; Effort_max ]
let to_high = [ Effort_low; Effort_medium; Effort_high ]

let claude_code : service =
  {
    name = "claude-code";
    label = "Claude Code";
    kind = Client;
    start = First;
    undecided = false;
    accounts =
      [
        account "claude-home" "개인" ready ~place:0 ~usage:(used 0.62 0.18)
          ~max_concurrent:4;
        account "claude-team-a" "팀 A" ready ~place:1 ~usage:(used 0.12 0.71)
          ~max_concurrent:4;
        account "claude-team-b" "팀 B" (rests at_1340) ~place:2
          ~usage:(used ~resets_at:at_1340 1.0 0.55);
        account "claude-talk" "Discord 용" ready ~usage:(used 0.33 0.20);
      ];
    offers =
      List.map
        (offer ~window:1_000_000 ~efforts:to_max ~takes_images:true ~makes_images:false)
        [ "claude-opus-5-6"; "claude-sonnet-5-6"; "claude-haiku-5-5"; "claude-opus-5-5" ];
    unknown_model_efforts = Some to_max;
  }

let codex : service =
  {
    name = "codex";
    label = "Codex";
    kind = Client;
    start = First;
    undecided = false;
    accounts =
      [
        account "codex-home" "개인" (rests at_1420) ~place:0 ~login_command:"codex login"
          ~usage:(used ~resets_at:at_1420 1.0 0.64);
        account "codex-team-a" "팀 A" (rests at_1505) ~place:1 ~usage:(used 1.0 0.81);
        account "codex-team-b" "팀 B" (rests at_1630) ~place:2
          ~usage:(used ~resets_at:at_1630 1.0 0.40);
      ];
    offers =
      [
        offer "gpt-6.2-sol" ~window:500_000 ~efforts:(to_max @ [ Effort_ultra ])
          ~takes_images:true;
        offer "gpt-6.3-astra" ~window:272_000 ~efforts:to_high ~takes_images:true;
      ];
    unknown_model_efforts = None;
  }

let muse_code : service =
  {
    name = "muse_code";
    label = "Muse Code";
    kind = Client;
    start = By_keeper;
    undecided = false;
    accounts =
      [
        account "muse-home" "개인" ready ~place:0 ~login_command:"muse login"
          ~usage:(used 0.20 0.11);
        account "muse-team-a" "팀 A" signed_out ~place:1 ~login_command:"muse login"
          ~refused_at:(now -. (6.0 *. minute));
      ];
    offers = [ offer "muse-ember-1.1" ~window:400_000 ~efforts:to_high ];
    unknown_model_efforts = None;
  }

let glm : service =
  {
    name = "glm-coding";
    label = "GLM Coding Plan";
    kind = Api;
    start = First;
    undecided = false;
    accounts = [ account "glm-home" "개인" ready ~place:0 ~usage:(used 0.08 0.03) ];
    offers =
      [
        offer "glm-5.4" ~window:1_048_576 ~efforts:[] ~thinking_switch:true;
        offer "glm-5.3" ~window:1_048_576 ~efforts:[] ~thinking_switch:true
          ~takes_images:false;
        offer "glm-5.4-preview" ~window:262_144 ~described:true;
      ];
    unknown_model_efforts = None;
  }

let openrouter : service =
  {
    name = "openrouter";
    label = "OpenRouter";
    kind = Api;
    start = First;
    undecided = false;
    accounts =
      [
        account "openrouter-home" "개인" ready ~place:0 ~billing:Api_key
          ~usage:[ balance 41.2 ] ~max_concurrent:8 ~lists_models:true;
      ];
    offers =
      [
        offer "deepseek/deepseek-v4.1-flash" ~window:1_048_576
          ~efforts:[ Effort_low; Effort_high; Effort_max ];
        offer "moonshotai/kimi-k3" ~window:1_048_576 ~efforts:to_high;
        offer "x-ai/grok-4.7" ~window:500_000 ~efforts:to_max ~takes_images:true;
        offer "x-ai/grok-image-2" ~efforts:[] ~takes_tools:false ~makes_images:true;
      ];
    unknown_model_efforts = Some to_high;
  }

let workshop : service =
  {
    name = "workshop";
    label = "작업실 서버";
    kind = Api;
    start = First;
    undecided = false;
    accounts =
      [ account "workshop" "작업실" failed ~place:0 ~billing:Local ~lists_models:true ];
    offers = [ offer "inkling-2-mini" ~window:262_144 ~described:true ];
    unknown_model_efforts = None;
  }

let deepseek : service =
  {
    name = "deepseek";
    label = "DeepSeek";
    kind = Api;
    start = First;
    undecided = false;
    accounts =
      [ account "deepseek-old" "예전 키" ready ~place:0 ~enabled:false ~billing:Api_key ];
    offers = [ offer "deepseek-v4.1" ~window:1_048_576 ~efforts:to_high ];
    unknown_model_efforts = None;
  }

let kimi_code : service =
  {
    name = "kimi_code";
    label = "Kimi Code";
    kind = Client;
    start = First;
    undecided = true;
    accounts =
      [ account "kimi-home" "개인" ready; account "kimi-team-a" "팀 A" ready ];
    offers = [ offer "kimi-for-coding" ~window:1_048_576 ~efforts:[] ];
    unknown_model_efforts = None;
  }

let services = [ claude_code; codex; muse_code; glm; openrouter; workshop; deepseek ]

(* {1 Steps} *)

let calls (service : service) (own : string list option) : call list =
  let named name = List.find (fun (a : account) -> String.equal a.name name) service.accounts in
  let accounts =
    match own with
    | Some names -> List.map named names
    | None -> List.filter (fun (a : account) -> Option.is_some a.place) service.accounts
  in
  List.map
    (fun (a : account) ->
      {
        account = a.name;
        runtime_id = a.name ^ ".model";
        enabled = a.enabled;
        standing = a.standing;
      })
    accounts

let step ?effort ?thinking ?accounts ?(request = []) ~window (service : service) model : step
    =
  {
    spec = { service = service.name; model; effort; thinking; accounts; request };
    window = Some window;
    calls = calls service accounts;
    refusal = None;
  }

let cap = 400_000
let opus = step claude_code "claude-opus-5-6" ~effort:Effort_high ~window:cap
let sol = step codex "gpt-6.2-sol" ~effort:Effort_medium ~window:cap
let astra = step codex "gpt-6.3-astra" ~effort:Effort_high ~window:272_000
let glm_54 = step glm "glm-5.4" ~thinking:true ~window:cap
let glm_53 = step glm "glm-5.3" ~window:cap
let haiku = step claude_code "claude-haiku-5-5" ~effort:Effort_low ~window:cap
let mini = step workshop "inkling-2-mini" ~window:262_144

let sonnet_on_its_own =
  step claude_code "claude-sonnet-5-6" ~effort:Effort_low ~accounts:[ "claude-talk" ]
    ~request:[ ("compaction-keep-ratio", `Float 0.2) ] ~window:200_000

let flash =
  step openrouter "deepseek/deepseek-v4.1-flash" ~effort:Effort_low ~window:200_000

let ember = step muse_code "muse-ember-1.1" ~effort:Effort_high ~window:cap
let opus_55 = step claude_code "claude-opus-5-5" ~effort:Effort_max ~window:cap

(* {1 Orders, jobs and Keepers} *)

let answered_by step (s : step) : position =
  let account = (List.hd s.calls).account in
  { step; account; runtime_id = account ^ ".model" }

let order ?context_limit ?answers_now ?resumes_at ?(takes_spare = true)
    ?(goes_on_to_spare = true) ?(spare_unreached = []) ?window name steps : order =
  {
    name;
    context_limit;
    window;
    steps;
    answers_now;
    resumes_at;
    takes_spare;
    goes_on_to_spare;
    spare_unreached;
  }

let main_steps = [ sol; opus; glm_54 ]

let orders =
  [
    order "main" main_steps ~window:cap ~answers_now:(answered_by 1 opus);
    order "reviewers" [ opus; astra; glm_54 ] ~window:272_000
      ~answers_now:(answered_by 0 opus);
    order "quick-answers" [ sonnet_on_its_own; flash ] ~context_limit:200_000
      ~window:200_000
      ~answers_now:(answered_by 0 sonnet_on_its_own);
    order "긴 글" [ ember; opus_55 ] ~window:cap ~answers_now:(answered_by 0 ember);
    order "spare" [ mini ] ~window:262_144 ~answers_now:(answered_by 0 mini)
      ~goes_on_to_spare:false;
    order "trial" [ astra ] ~window:272_000 ~resumes_at:at_1420;
    order "old-main" [ opus_55; glm_53 ] ~window:cap ~answers_now:(answered_by 0 opus_55);
  ]

let job ?(required = false) ?(enabled = true) ?max_output_tokens ?answers_now ?resumes_at
    name steps : job =
  {
    name;
    description = None;
    required;
    enabled;
    max_output_tokens;
    steps;
    lacks = None;
    answers_now;
    resumes_at;
  }

let jobs =
  [
    job "librarian_exact" (Own [ haiku; glm_53 ]) ~required:true ~max_output_tokens:8_000
      ~answers_now:(answered_by 0 haiku);
    job "librarian_memory" (Own [ glm_54; mini ]) ~required:true ~max_output_tokens:16_000
      ~answers_now:(answered_by 0 glm_54);
    job "workspace_memory_curator" (Followed main_steps) ~answers_now:(answered_by 1 opus);
    job "verifier_exact" (Own [ astra; opus ]) ~required:true
      ~answers_now:(answered_by 1 opus);
    job "hitl_auto_judge" (Followed main_steps) ~answers_now:(answered_by 1 opus);
    job "board_attention_exact" (Own [ glm_53 ]) ~answers_now:(answered_by 0 glm_53);
    job "candle_appraiser" (Own [ astra ]) ~enabled:false;
  ]

let skipped ~order step (s : step) : skip list =
  List.filter_map
    (fun (c : call) ->
      Option.map (fun standing : skip -> { order; step; account = c.account; standing })
        c.standing)
    s.calls

(* Who can be called in an order. An account that rests, or waits for a person, is
   not. *)
let callable name : keeper_position list =
  let order = List.find (fun (o : order) -> String.equal o.name name) orders in
  let can_be ({ enabled; standing; _ } : call) =
    enabled
    &&
    match standing with
    | None | Some { state = Verified | Unverified | Blocked; _ } -> true
    | Some { state = Deferred | Blocked_account; _ } -> false
  in
  let of_step step (s : step) =
    List.map
      (fun ({ account; runtime_id; _ } : call) : keeper_position ->
        { order = name; step; account; runtime_id })
      (List.filter can_be s.calls)
  in
  List.concat (List.mapi of_step order.steps)

let keeper ?(follows_default = false) ?(skipped = []) ~order ~step (s : step) name : keeper =
  let { account; runtime_id; _ } : position = answered_by step s in
  let next : keeper_position = { order; step; account; runtime_id } in
  {
    name;
    order = Some order;
    follows_default;
    next = Some next;
    next_after = List.filter (fun other -> other <> next) (callable order @ callable "spare");
    resumes_at = None;
    skipped;
    last_answered =
      Some
        {
          runtime_id;
          model = Some s.spec.model;
          effort = Option.map effort_token s.spec.effort;
          at = now -. (4.0 *. minute);
        };
  }

let on_main =
  [ "planner"; "writer"; "release-notes"; "triage"; "docs"; "sales-digest"; "support" ]
  @ [ "calendar"; "translator"; "bookkeeper"; "recruiter"; "gardener"; "librarian" ]
  @ List.init 21 (fun i -> Printf.sprintf "helper-%02d" (i + 1))

let keepers =
  List.map
    (keeper ~order:"main" ~step:1 ~follows_default:true
       ~skipped:(skipped ~order:"main" 0 sol) opus)
    on_main
  @ List.map
      (keeper ~order:"reviewers" ~step:0 opus)
      [
        "code-reviewer"; "context-reviewer"; "security-reviewer"; "style-reviewer";
        "docs-reviewer"; "test-reviewer";
      ]
  @ List.map
      (keeper ~order:"quick-answers" ~step:0 sonnet_on_its_own)
      [ "discord-host"; "radio-host" ]
  @ [ keeper ~order:"긴 글" ~step:0 ember "novelist" ]

let settings : Wire_models.t =
  {
    revision = "r1";
    file = Running;
    context_cap = Some cap;
    default_order = Some "main";
    spare_order = Some "spare";
    orders;
    services;
    keepers;
    jobs;
    media =
      [
        { seat = Reads_images; step = Some haiku; answers_now = Some (answered_by 0 haiku); picked = None };
        { seat = Makes_images; step = None; answers_now = None; picked = None };
      ];
    patches = [];
  }

let undecided = { settings with services = settings.services @ [ kimi_code ] }

let blank : Wire_models.t =
  {
    settings with
    context_cap = None;
    default_order = None;
    spare_order = None;
    orders = [];
    services = [];
    keepers = [];
    jobs = [];
    media =
      [
        { seat = Reads_images; step = None; answers_now = None; picked = None };
        { seat = Makes_images; step = None; answers_now = None; picked = None };
      ];
  }

(* {1 Connecting an account} *)

module Connections = Wire_model_connections

let found ?login ?(same_login_as = []) service label source : Connections.found =
  { service; label; source; login; same_login_as }

let connectable ?installed ?page ?suggested ?effort ?(offers = []) ~billing name label way :
    Connections.connectable =
  let accounts (s : service) = if String.equal s.name name then s.accounts else [] in
  Service
    {
      name;
      label;
      billing;
      way;
      installed;
      misdirected_accounts = [];
      page = Option.bind page Masc_tui_core.External_url.of_string;
      connected = List.length (List.concat_map accounts services);
      takes_another = true;
      suggested =
        Option.map (fun model : Connections.suggestion -> { model; effort }) suggested;
      offers;
    }

let keys = "https://example.test/settings/api-keys"

let connections : Connections.t =
  {
    found =
      [
        found "codex" "Codex" (Kept_login "codex-2") ~login:"second@example.test";
        found "claude-code" "Claude Code" (Own_login { variable = None })
          ~login:"me@example.test" ~same_login_as:[ "claude-home" ];
        found "deepseek" "DeepSeek" (Environment "DEEPSEEK_API_KEY");
        found "ollama" "Ollama" Local_server;
      ];
    connectable =
      [
        connectable "claude-code" "Claude Code" Login ~billing:Subscription ~installed:true
          ~suggested:"claude-opus-5-6" ~effort:Effort_high ~offers:claude_code.offers;
        connectable "codex" "Codex" Login ~billing:Subscription ~installed:true
          ~suggested:"gpt-6.2-sol" ~effort:Effort_medium ~offers:codex.offers;
        connectable "kimi_code" "Kimi Code" Login ~billing:Subscription ~installed:true
          ~suggested:"kimi-for-coding" ~offers:kimi_code.offers;
        connectable "muse_code" "Muse Code" (Terminal "muse login") ~billing:Subscription
          ~installed:true ~suggested:"muse-ember-1.1" ~effort:Effort_high
          ~offers:muse_code.offers;
        connectable "grok_build" "Grok Build" (Terminal "grok login") ~billing:Subscription
          ~installed:false ~page:"https://example.test/install" ~suggested:"grok-4.7";
        connectable "glm-coding" "GLM Coding Plan" Key ~billing:Subscription ~page:keys
          ~suggested:"glm-5.4" ~offers:glm.offers;
        connectable "openrouter" "OpenRouter" Key ~billing:Api_key ~page:keys
          ~suggested:"x-ai/grok-4.7" ~offers:openrouter.offers;
        connectable "deepseek" "DeepSeek" Key ~billing:Api_key ~page:keys
          ~suggested:"deepseek-v4.1" ~effort:Effort_high ~offers:deepseek.offers;
        connectable "ollama" "Ollama" Open ~billing:Local;
        Own_server { connected = 1 };
      ];
  }

let with_account ~service name (settings : Wire_models.t) =
  let call =
    { account = name; runtime_id = name ^ ".model"; enabled = true; standing = Some ready }
  in
  let calls_it (step : step) =
    if String.equal step.spec.service service && Option.is_none step.spec.accounts then
      { step with calls = step.calls @ [ call ] }
    else step
  in
  let order (order : order) = { order with steps = List.map calls_it order.steps } in
  let has_it (s : service) =
    if String.equal s.name service then
      { s with
        accounts = s.accounts @ [ account name name ready ~place:(List.length s.accounts) ]
      }
    else s
  in
  {
    settings with
    revision = "r2";
    orders = List.map order settings.orders;
    services = List.map has_it settings.services;
  }
